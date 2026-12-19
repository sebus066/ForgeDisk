import Foundation

/// Ce que l'utilisateur veut flasher : un fichier du Mac ou un système à télécharger.
public enum ImageChoice: Equatable, Sendable {
    case file(ImageInfo)
    case system(SystemImage)

    public var name: String {
        switch self { case .file(let i): i.name; case .system(let s): s.name }
    }
    public var systemID: String? { if case .system(let s) = self { s.id } else { nil } }
    public var isVerifiable: Bool {
        if case .system(let s) = self { s.checksum != .none } else { true }
    }

    public func obstacle(on drive: Drive) -> String? {
        if !drive.isWritable { return "Protégé en écriture" }
        switch self {
        case .system(let system):
            return system.minimumDriveSize > drive.size ? "Trop petit pour ce système" : nil
        case .file(let image):
            if image.minimumSize > drive.size { return "Trop petit pour cette image" }
            let disks = try? Drives.physicalDisks(containing: image.url.path)
            return disks?.contains(drive.id) == true ? "Contient l'image à flasher" : nil
        }
    }
}

/// Enchaîne téléchargement éventuel, contrôle, flash et vérification.
public final class FlashJob: @unchecked Sendable {
    private let choice: ImageChoice
    private let drive: Drive
    private let flasher = Flasher()
    private let windows = WindowsMedia()
    private let lock = NSLock()
    private var downloader: Downloader?
    private var cancelRequested = false

    public init(_ choice: ImageChoice, on drive: Drive) { self.choice = choice; self.drive = drive }

    public func cancel() {
        let current = lock.withLock { cancelRequested = true; return downloader }
        current?.cancel()
        flasher.cancel()
        windows.cancel()
    }

    /// Bloquant : à lancer hors du fil principal. Rien n'est effacé tant que l'image n'est pas prête.
    public func run(onProgress: @escaping (Flasher.Progress) -> Void) throws -> Flasher.Result {
        let image: ImageInfo
        switch choice {
        case .file(let info): image = info
        case .system(let system):
            if system.url.pathExtension.lowercased() == "zst", ImageStream.zstdTool == nil {
                throw ForgeDiskError("Les images .zst demandent l'outil zstd (brew install zstd).")
            }
            let downloader = Downloader(system, onProgress: onProgress)
            let cancelled = lock.withLock { self.downloader = downloader; return cancelRequested }
            if cancelled { throw ForgeDiskError.cancelled }
            image = try ImageSource.inspect(downloader.run())
        }
        if image.isWindows { return try windows.run(image: image, drive: drive, onProgress: onProgress) }
        var result = try flasher.run(image: image, drive: drive, onProgress: onProgress)
        result.isLikelyBootable = image.hasPartitionTable
        return result
    }
}
