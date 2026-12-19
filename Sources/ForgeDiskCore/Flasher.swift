import CDisk
import CryptoKit
import Foundation

public final class Flasher: @unchecked Sendable {
    public enum Phase: Sendable { case downloading, checking, preparing, writing, finishing, verifying }

    public struct Progress: Sendable {
        public let phase: Phase
        public let fraction: Double?
        public let bytes: Int64
        public let bytesPerSecond: Double
        public init(phase: Phase, fraction: Double?, bytes: Int64, bytesPerSecond: Double) {
            self.phase = phase; self.fraction = fraction; self.bytes = bytes; self.bytesPerSecond = bytesPerSecond
        }
    }

    public struct Result: Sendable {
        public let bytes: Int64
        public let sha256: String
        public let seconds: Double
        public let ejected: Bool
        /// Faux si l'image n'a pas de table de partitions : elle ne démarrera sans doute pas.
        public var isLikelyBootable = true
        public init(bytes: Int64, sha256: String, seconds: Double, ejected: Bool) {
            self.bytes = bytes; self.sha256 = sha256; self.seconds = seconds; self.ejected = ejected
        }
    }

    static let chunkSize = 4 << 20
    /// Réservé aux essais : appelé entre l'écriture et la vérification.
    public var beforeVerify: ((Int32) -> Void)?

    private let lock = NSLock()
    private var cancelRequested = false
    public init() {}

    public func cancel() { lock.withLock { cancelRequested = true } }
    private func checkCancelled() throws {
        if lock.withLock({ cancelRequested }) { throw ForgeDiskError.cancelled }
    }

    /// Raison pour laquelle cette image ne peut pas aller sur ce disque, ou nil.
    public static func obstacle(image: ImageInfo, drive: Drive) -> String? { ImageChoice.file(image).obstacle(on: drive) }

    /// Derniers contrôles, juste avant d'effacer quoi que ce soit.
    static func validate(image: ImageInfo, drive: Drive, allowVirtual: Bool) throws {
        // Le numéro « disk4 » peut avoir changé de main depuis l'affichage de la liste.
        guard try Drives.list(allowVirtual: allowVirtual).contains(drive) else {
            throw ForgeDiskError("Le disque a changé ou a été débranché. Choisis-le à nouveau.")
        }
        if let obstacle = obstacle(image: image, drive: drive) { throw ForgeDiskError(obstacle + ".") }
        let attributes = try FileManager.default.attributesOfItem(atPath: image.url.path)
        guard (attributes[.size] as? NSNumber)?.int64Value == image.fileSize else {
            throw ForgeDiskError("L'image a été modifiée depuis sa sélection. Choisis-la à nouveau.")
        }
    }

    /// Bloquant : à lancer hors du fil principal.
    public func run(image: ImageInfo, drive: Drive, allowVirtual: Bool = false,
                    onProgress: @escaping (Progress) -> Void) throws -> Result {
        let start = Date()
        onProgress(Progress(phase: .preparing, fraction: nil, bytes: 0, bytesPerSecond: 0))

        try Self.validate(image: image, drive: drive, allowVirtual: allowVirtual)
        try Drives.unmount(drive)
        let fd = try DeviceOpener.openForWriting(drive)
        var isOpen = true
        defer { if isOpen { close(fd) } }

        var blockSize: UInt32 = 0, blockCount: UInt64 = 0
        guard cdisk_geometry(fd, &blockSize, &blockCount) == 0, blockSize > 0,
              Self.chunkSize % Int(blockSize) == 0 else { throw ForgeDiskError("Taille du disque illisible.") }
        let capacity = Int64(blockCount) * Int64(blockSize)
        guard capacity == drive.size else { throw ForgeDiskError("Le disque ouvert n'est pas celui choisi.") }
        _ = fcntl(fd, F_NOCACHE, 1)
        // L'autorisation peut rester affichée longtemps, et macOS remonter le disque entre-temps.
        try Drives.unmount(drive)
        try checkCancelled()

        let (written, digest) = try write(image, to: fd, capacity: capacity, blockSize: Int(blockSize), onProgress)
        beforeVerify?(fd)
        try verify(fd, length: written, expected: digest, onProgress)

        close(fd); isOpen = false
        let ejected = (try? Drives.eject(drive)) != nil
        return Result(bytes: written, sha256: digest.map { String(format: "%02x", $0) }.joined(),
                      seconds: Date().timeIntervalSince(start), ejected: ejected)
    }

