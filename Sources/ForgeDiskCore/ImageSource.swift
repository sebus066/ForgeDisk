import Foundation

public struct ImageInfo: Equatable, Sendable {
    public enum Kind: String, Sendable { case raw, gzip, bzip2, xz, zstd, zip }
    public let url: URL
    public let kind: Kind
    public let fileSize: Int64
    /// Taille une fois décompressée, quand le format l'indique de façon fiable.
    public let exactSize: Int64?
    /// Taille minimale certaine, pour refuser d'emblée un disque trop petit.
    public let minimumSize: Int64
    public let zipEntry: String?
    public let hasPartitionTable: Bool
    /// ISO d'installation de Windows : elle demande une préparation particulière.
    public var isWindows = false

    public var name: String { url.lastPathComponent }
}

public enum ImageSource {
    static let imageExtensions: Set<String> = ["img", "iso", "bin", "raw", "dd", "wic", "sdcard", "hddimg", "rpi-sdimg"]

    /// Identifie le fichier d'après son contenu, pas son extension, et lit le premier secteur.
    public static func inspect(_ url: URL) throws -> ImageInfo {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw ForgeDiskError("Impossible d'ouvrir \(url.lastPathComponent) : \(errnoText())") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw ForgeDiskError("Ce n'est pas un fichier.") }
        let size = Int64(st.st_size)
        guard size > 0 else { throw ForgeDiskError("Ce fichier est vide.") }

        let head = bytes(fd, at: 0, count: 6)
        if bytes(fd, at: max(0, size - 512), count: 4) == Array("koly".utf8) {
            throw ForgeDiskError("Les images .dmg d'Apple ne sont pas prises en charge. Convertis-la d'abord en image brute.")
        }

        var kind = ImageInfo.Kind.raw
        var exact: Int64?
        var minimum = size
        var entry: String?
        if head.starts(with: [0x1f, 0x8b]) {
            kind = .gzip
            // Le format ne garde la taille que modulo 4 Go : c'est un minimum, pas une certitude.
            minimum = littleEndian(bytes(fd, at: size - 4, count: 4))
        } else if head.starts(with: Array("BZh".utf8)) {
            kind = .bzip2; minimum = 0
        } else if head == [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00] {
            kind = .xz; minimum = 0
            if let total = xzSize(fd, size) { exact = total; minimum = total }
        } else if head.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) {
            kind = .zstd; minimum = 0
        } else if head.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
            kind = .zip
            let found = try zipImage(url)
            entry = found.name; exact = found.size; minimum = found.size
        } else {
            exact = size
        }

        let draft = ImageInfo(url: url, kind: kind, fileSize: size, exactSize: exact,
                              minimumSize: minimum, zipEntry: entry, hasPartitionTable: false)
        let stream = try ImageStream(draft)
        defer { stream.cancel() }
        var sector = [UInt8](repeating: 0, count: 512)
        let got = try sector.withUnsafeMutableBytes { try stream.read($0.baseAddress!, 512) }
        guard got > 0 else { throw ForgeDiskError("Image vide ou illisible.") }
        let hasTable = sector[510] == 0x55 && sector[511] == 0xaa
        var info = ImageInfo(url: url, kind: kind, fileSize: size, exactSize: exact, minimumSize: minimum,
                             zipEntry: entry, hasPartitionTable: hasTable)
        // Les ISO de Windows n'ont pas de table de partitions ; les autres systèmes récents en ont une.
        if kind == .raw, !hasTable, bytes(fd, at: 32769, count: 5) == Array("CD001".utf8) { info.isWindows = WindowsMedia.isWindows(url) }
        return info
    }

    private static func bytes(_ fd: Int32, at offset: Int64, count: Int) -> [UInt8] {
        guard offset >= 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        let n = pread(fd, &buffer, count, offset)
        return Array(buffer.prefix(max(0, n)))
    }

    private static func littleEndian(_ bytes: [UInt8]) -> Int64 {
        bytes.reversed().reduce(0) { $0 << 8 | Int64($1) }
    }

    /// Additionne les tailles inscrites dans l'index d'un fichier .xz à flux unique.
    private static func xzSize(_ fd: Int32, _ size: Int64) -> Int64? {
        let footer = bytes(fd, at: size - 12, count: 12)
        guard footer.count == 12, footer[10] == 0x59, footer[11] == 0x5a else { return nil }
        let indexSize = (littleEndian(Array(footer[4..<8])) + 1) * 4
        guard indexSize < 64 << 20, indexSize < size - 24 else { return nil }
        let index = bytes(fd, at: size - 12 - indexSize, count: Int(indexSize))
        guard index.count == Int(indexSize), index.first == 0 else { return nil }
        var position = 1
        func number() -> Int64? {
            var value: Int64 = 0
            for shift in stride(from: 0, to: 63, by: 7) {
                guard position < index.count else { return nil }
                let byte = index[position]; position += 1
                value |= Int64(byte & 0x7f) << Int64(shift)
                if byte & 0x80 == 0 { return value }
            }
            return nil
        }
        guard let records = number() else { return nil }
        var total: Int64 = 0, packed: Int64 = 0
        for _ in 0..<records {
            guard let unpadded = number(), let uncompressed = number() else { return nil }
            packed = packed &+ (unpadded &+ 3) / 4 * 4
            total = total &+ uncompressed
        }
        // En-tête + blocs + index + pied = tout le fichier, sinon il y a plusieurs flux.
        guard total > 0, 12 + packed + indexSize + 12 == size else { return nil }
        return total
    }

    private static func zipImage(_ url: URL) throws -> (name: String, size: Int64) {
        let listing = String(decoding: try runTool("/usr/bin/unzip", ["-l", url.path]), as: UTF8.self)
        let line = #/^\s*(\d+)\s+\S+\s+\d\d:\d\d\s+(.+)$/#
        let images = listing.split(separator: "\n").compactMap { text -> (name: String, size: Int64)? in
            guard let match = text.wholeMatch(of: line), let size = Int64(match.1), size > 0 else { return nil }
            let name = String(match.2)
            let ext = (name as NSString).pathExtension.lowercased()
            return imageExtensions.contains(ext) && !name.hasPrefix("__MACOSX/") ? (name, size) : nil
        }
        guard let first = images.first else { throw ForgeDiskError("Cette archive zip ne contient pas d'image disque.") }
        guard images.count == 1 else {
            throw ForgeDiskError("Cette archive zip contient plusieurs images. Décompresse-la et choisis la bonne.")
        }
        return first
    }
}

