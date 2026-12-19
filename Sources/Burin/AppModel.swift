import BurinCore
import DiskArbitration
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Stage {
        case setup
        case flashing(Flasher.Progress)
        case done(Flasher.Result)
        case failed(String)
    }

    @Published var stage = Stage.setup
    @Published var image: ImageInfo?
    @Published var isLoadingImage = false
    @Published var drives: [Drive] = []
    @Published var obstacles: [String: String] = [:]
    @Published var selectedID: String?
    @Published var notice: String?
    @Published var isCancelling = false

    private var flasher: Flasher?
    private var session: DASession?
    private var refreshTask: Task<Void, Never>?

    var isBusy: Bool { if case .flashing = stage { true } else { false } }
    var selected: Drive? { drives.first { $0.id == selectedID } }
    var canFlash: Bool { image != nil && selected.map { obstacles[$0.id] == nil } == true && !isLoadingImage }

    // MARK: Disques

    /// macOS nous prévient des branchements : pas de scrutation permanente.
    func startWatching() {
        guard session == nil, let session = DASessionCreate(nil) else { return }
        self.session = session
        let changed: DADiskAppearedCallback = { _, _ in
            MainActor.assumeIsolated { AppModel.shared.refreshDrives() }
        }
        DARegisterDiskAppearedCallback(session, nil, changed, nil)
        DARegisterDiskDisappearedCallback(session, nil, changed, nil)
        DASessionSetDispatchQueue(session, .main)
        refreshDrives()
    }

    func refreshDrives() {
        guard !isBusy else { return }
        refreshTask?.cancel()
        let image = image
        refreshTask = Task {
            // Un branchement produit une rafale d'événements : on attend qu'elle se calme.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let outcome = await Task.detached { () -> Result<([Drive], [String: String]), Error> in
                Result {
                    let drives = try Drives.list()
                    var obstacles: [String: String] = [:]
                    if let image { for d in drives { obstacles[d.id] = Flasher.obstacle(image: image, drive: d) } }
                    return (drives, obstacles)
                }
            }.value
            guard !Task.isCancelled, !isBusy else { return }
            switch outcome {
            case .success(let (found, blocked)):
                // La sélection ne survit que si c'est exactement le même disque.
                if let old = selected, !found.contains(old) { selectedID = nil }
                drives = found
                obstacles = blocked
                if let id = selectedID, blocked[id] != nil { selectedID = nil }
            case .failure(let error):
                drives = []; selectedID = nil
                notice = error.localizedDescription
            }
        }
    }

    // MARK: Image

    func chooseImage() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.message = "Choisis l'image à graver (.img, .iso, .xz, .gz, .bz2, .zip, .zst)"
        panel.prompt = "Choisir"
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    func load(_ url: URL) {
        guard !isBusy else { return }
        stage = .setup
        isLoadingImage = true
        notice = nil
        Task {
            let outcome = await Task.detached { Result { try ImageSource.inspect(url) } }.value
            isLoadingImage = false
            switch outcome {
            case .success(let info):
                image = info
                if !info.hasPartitionTable {
                    notice = "Cette image n'a pas de table de partitions : l'appareil risque de ne pas démarrer dessus. "
                        + "C'est courant avec les ISO de Windows."
                }
            case .failure(let error):
                image = nil
                notice = error.localizedDescription
            }
            refreshDrives()
        }
    }

    // MARK: Gravure

    func flash() {
        guard let image, let drive = selected, canFlash, confirm(image, drive) else { return }
        let flasher = Flasher()
        self.flasher = flasher
        isCancelling = false
        stage = .flashing(.init(phase: .preparing, fraction: nil, bytes: 0, bytesPerSecond: 0))
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Gravure d'un disque")
        Task {
            let outcome = await Task.detached {
                Result {
                    try flasher.run(image: image, drive: drive) { progress in
                        Task { @MainActor in
                            if AppModel.shared.flasher === flasher { AppModel.shared.stage = .flashing(progress) }
                        }
                    }
                }
            }.value
            self.flasher = nil
            ProcessInfo.processInfo.endActivity(activity)
            selectedID = nil
            switch outcome {
            case .success(let result): stage = .done(result); NSSound(named: "Glass")?.play()
            case .failure(let error as BurinError) where error == .cancelled: stage = .setup
            case .failure(let error): stage = .failed(error.localizedDescription); NSSound(named: "Basso")?.play()
            }
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            refreshDrives()
        }
    }

    func cancel() { isCancelling = true; flasher?.cancel() }

    private func confirm(_ image: ImageInfo, _ drive: Drive) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Effacer « \(drive.name) » ?"
        var text = "Tout le contenu de ce disque de \(formatBytes(drive.size)) (\(drive.id)) sera définitivement remplacé par \(image.name)."
        if !drive.volumes.isEmpty { text += "\n\nVolumes effacés : \(drive.volumes.joined(separator: ", "))." }
        if drive.isLarge { text += "\n\nAttention, c'est un grand disque : vérifie que ce n'est pas une sauvegarde." }
        alert.informativeText = text
        alert.addButton(withTitle: "Annuler")          // Entrée n'efface donc jamais rien
        alert.addButton(withTitle: "Effacer et graver").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
