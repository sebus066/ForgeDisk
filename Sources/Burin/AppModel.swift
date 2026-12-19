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

    /// Les deux étapes du choix, affichées à droite de la plaque.
    enum Step { case image, drive }
    enum Source: String, CaseIterable { case pc = "PC", raspberry = "Raspberry Pi", link = "Lien ou dépôt", file = "Fichier" }

    @Published var stage = Stage.setup
    @Published var step = Step.image
    @Published var source = Source.pc
    @Published var choice: ImageChoice?

    @Published var catalog: Catalog.Listing?
    @Published var search = ""
    @Published var linkText = ""
    @Published var linkResults: [SystemImage] = []
    @Published var isResolvingLink = false
    @Published var storedBytes: Int64 = 0

    @Published var isLoadingImage = false
    @Published var drives: [Drive] = []
    @Published var obstacles: [String: String] = [:]
    @Published var selectedID: String?
    @Published var notice: String?
    @Published var isCancelling = false
    /// Nom gardé pendant et après le travail, même une fois le disque éjecté.
    @Published var workingDriveName: String?
    var isDemo = false

    private var job: FlashJob?
    private var session: DASession?
    private var refreshTask: Task<Void, Never>?

    var isBusy: Bool { if case .flashing = stage { true } else { false } }
    var selected: Drive? { drives.first { $0.id == selectedID } }
    var canFlash: Bool { choice != nil && selected.map { obstacles[$0.id] == nil } == true && !isLoadingImage }

    // MARK: Disques

    /// macOS nous prévient des branchements : pas de scrutation permanente.
    func startWatching() {
        guard !isDemo, session == nil, let session = DASessionCreate(nil) else { return }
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
        let choice = choice
        refreshTask = Task {
            // Un branchement produit une rafale d'événements : on attend qu'elle se calme.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let outcome = await Task.detached { () -> Result<([Drive], [String: String]), Error> in
                Result {
                    let drives = try Drives.list()
                    var obstacles: [String: String] = [:]
                    if let choice { for d in drives { obstacles[d.id] = choice.obstacle(on: d) } }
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

    // MARK: Catalogue

    func loadCatalog() {
        storedBytes = Downloader.storedBytes()
        guard catalog == nil else { return }
        Task { catalog = await Catalog.load() }
    }

    func reloadCatalog() { catalog = nil; loadCatalog() }

    func systems(_ family: SystemImage.Family) -> [SystemImage] {
        let words = search.split(separator: " ")
        return (catalog?.systems ?? []).filter { system in
            system.family == family && words.allSatisfy { (system.name + " " + system.detail).localizedStandardContains($0) }
        }
    }

    func choose(_ system: SystemImage) {
        choice = .system(system)
        notice = system.checksum == .none
            ? "Ce lien n'a pas d'empreinte publiée : Burin ne pourra pas contrôler que le téléchargement est intact." : nil
        step = .drive
        refreshDrives()
    }

    func resolveLink() {
        let text = linkText
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, !isResolvingLink else { return }
        isResolvingLink = true
        linkResults = []
        notice = nil
        Task {
            do { linkResults = try await LinkResolver.resolve(text) } catch { notice = error.localizedDescription }
            isResolvingLink = false
        }
    }

    func removeDownloads() {
        let alert = NSAlert()
        alert.messageText = "Supprimer les images téléchargées ?"
        alert.informativeText = "Cela libère \(formatBytes(storedBytes)). Il faudra les télécharger à nouveau pour les graver."
        alert.addButton(withTitle: "Supprimer")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try Downloader.removeAll() } catch { notice = error.localizedDescription }
        storedBytes = Downloader.storedBytes()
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
        step = .image
        source = .file
        isLoadingImage = true
        notice = nil
        Task {
            let outcome = await Task.detached { Result { try ImageSource.inspect(url) } }.value
            isLoadingImage = false
            switch outcome {
            case .success(let info):
                choice = .file(info)
                step = .drive
                if !info.hasPartitionTable {
                    notice = "Cette image n'a pas de table de partitions : l'appareil risque de ne pas démarrer dessus. "
                        + "C'est courant avec les ISO de Windows."
                }
            case .failure(let error):
                choice = nil
                notice = error.localizedDescription
            }
            refreshDrives()
        }
    }

    // MARK: Gravure

    func flash() {
        guard let choice, let drive = selected, canFlash, confirm(choice, drive) else { return }
        let job = FlashJob(choice, on: drive)
        self.job = job
        workingDriveName = drive.name
        isCancelling = false
        stage = .flashing(.init(phase: .preparing, fraction: nil, bytes: 0, bytesPerSecond: 0))
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Gravure d'un disque")
        Task {
            let outcome = await Task.detached {
                Result {
                    try job.run { progress in
                        Task { @MainActor in
                            if AppModel.shared.job === job { AppModel.shared.stage = .flashing(progress) }
                        }
                    }
                }
            }.value
            self.job = nil
            ProcessInfo.processInfo.endActivity(activity)
            selectedID = nil
            switch outcome {
            case .success(let result): stage = .done(result); NSSound(named: "Glass")?.play()
            case .failure(let error as BurinError) where error == .cancelled: stage = .setup; workingDriveName = nil
            case .failure(let error): stage = .failed(error.localizedDescription); NSSound(named: "Basso")?.play()
            }
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            storedBytes = Downloader.storedBytes()
            refreshDrives()
        }
    }

    func startOver(keepingImage: Bool) {
        stage = .setup
        notice = nil
        workingDriveName = nil
        if !keepingImage { choice = nil }
        step = keepingImage && choice != nil ? .drive : .image
        refreshDrives()
    }

    func cancel() { isCancelling = true; job?.cancel() }

    private func confirm(_ choice: ImageChoice, _ drive: Drive) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Effacer « \(drive.name) » ?"
        var text = "Tout le contenu de ce disque de \(formatBytes(drive.size)) (\(drive.id)) sera définitivement remplacé par \(choice.name)."
        if !drive.volumes.isEmpty { text += "\n\nVolumes effacés : \(drive.volumes.joined(separator: ", "))." }
        if drive.isLarge { text += "\n\nAttention, c'est un grand disque : vérifie que ce n'est pas une sauvegarde." }
        if !choice.isVerifiable { text += "\n\nCette image n'a pas d'empreinte publiée : ne continue que si tu fais confiance à sa source." }
        alert.informativeText = text
        alert.addButton(withTitle: "Annuler")          // Entrée n'efface donc jamais rien
        alert.addButton(withTitle: "Effacer et graver").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
