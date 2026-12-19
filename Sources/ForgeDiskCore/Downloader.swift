import CryptoKit
import Foundation

/// Télécharge une image du catalogue, reprend un téléchargement interrompu et contrôle l'empreinte.
public final class Downloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public static let defaultFolder = URL.cachesDirectory.appending(path: "local.forgedisk/images")

    private let system: SystemImage
    private let folder: URL
    private let onProgress: (Flasher.Progress) -> Void
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var cancelRequested = false
    private var session: URLSession?

    // Utilisés seulement par la file (en série) de la session pendant le transfert.
    private var file: FileHandle?
    private var hasher: any HashFunction = SHA256()
    private var checksum: SystemImage.Checksum
    private var received: Int64 = 0
    private var resumedFrom: Int64 = 0
    private var expected: Int64?
    private var failure: Error?
    private var start = Date()
    private var lastReport = Date.distantPast

    public init(_ system: SystemImage, folder: URL = Downloader.defaultFolder,
                onProgress: @escaping (Flasher.Progress) -> Void) {
        self.system = system
        checksum = system.checksum
        self.folder = folder
        self.onProgress = onProgress
    }

    /// Le nom contient l'empreinte : une nouvelle version ne peut pas être confondue avec l'ancienne.
    private static func destination(_ system: SystemImage, in folder: URL) -> URL {
        folder.appending(path: "\(system.cacheKey)-\(system.url.lastPathComponent)")
    }

    public static func isDownloaded(_ system: SystemImage, in folder: URL = defaultFolder) -> Bool {
        // Sans empreinte, rien ne dit que le fichier gardé est encore le bon : on ne le réutilise pas.
        system.checksum != .none && FileManager.default.fileExists(atPath: destination(system, in: folder).path)
    }

    public static func storedBytes(in folder: URL = defaultFolder) -> Int64 {
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        return (files ?? []).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    public static func removeAll(in folder: URL = defaultFolder) throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    public func cancel() {
        lock.withLock { cancelRequested = true; session?.invalidateAndCancel() }
    }
    private var isCancelled: Bool { lock.withLock { cancelRequested } }

    /// Bloquant : à lancer hors du fil principal. Renvoie une image complète et vérifiée.
    public func run() throws -> URL {
        let target = Self.destination(system, in: folder)
        if Self.isDownloaded(system, in: folder) { return target }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = target.appendingPathExtension("part")
        if system.checksum == .none {
            // Une reprise pourrait mélanger deux versions sans qu'on s'en aperçoive.
            try? FileManager.default.removeItem(at: part)
            try? FileManager.default.removeItem(at: target)
        }
        onProgress(.init(phase: .downloading, fraction: 0, bytes: 0, bytesPerSecond: 0))

        if case .published(let address) = system.checksum { checksum = .download(try publishedChecksum(address)) }
        try openPart(part)
        defer { try? file?.close() }
        try checkSpace()
        if received == 0 || received != system.downloadSize { try transfer() }
        if isCancelled { throw ForgeDiskError.cancelled }   // le fichier partiel reste, pour reprendre plus tard
        if let failure { throw explain(failure) }
        if let expected, received != expected { throw ForgeDiskError("Le téléchargement s'est interrompu. \(retryHint)") }
        try file?.synchronize()

        onProgress(.init(phase: .checking, fraction: nil, bytes: received, bytesPerSecond: 0))
        let actual: String
        switch checksum {
        case .download: actual = hex(hasher.finalize())
        case .extracted: actual = try extractedHash(part)
        case .published, .none: actual = checksum.value
        }
        guard actual == checksum.value else {
            try? FileManager.default.removeItem(at: part)
            throw ForgeDiskError("Le fichier téléchargé ne correspond pas à l'empreinte officielle. Il a été supprimé, rien n'a été flashé.")
        }
        try FileManager.default.moveItem(at: part, to: target)
        return target
    }

    private func newHasher() -> any HashFunction {
        switch checksum.value.count {
        case 32: Insecure.MD5()
        case 128: SHA512()
        default: SHA256()
        }
    }

    private func publishedChecksum(_ address: URL) throws -> String {
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        let task = URLSession.shared.dataTask(with: URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data {
                box.value = LinkResolver.checksum(in: String(decoding: data, as: UTF8.self), for: self.system.url.lastPathComponent)
            }
            done.signal()
        }
        task.resume()
        done.wait()
        guard let sha = box.value else { throw ForgeDiskError("L'empreinte officielle de cette image est introuvable. Réessaie plus tard.") }
        return sha
    }
    private final class Box: @unchecked Sendable { var value: String? }

    private func openPart(_ part: URL) throws {
        if !FileManager.default.fileExists(atPath: part.path) {
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
                throw ForgeDiskError("Impossible d'écrire dans le dossier de téléchargement.")
            }
        }
        let handle = try FileHandle(forUpdating: part)
        file = handle
        hasher = newHasher()
        // L'empreinte couvre tout le fichier : on relit ce qui est déjà là.
        while let data = try autoreleasepool(invoking: { try handle.read(upToCount: 4 << 20) }), !data.isEmpty {
            if isCancelled { throw ForgeDiskError.cancelled }
            hasher.update(data: data)
            received += Int64(data.count)
        }
        if let size = system.downloadSize, received > size { try restart() }
    }

    private func restart() throws {
        try file?.truncate(atOffset: 0)
        hasher = newHasher()
        received = 0
    }

    private func checkSpace() throws {
        guard let size = system.downloadSize else { return }
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        let needed = size - received + 1_000_000_000   // on laisse toujours 1 Go au Mac
        if let free, free < needed {
            throw ForgeDiskError("Pas assez de place sur le Mac : il faut \(formatBytes(needed)), il reste \(formatBytes(free)).")
        }
    }

    private func transfer() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: system.url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        resumedFrom = received
        start = Date()
        let task = session.dataTask(with: request)
        let alreadyCancelled = lock.withLock { self.session = session; return cancelRequested }
        if alreadyCancelled { session.invalidateAndCancel(); throw ForgeDiskError.cancelled }
        task.resume()
        finished.wait()
        session.finishTasksAndInvalidate()
    }

    private var retryHint: String {
        system.checksum == .none ? "Relance-le." : "Relance-le, il reprendra où il en était."
    }

    private func explain(_ error: Error) -> Error {
        guard let error = error as? URLError else { return error }
        switch error.code {
        case .appTransportSecurityRequiresSecureConnection:
            return ForgeDiskError("Ce serveur n'offre pas de connexion sécurisée.")
        case .notConnectedToInternet: return ForgeDiskError("Pas de connexion à Internet.")
        default: return ForgeDiskError("Téléchargement interrompu : \(error.localizedDescription) \(retryHint)")
        }
    }

    private func extractedHash(_ file: URL) throws -> String {
        let info = try ImageSource.inspect(file)
        let stream = try ImageStream(info)
        defer { stream.cancel() }
        let size = 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
        defer { buffer.deallocate() }
        var hash = newHasher(), total: Int64 = 0
        while true {
            if isCancelled { throw ForgeDiskError.cancelled }
            let n = try stream.read(buffer, size)
            if n == 0 { break }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            total += Int64(n)
            report(.checking, total, system.extractedSize.map { Double(total) / Double($0) }, speed: 0)
        }
        // Une archive abîmée est traitée comme une mauvaise empreinte : le fichier sera supprimé.
        do { try stream.finish() } catch { return "" }
        return hex(hash.finalize())
    }

    private func report(_ phase: Flasher.Phase, _ bytes: Int64, _ fraction: Double?, speed: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.1 else { return }
        lastReport = now
        onProgress(.init(phase: phase, fraction: fraction.map { min(1, $0) }, bytes: bytes, bytesPerSecond: speed))
    }

    private func hex(_ digest: any Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    // MARK: URLSessionDataDelegate

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            switch status {
            case 200:   // le serveur renvoie tout depuis le début
                try restart()
                resumedFrom = 0
            case 206: break
            case 416:   // le morceau gardé ne correspond plus au fichier du serveur
                try restart()
                throw ForgeDiskError("Le fichier a changé sur le serveur. Relance le téléchargement.")
            default: throw ForgeDiskError("Le serveur a répondu par une erreur (\(status)).")
            }
            let length = response.expectedContentLength
            expected = length > 0 ? received + length : system.downloadSize
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do { try file?.write(contentsOf: data) } catch {
            failure = ForgeDiskError("Écriture impossible sur le Mac : \(error.localizedDescription)")
            dataTask.cancel()
            return
        }
        hasher.update(data: data)
        received += Int64(data.count)
        let speed = Double(received - resumedFrom) / max(0.001, Date().timeIntervalSince(start))
        report(.downloading, received, expected.map { Double(received) / Double($0) }, speed: speed)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if failure == nil { failure = error }
        finished.signal()
    }
}