/// Flux décompressé d'une image, produit par les outils fournis avec macOS.
final class ImageStream {
    static var zstdTool: String? {
        ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: FileManager.default.isExecutableFile)
    }

    private let fileFD: Int32
    private let readFD: Int32
    private var process: Process?
    private var pipe: Pipe?
    private let kind: ImageInfo.Kind
    private let fileSize: Int64

    init(_ info: ImageInfo) throws {
        kind = info.kind
        fileSize = info.fileSize
        fileFD = open(info.url.path, O_RDONLY | O_CLOEXEC)
        guard fileFD >= 0 else { throw ForgeDiskError("Impossible d'ouvrir l'image : \(errnoText())") }
        if info.kind == .raw { readFD = fileFD; return }

        let process = Process(), pipe = Pipe()
        readFD = pipe.fileHandleForReading.fileDescriptor
        switch info.kind {
        case .zip:
            // unzip traite le nom comme un motif : on neutralise ses caractères spéciaux.
            let pattern = (info.zipEntry ?? "").reduce(into: "") { $0 += "[*?\\".contains($1) ? "\\\($1)" : "\($1)" }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", info.url.path, pattern]
            process.standardInput = FileHandle.nullDevice
        case .zstd:
            guard let tool = Self.zstdTool else {
                close(fileFD)
                throw ForgeDiskError("Les images .zst demandent l'outil zstd (brew install zstd).")
            }
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = ["-dc"]
            process.standardInput = FileHandle(fileDescriptor: fileFD, closeOnDealloc: false)
        default:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")   // lit aussi bz2 et xz
            process.arguments = ["-dc"]
            process.standardInput = FileHandle(fileDescriptor: fileFD, closeOnDealloc: false)
        }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { close(fileFD); throw error }
        self.process = process
        self.pipe = pipe
    }

    deinit { close(fileFD) }

    func read(_ buffer: UnsafeMutableRawPointer, _ count: Int) throws -> Int {
        try readFully(readFD, buffer, count)
    }

    /// Part du fichier déjà lue : le processus fils partage notre position de lecture.
    var consumedFraction: Double? {
        kind == .zip ? nil : min(1, Double(lseek(fileFD, 0, SEEK_CUR)) / Double(fileSize))
    }

    /// À appeler en fin de flux : une archive tronquée ou corrompue doit être une erreur.
    func finish() throws {
        guard let process else { return }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ForgeDiskError("L'image compressée est abîmée ou incomplète.") }
    }

    func cancel() {
        guard let process, process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }
}
