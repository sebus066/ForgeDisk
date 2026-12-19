import ForgeDiskCore
import DiskArbitration
import Network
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
    enum Source: String, CaseIterable { case pc = "PC", windows = "Windows", raspberry = "Raspberry Pi", boards = "Orange Pi & co"
        case network = "Réseau", tools = "Outils", link = "Lien", file = "Fichier"

        var family: SystemImage.Family? {
            switch self {
            case .pc: .pc
            case .raspberry: .raspberry
            case .boards: .boards
            case .network: .network
            case .tools: .tools
            case .windows, .link, .file: nil
            }
        }
    }

    @Published var stage = Stage.setup
    @Published var step = Step.image
    @Published var source = Source.pc
    @Published var choice: ImageChoice?

    @Published var catalog = Catalog.Listing()
    @Published var isRefreshing = false
    @Published var search = ""
    /// Modèle de Raspberry Pi choisi dans le filtre, gardé d'une ouverture à l'autre. Vide : tous.
    @Published var piModel = UserDefaults.standard.string(forKey: "modelePi") ?? "" {
        didSet { if !isDemo { UserDefaults.standard.set(piModel, forKey: "modelePi") } }
    }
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
    private var lastAttempt = Date.distantPast
    private var network: NWPathMonitor?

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

    /// Affiche la dernière liste connue, puis la garde à jour tant que l'app est ouverte :
    /// au lancement, chaque heure, au retour dans l'app et au retour du réseau.
    func startCatalog() {
        storedBytes = Downloader.storedBytes()
        guard !isDemo, network == nil else { return }
        catalog = Catalog.stored()
        let monitor = NWPathMonitor()
        network = monitor
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in AppModel.shared.refreshIfStale() }
        }
        monitor.start(queue: .main)
        Task {
            while true {
                refreshIfStale()
                // L'horloge murale continue pendant la veille, contrairement à une attente d'une heure.
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func refreshIfStale() {
        let age = -(catalog.checked ?? .distantPast).timeIntervalSinceNow
        // Liste absente ou vieille d'une heure, sans insister plus d'une fois toutes les 30 secondes.
        // La liste gardée par une ancienne version ne dit pas quels Raspberry Pi vont avec chaque image.
        let lacksModels = catalog.systems.contains { $0.family == .raspberry && $0.devices == nil }
        if age > 3600 || age < 0 || lacksModels || !catalog.unavailable.isEmpty, lastAttempt.timeIntervalSinceNow < -30 { refreshCatalog() }
    }

    func refreshCatalog() {
        guard !isRefreshing, !isBusy, !isDemo else { return }
        isRefreshing = true
        lastAttempt = Date()
        let previous = catalog
        // Au tout premier lancement, les systèmes s'affichent au fur et à mesure. Ensuite, la liste change d'un coup.
        let isFirst = previous.systems.isEmpty
        Task {
            let listing = await Catalog.refresh(previous) { partial in
                if isFirst { await MainActor.run { AppModel.shared.catalog = partial } }
            }
            catalog = listing
            isRefreshing = false
        }
    }

    func systems(_ family: SystemImage.Family?) -> [SystemImage] {
        let words = search.split(separator: " ")
        return catalog.systems.filter { system in
            (family == nil || system.family == family) && Fiches.fits(system, model: piModel) && words.allSatisfy { (system.name + " " + system.detail).localizedStandardContains($0) }
        }
    }

    func choose(_ system: SystemImage) {
        choice = .system(system)
        notice = system.checksum == .none
            ? "Cette image n'a pas d'empreinte publiée : ForgeDisk ne pourra pas contrôler que le téléchargement est intact." : nil
        step = .drive
        refreshDrives()
        guard system.downloadSize == nil else { return }
        // Taille absente du catalogue : on la demande au site, pour écarter les disques trop petits.
        Task {
            let measured = await Catalog.measured(system)
            guard !isBusy, choice == .system(system), measured.downloadSize != nil else { return }
            choice = .system(measured)
            refreshDrives()
        }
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
        alert.informativeText = "Cela libère \(formatBytes(storedBytes)). Il faudra les télécharger à nouveau pour les flasher."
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
        panel.message = "Choisis l'image à flasher (.img, .iso, .xz, .gz, .bz2, .zip, .zst)"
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
                if info.isWindows {
                    source = .windows
                } else if !info.hasPartitionTable {
                    notice = "Cette image n'a pas de table de partitions : l'appareil risque de ne pas démarrer dessus."
                }
            case .failure(let error):
                choice = nil
                notice = error.localizedDescription
            }
            refreshDrives()
        }
    }

    // MARK: Flash

    func flash() {
        guard let choice, let drive = selected, canFlash, confirm(choice, drive) else { return }
        let job = FlashJob(choice, on: drive)
        self.job = job
        workingDriveName = drive.name
        isCancelling = false
        stage = .flashing(.init(phase: .preparing, fraction: nil, bytes: 0, bytesPerSecond: 0))
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Flash d'un disque")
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
            case .failure(let error as ForgeDiskError) where error == .cancelled: stage = .setup; workingDriveName = nil
            case .failure(let error): stage = .failed(error.localizedDescription); NSSound(named: "Basso")?.play()
            }
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            storedBytes = Downloader.storedBytes()
            refreshDrives()
            refreshIfStale()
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
        alert.addButton(withTitle: "Effacer et flasher").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
