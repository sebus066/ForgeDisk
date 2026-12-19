import CryptoKit
import Foundation

/// Prépare une clé d'installation Windows. Une ISO Windows copiée telle quelle ne démarre pas sur une clé :
/// il faut une clé FAT32 contenant ses fichiers, et découper install.wim s'il dépasse 4 Go.
public final class WindowsMedia: @unchecked Sendable {
    static let fat32Limit: Int64 = 4_294_967_295
    public static var splitter: String? {
        ["/opt/homebrew/bin/wimlib-imagex", "/usr/local/bin/wimlib-imagex"].first(where: FileManager.default.isExecutableFile)
    }

    private let limit: Int64
    private let tool: String?
    private let lock = NSLock()
    private var cancelRequested = false
    private var process: Process?

    /// Les paramètres ne servent qu'aux essais.
    public init(limit: Int64? = nil, tool: String? = nil) {
        self.limit = limit ?? Self.fat32Limit
        self.tool = tool ?? Self.splitter
    }

    public func cancel() { lock.withLock { cancelRequested = true; process?.terminate() } }
    private func checkCancelled() throws { if lock.withLock({ cancelRequested }) { throw ForgeDiskError.cancelled } }

    struct Entry { let path: String; let size: Int64 }

    // MARK: ISO

    /// Monte l'ISO en lecture seule, le temps de `body`.
    static func withMounted<T>(_ iso: URL, _ body: (URL) throws -> T) throws -> T {
        let data = try runTool("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-noverify", "-plist", iso.path])
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let entities = plist?["system-entities"] as? [[String: Any]] ?? []
        let device = entities.compactMap { $0["dev-entry"] as? String }.min { $0.count < $1.count }
        defer { if let device { _ = try? runTool("/usr/bin/hdiutil", ["detach", "-force", device]) } }
        guard let mount = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw ForgeDiskError("Le contenu de cette ISO est illisible.")
        }
        return try body(URL(fileURLWithPath: mount, isDirectory: true))
    }

    static func isWindows(_ iso: URL) -> Bool {
        (try? withMounted(iso) { root in
            let paths = Set(try entries(in: root).map { $0.path.lowercased() })
            return paths.contains("sources/boot.wim") && paths.contains("efi/boot/bootx64.efi")
                || paths.contains("sources/boot.wim") && paths.contains("efi/boot/bootaa64.efi")
        }) ?? false
    }

    static func entries(in root: URL) throws -> [Entry] {
        let base = root.resolvingSymlinksInPath().path + "/"
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            throw ForgeDiskError("Le contenu de cette ISO est illisible.")
        }
        return try walker.compactMap { item -> Entry? in
            guard let url = item as? URL else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let path = url.resolvingSymlinksInPath().path
            guard values.isRegularFile == true, path.hasPrefix(base) else { return nil }
            return Entry(path: String(path.dropFirst(base.count)), size: Int64(values.fileSize ?? 0))
        }
    }

    // MARK: Préparation

    /// Bloquant : à lancer hors du fil principal.
    func run(image: ImageInfo, drive: Drive, onProgress: @escaping (Flasher.Progress) -> Void) throws -> Flasher.Result {
        let start = Date()
        onProgress(.init(phase: .preparing, fraction: nil, bytes: 0, bytesPerSecond: 0))
        return try Self.withMounted(image.url) { root in
            // Tout ce qui peut échouer est contrôlé avant d'effacer.
            let files = try check(Self.entries(in: root))
            let total = files.reduce(0) { $0 + $1.size }
            guard total + 200_000_000 < drive.size else { throw ForgeDiskError("Ce disque est trop petit pour cette version de Windows.") }
            try Flasher.validate(image: image, drive: drive, allowVirtual: false)
            try checkCancelled()

            try runTool("/usr/sbin/diskutil", ["eraseDisk", "MS-DOS FAT32", "WINDOWS", "MBR", drive.id])
            let volume = drive.id + "s1"
            try copy(files, from: root, to: Drives.mountPoint(of: volume), onProgress)
            // Remonter le volume vide le cache : la relecture vient bien de la clé.
            onProgress(.init(phase: .finishing, fraction: nil, bytes: total, bytesPerSecond: 0))
            try runTool("/usr/sbin/diskutil", ["unmount", volume])
            try runTool("/usr/sbin/diskutil", ["mount", volume])
            try verify(files, from: root, in: Drives.mountPoint(of: volume), onProgress)
            let ejected = (try? Drives.eject(drive)) != nil
            return Flasher.Result(bytes: total, sha256: "", seconds: Date().timeIntervalSince(start), ejected: ejected)
        }
    }

    /// Copie puis vérifie dans un simple dossier, sans toucher à un disque. Sert aux essais.
    public func prepareFolder(iso: URL, folder: URL) throws {
        try Self.withMounted(iso) { root in
            let files = try check(Self.entries(in: root))
            try copy(files, from: root, to: folder) { _ in }
            try verify(files, from: root, in: folder) { _ in }
        }
    }

    private func isSplit(_ file: Entry) -> Bool { file.size > limit && file.path.lowercased() == "sources/install.wim" }

    private func check(_ files: [Entry]) throws -> [Entry] {
        guard !files.isEmpty else { throw ForgeDiskError("Cette ISO est vide.") }
        for file in files where file.size > limit {
            guard isSplit(file) else { throw ForgeDiskError("Le fichier \(file.path) dépasse 4 Go et ne peut pas aller sur une clé FAT32.") }
            guard tool != nil else {
                throw ForgeDiskError("Cette version de Windows contient un fichier de plus de 4 Go. Pour le découper, il faut l'outil gratuit wimlib : "
                                 + "tape « brew install wimlib » dans le Terminal, puis réessaie. Rien n'a été effacé.")
            }
        }
        return files
    }

    private func copy(_ files: [Entry], from root: URL, to target: URL, _ onProgress: @escaping (Flasher.Progress) -> Void) throws {
        let total = files.reduce(0) { $0 + $1.size }
        var meter = Meter(phase: .writing, onProgress)
        var done: Int64 = 0
        for file in files {
            try checkCancelled()
            let source = root.appending(path: file.path), destination = target.appending(path: file.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if isSplit(file) {
                try split(source, into: destination.deletingLastPathComponent()) { written in
                    meter.report(done + written, Double(done + written) / Double(total))
                }
            } else {
                let input = try Self.openFile(source.path, O_RDONLY), output: Int32
                do { output = try Self.openFile(destination.path, O_WRONLY | O_CREAT | O_TRUNC) } catch { close(input); throw error }
                defer { close(input); close(output) }
                _ = fcntl(output, F_NOCACHE, 1)
                let buffer = AlignedBuffer(Flasher.chunkSize)
                var offset: Int64 = 0
                while true {
                    try checkCancelled()
                    let n = try readFully(input, buffer.pointer, Flasher.chunkSize)
                    if n == 0 { break }
                    try writeFully(output, buffer.pointer, n, at: offset)
                    offset += Int64(n)
                    meter.report(done + offset, Double(done + offset) / Double(total))
                }
                guard offset == file.size else { throw ForgeDiskError("Lecture incomplète de \(file.path) dans l'ISO.") }
                guard fsync(output) == 0 else { throw ForgeDiskError("Le disque n'a pas confirmé l'écriture : \(errnoText())") }
            }
            done += file.size
        }
    }

    private static func parts(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.lowercased().hasPrefix("install") && $0.pathExtension.lowercased() == "swm" }
    }

    private func split(_ wim: URL, into folder: URL, _ progress: (Int64) -> Void) throws {
        // Des morceaux de 3,8 Go : la découpe ne tombe pas toujours juste, on garde de la marge.
        try runSplitter(["split", wim.path, folder.appending(path: "install.swm").path, "3800"]) {
            progress(Self.parts(in: folder).reduce(0) {
                $0 + Int64((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0)
            })
        }
        guard !Self.parts(in: folder).isEmpty else { throw ForgeDiskError("La découpe de install.wim n'a rien produit.") }
    }

    private func runSplitter(_ arguments: [String], _ tick: () -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool!)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        lock.withLock { self.process = process; if cancelRequested { process.terminate() } }
        while process.isRunning { tick(); Thread.sleep(forTimeInterval: 0.3) }
        process.waitUntilExit()
        lock.withLock { self.process = nil }
        try checkCancelled()
        guard process.terminationStatus == 0 else { throw ForgeDiskError("wimlib a échoué sur install.wim (\(arguments[0])).") }
    }

    private func verify(_ files: [Entry], from root: URL, in target: URL, _ onProgress: @escaping (Flasher.Progress) -> Void) throws {
        let total = files.reduce(0) { $0 + $1.size }
        var meter = Meter(phase: .verifying, onProgress)
        var done: Int64 = 0
        for file in files {
            let destination = target.appending(path: file.path)
            if isSplit(file) {
                // Les morceaux contiennent leurs propres empreintes, que wimlib recalcule toutes.
                let folder = destination.deletingLastPathComponent()
                try runSplitter(["verify", folder.appending(path: "install.swm").path,
                                 "--ref=" + folder.appending(path: "install*.swm").path]) {}
            } else {
                let expected = try digest(root.appending(path: file.path)) { _ in }
                let base = done
                let actual = try digest(destination) { meter.report(base + $0, Double(base + $0) / Double(total)) }
                guard expected == actual else {
                    throw ForgeDiskError("La vérification a échoué sur \(file.path). La clé est probablement défectueuse.")
                }
            }
            done += file.size
        }
    }

    private func digest(_ url: URL, _ progress: (Int64) -> Void) throws -> SHA256.Digest {
        let fd = try Self.openFile(url.path, O_RDONLY)
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let buffer = AlignedBuffer(Flasher.chunkSize)
        var hash = SHA256(), total: Int64 = 0
        while true {
            try checkCancelled()
            let n = try readFully(fd, buffer.pointer, Flasher.chunkSize)
            if n == 0 { return hash.finalize() }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.pointer, count: n))
            total += Int64(n)
            progress(total)
        }
    }

    private static func openFile(_ path: String, _ flags: Int32) throws -> Int32 {
        let fd = open(path, flags | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw ForgeDiskError("\((path as NSString).lastPathComponent) : \(errnoText())") }
        return fd
    }
}