    private func write(_ image: ImageInfo, to fd: Int32, capacity: Int64, blockSize: Int,
                       _ onProgress: @escaping (Progress) -> Void) throws -> (Int64, SHA256.Digest) {
        let stream = try ImageStream(image)
        let queue = ChunkQueue(count: 4, size: Self.chunkSize)
        let producerDone = DispatchSemaphore(value: 0)
        // La décompression tourne en parallèle de l'écriture.
        Thread.detachNewThread {
            defer { producerDone.signal() }
            do {
                while let buffer = queue.takeEmpty() {
                    let n = try stream.read(buffer, Self.chunkSize)
                    if n == 0 { try stream.finish(); queue.close(nil); return }
                    queue.putFull(buffer, n)
                }
            } catch { queue.close(error) }
        }
        defer {
            queue.abort()
            stream.cancel()
            producerDone.wait()
            queue.free()
        }

        let first = AlignedBuffer(Self.chunkSize)
        var firstLength = 0
        var hash = SHA256()
        var offset: Int64 = 0
        var meter = Meter(phase: .writing, onProgress)

        while let (buffer, count) = try queue.takeFull() {
            try checkCancelled()
            // Le disque n'écrit que des blocs entiers : on complète le dernier avec des zéros.
            let length = (count + blockSize - 1) / blockSize * blockSize
            if length > count { memset(buffer + count, 0, length - count) }
            guard offset + Int64(length) <= capacity else {
                throw ForgeDiskError("L'image décompressée est plus grande que le disque.")
            }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: length))
            if offset == 0 {
                // Le début (table de partitions) est écrit en dernier : tant que tout n'est
                // pas en place, macOS ne monte rien et le disque ne semble pas prêt.
                memcpy(first.pointer, buffer, length)
                firstLength = length
                memset(buffer, 0, length)
            }
            try writeFully(fd, buffer, length, at: offset)
            offset += Int64(length)
            queue.putEmpty(buffer)
            let fraction = image.exactSize.map { Double(offset) / Double($0) } ?? stream.consumedFraction
            meter.report(offset, fraction)
        }
        guard offset > 0 else { throw ForgeDiskError("Image vide.") }
        onProgress(Progress(phase: .finishing, fraction: nil, bytes: offset, bytesPerSecond: 0))
        try writeFully(fd, first.pointer, firstLength, at: 0)
        let status = cdisk_sync(fd)
        guard status == 0 || status == ENOTTY || status == ENOTSUP else {
            throw ForgeDiskError("Le disque n'a pas confirmé l'écriture : \(errnoText(status))")
        }
        return (offset, hash.finalize())
    }

    private func verify(_ fd: Int32, length: Int64, expected: SHA256.Digest,
                        _ onProgress: @escaping (Progress) -> Void) throws {
        let buffer = AlignedBuffer(Self.chunkSize)
        var hash = SHA256()
        var offset: Int64 = 0
        var meter = Meter(phase: .verifying, onProgress)
        while offset < length {
            try checkCancelled()
            let count = Int(min(Int64(Self.chunkSize), length - offset))
            var done = 0
            while done < count {
                let n = pread(fd, buffer.pointer + done, count - done, offset + Int64(done))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else {
                    throw ForgeDiskError("Relecture impossible à \(formatBytes(offset)) : \(n == 0 ? "fin du disque" : errnoText())")
                }
                done += n
            }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.pointer, count: count))
            offset += Int64(count)
            meter.report(offset, Double(offset) / Double(length))
        }
        guard hash.finalize() == expected else {
            throw ForgeDiskError("La vérification a échoué : le contenu relu ne correspond pas à l'image. "
                             + "La carte ou la clé est probablement défectueuse, ou sa capacité est fausse.")
        }
    }
}

/// Débit moyenné et limitation à environ 10 rapports par seconde.
struct Meter {
    let phase: Flasher.Phase
    let send: (Flasher.Progress) -> Void
    private let start = Date()
    private var last = Date.distantPast

    init(phase: Flasher.Phase, _ send: @escaping (Flasher.Progress) -> Void) {
        self.phase = phase
        self.send = send
        send(.init(phase: phase, fraction: 0, bytes: 0, bytesPerSecond: 0))
    }

    mutating func report(_ bytes: Int64, _ fraction: Double?) {
        let now = Date()
        guard now.timeIntervalSince(last) > 0.1 else { return }
        last = now
        send(.init(phase: phase, fraction: fraction.map { min(1, $0) }, bytes: bytes,
                   bytesPerSecond: Double(bytes) / max(0.001, now.timeIntervalSince(start))))
    }
}

final class AlignedBuffer {
    let pointer: UnsafeMutableRawPointer
    init(_ size: Int) { pointer = .allocate(byteCount: size, alignment: 16384) }
    deinit { pointer.deallocate() }
}

/// File bornée de tampons réutilisés entre la lecture et l'écriture.
private final class ChunkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private let all: [UnsafeMutableRawPointer]
    private var empty: [UnsafeMutableRawPointer]
    private var full: [(UnsafeMutableRawPointer, Int)] = []
    private var ended = false, aborted = false
    private var failure: Error?

    init(count: Int, size: Int) {
        all = (0..<count).map { _ in .allocate(byteCount: size, alignment: 16384) }
        empty = all
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        condition.lock()
        defer { condition.broadcast(); condition.unlock() }
        return try body()
    }

    func takeEmpty() -> UnsafeMutableRawPointer? {
        locked {
            while empty.isEmpty && !aborted { condition.wait() }
            return aborted ? nil : empty.removeLast()
        }
    }
    func putFull(_ buffer: UnsafeMutableRawPointer, _ count: Int) { locked { full.append((buffer, count)) } }
    func putEmpty(_ buffer: UnsafeMutableRawPointer) { locked { empty.append(buffer) } }
    func close(_ error: Error?) { locked { ended = true; failure = error } }
    func abort() { locked { aborted = true } }
    func takeFull() throws -> (UnsafeMutableRawPointer, Int)? {
        try locked {
            while full.isEmpty && !ended { condition.wait() }
            if !full.isEmpty { return full.removeFirst() }
            if let failure { throw failure }
            return nil
        }
    }
    func free() { all.forEach { $0.deallocate() } }
}
