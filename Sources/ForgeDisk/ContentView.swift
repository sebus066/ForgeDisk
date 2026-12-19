import ForgeDiskCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTarget = false

    var body: some View {
        HStack(spacing: 0) {
            PlateView(model: model)
            Group {
                switch model.stage {
                case .setup:
                    if model.step == .image { ImageStep(model: model) } else { DriveStep(model: model) }
                case .flashing(let progress): WorkView(model: model, progress: progress)
                case .done(let result): DoneView(model: model, result: result)
                case .failed(let message): FailedView(model: model, message: message)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper.ignoresSafeArea())
        }
        .frame(minWidth: 860, minHeight: 580)
        .tint(.copper)
        .onAppear { model.startWatching(); model.startCatalog() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshIfStale() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !model.isBusy else { return false }
            if url.isFileURL { model.load(url) } else {
                model.stage = .setup; model.step = .image; model.source = .link
                model.linkText = url.absoluteString
                model.resolveLink()
            }
            return true
        } isTargeted: { isDropTarget = $0 && !model.isBusy }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.copper, lineWidth: 4).padding(6).allowsHitTesting(false)
            }
        }
    }
}

private struct StepTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 26, weight: .medium, design: .serif)).accessibilityAddTraits(.isHeader)
    }
}

private struct Notice: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.orange.opacity(0.13), in: .rect(cornerRadius: 11))
    }
}

// MARK: Étape 1, l'image

private struct ImageStep: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle("Que veux-tu flasher ?")
            SourceTabs(selection: $model.source).onChange(of: model.source) { model.notice = nil }
            if let notice = model.notice { Notice(text: notice) }
            switch model.source {
            case .windows: WindowsPane(model: model)
            case .link: LinkPane(model: model)
            case .file: FilePane(model: model)
            case .pc, .raspberry, .boards, .network, .tools: catalog
            }
        }
        .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 18)
    }

    private var hint: String {
        switch model.source {
        case .pc: "Chercher un système pour PC ou Mac Intel"
        case .raspberry: "Chercher un système pour Raspberry Pi"
        case .boards: "Chercher une carte : Orange Pi, Banana Pi, Rock, Odroid…"
        case .network: "Chercher un pare-feu, un routeur ou un serveur"
        case .tools: "Chercher un outil de dépannage ou de sécurité"
        case .windows, .link, .file: ""
        }
    }

    @ViewBuilder private var catalog: some View {
        let systems = model.systems(model.source.family)
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Chercher", text: $model.search, prompt: Text(hint).foregroundStyle(.secondary)).textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button("Effacer la recherche", systemImage: "xmark.circle.fill") { model.search = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Color.card, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hairline) }
            if model.source == .raspberry {
                Picker("Modèle de Raspberry Pi", selection: $model.piModel) {
                    Text("Tous les modèles").tag("")
                    ForEach(Fiches.shared?.modeles ?? [], id: \.nom) { Text($0.titre).tag($0.nom) }
                }
                .labelsHidden().fixedSize().controlSize(.large)
                .help("Ne montrer que les images qui vont sur ce modèle")
            }
        }
        if !systems.isEmpty {
            SystemList(model: model, systems: systems).id("\(model.source)\(model.piModel)")
        } else {
            VStack(spacing: 12) {
                if !model.search.isEmpty, !model.catalog.systems.isEmpty {
                    let filter = model.source == .raspberry ? model.piModel : ""
                    Text("Rien ici pour « \(model.search) »\(filter.isEmpty ? "" : " avec le \(filter)").")
                    if !filter.isEmpty { Button("Chercher dans tous les modèles") { model.piModel = "" } }
                    // Le système cherché est peut-être rangé dans un autre onglet.
                    ForEach(AppModel.Source.allCases.filter { $0.family != nil && $0 != model.source }, id: \.self) { other in
                        let count = model.systems(other.family).count
                        if count > 0 { Button("Voir dans \(other.rawValue) (\(count))") { model.source = other } }
                    }
                } else if model.isRefreshing {
                    ProgressView()
                    Text("Recherche des dernières versions…")
                } else {
                    Text("Le catalogue ne répond pas. Vérifie ta connexion à Internet.")
                    Button("Réessayer", action: model.refreshCatalog)
                }
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        footer
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.isRefreshing {
                ProgressView().controlSize(.small)
                Text("Mise à jour de la liste…")
            } else if let date = model.catalog.checked {
                Text("Liste à jour \(updated(date))")
                Button("Actualiser", action: model.refreshCatalog)
            }
            if !model.isRefreshing, !model.catalog.unavailable.isEmpty {
                Text("Sans réponse : \(model.catalog.unavailable.joined(separator: ", "))").lineLimit(1).truncationMode(.tail)
            }
            Spacer()
            if model.storedBytes > 0 {
                Text("Images gardées : \(formatBytes(model.storedBytes))")
                Button("Supprimer…", action: model.removeDownloads)
            }
        }
        .font(.callout).foregroundStyle(.secondary).buttonStyle(.link).frame(height: 18)
    }

    private func updated(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? "à \(time)" : "le \(date.formatted(.dateTime.day().month(.wide))) à \(time)"
    }
}

/// Onglets à largeur naturelle : huit choix ne tiennent pas dans un sélecteur segmenté.
private struct SourceTabs: View {
    @Binding var selection: AppModel.Source

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppModel.Source.allCases, id: \.self) { source in
                let isSelected = source == selection
                Button { selection = source } label: {
                    Text(source.rawValue).fontWeight(isSelected ? .semibold : .regular).fixedSize()
                        .frame(maxWidth: .infinity).frame(height: 30)
                        .padding(.horizontal, 5)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Color.copper) : AnyShapeStyle(.primary))
                        .background { if isSelected { RoundedRectangle(cornerRadius: 8).fill(Color.selectedTab).shadow(color: .black.opacity(0.14), radius: 1.5, y: 1) } }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.hairline.opacity(0.6), in: .rect(cornerRadius: 10))
    }
}

/// Microsoft ne publie pas d'adresse fixe pour ses ISO : on ouvre sa page, puis ForgeDisk prépare la clé.
private struct WindowsPane: View {
    @ObservedObject var model: AppModel
    @Environment(\.openURL) private var openURL

    private let pages = [
        ("Windows 11", "PC à processeur Intel ou AMD", "https://www.microsoft.com/fr-fr/software-download/windows11"),
        ("Windows 11 Arm64", "PC à processeur ARM", "https://www.microsoft.com/fr-fr/software-download/windows11arm64"),
        ("Windows 10", "Plus de mises à jour de sécurité gratuites", "https://www.microsoft.com/fr-fr/software-download/windows10ISO"),
        ("Windows Server 2025", "Version d'évaluation de 180 jours", "https://www.microsoft.com/fr-fr/evalcenter/download-windows-server-2025"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1. Télécharge l'ISO chez Microsoft").font(.headline)
            VStack(spacing: 8) {
                ForEach(pages, id: \.0) { name, detail, address in
                    Button { if let url = URL(string: address) { openURL(url) } } label: {
                        HStack(spacing: 14) {
                            SystemLogo(system: .symbol("macwindow"), size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).font(.body.weight(.semibold))
                                Text(detail).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right").foregroundStyle(Color.copper)
                        }
                        .padding(9)
                        .background(Color.card, in: .rect(cornerRadius: 13))
                        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.hairline) }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Ouvre la page de Microsoft dans le navigateur")
                }
            }
            Text("2. Donne-la à ForgeDisk").font(.headline).padding(.top, 6)
            HStack(spacing: 12) {
                Button("Choisir l'ISO…", action: model.chooseImage).controlSize(.large).disabled(model.isLoadingImage)
                if model.isLoadingImage { ProgressView().controlSize(.small) }
                Text("ForgeDisk prépare une clé qui démarre, pour PC en UEFI.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if WindowsMedia.splitter == nil {
                Text("Les ISO récentes demandent l'outil gratuit wimlib. Dans le Terminal : **brew install wimlib**")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

private struct SystemList: View {
    @ObservedObject var model: AppModel
    let systems: [SystemImage]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(systems) { system in
                    SystemRow(system: system, isSelected: model.choice?.systemID == system.id) { model.choose(system) }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.automatic)
    }
}

private struct SystemRow: View {
    let system: SystemImage
    let isSelected: Bool
    let select: () -> Void
    @State private var isHovered = false
    @State private var showsFiche = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 14) {
                SystemLogo(system: system.logo)
                VStack(alignment: .leading, spacing: 3) {
                    Text(system.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(system.detail).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    if let size = system.downloadSize { Text(formatBytes(size)).monospacedDigit() }
                    if system.checksum == .none { Text("Sans empreinte").foregroundStyle(.orange) }
                    else if Downloader.isDownloaded(system) { Text("Déjà téléchargé").foregroundStyle(Color.copper) }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            .padding(10).padding(.trailing, 38)
            .background(Color.card, in: .rect(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(isSelected || isHovered ? Color.copper : Color.hairline, lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(system.detail)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .trailing) {
            Button("C'est quoi, \(system.name) ?", systemImage: "info.circle") { showsFiche = true }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 17)).foregroundStyle(.secondary)
                .frame(width: 36, height: 36).contentShape(.rect)
                .help("C'est quoi ?")
                .padding(.trailing, 8)
                .popover(isPresented: $showsFiche, arrowEdge: .trailing) { FicheView(system: system) { showsFiche = false; select() } }
        }
    }
}

/// Ce qu'est le système, avec un lien pour en savoir plus.
struct FicheView: View {
    let system: SystemImage
    let select: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let fiche = Fiches.fiche(system)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                SystemLogo(system: system.logo)
                Text(system.name).font(.system(size: 20, weight: .medium, design: .serif)).fixedSize(horizontal: false, vertical: true)
            }
            Text(fiche.text).font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if !fiche.details.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(fiche.details, id: \.self) { Text("•  " + $0).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text("Fichier"); Text(system.url.lastPathComponent).textSelection(.enabled) }
                let models = Fiches.models(of: system)
                if !models.isEmpty { GridRow { Text("Modèles"); Text(models.joined(separator: ", ")) } }
                if let size = system.downloadSize { GridRow { Text("Taille"); Text(formatBytes(size)) } }
                GridRow {
                    Text("Empreinte")
                    Text(system.checksum == .none ? "Non publiée : l'image ne pourra pas être contrôlée" : "Publiée : l'image sera contrôlée avant le flash")
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let site = fiche.site {
                    Button { openURL(site) } label: { Label(fiche.siteLabel, systemImage: "arrow.up.right") }.buttonStyle(.plain).foregroundStyle(Color.copper)
                }
                Spacer()
                Button("Choisir", action: select)
            }
        }
        .padding(20).frame(width: 400)
    }
}

private struct LinkPane: View {
    @ObservedObject var model: AppModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            TextField("https://… ou auteur/projet sur GitHub", text: $model.linkText)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit(model.resolveLink)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Color.card, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(isFocused ? Color.copper : Color.hairline) }
            Button("Chercher", action: model.resolveLink)
                .controlSize(.large)
                .disabled(model.linkText.isEmpty || model.isResolvingLink)
        }
        .onAppear { isFocused = true }
        if model.isResolvingLink {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.linkResults.isEmpty {
            VStack(spacing: 8) {
                Text("Colle le lien direct d'une image, ou l'adresse d'un dépôt GitHub.")
                Text("Pour un dépôt, ForgeDisk liste les images de ses dernières versions publiées.")
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SystemList(model: model, systems: model.linkResults)
        }
    }
}

private struct FilePane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            if model.isLoadingImage {
                ProgressView()
                Text("Lecture de l'image…").foregroundStyle(.secondary)
            } else {
                Image(systemName: "square.and.arrow.down").font(.system(size: 38, weight: .light)).foregroundStyle(Color.copper)
                Text("Dépose une image ici").font(.title3.weight(.medium))
                Text("img, iso, gz, xz, bz2, zip ou zst").foregroundStyle(.secondary)
                Button("Choisir un fichier…", action: model.chooseImage).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.card, in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.copper.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
        }
        .padding(.bottom, 8)
    }
}

// MARK: Étape 2, le disque

private struct DriveStep: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle("Sur quel disque ?")
            Text("Tout son contenu sera effacé. Les disques internes du Mac ne sont jamais proposés.")
                .foregroundStyle(.secondary)
            if let notice = model.notice { Notice(text: notice) }
            if model.drives.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "externaldrive.badge.plus").font(.system(size: 44, weight: .light)).foregroundStyle(Color.copper)
                    Text("Branche une clé USB ou une carte SD").font(.title3.weight(.medium))
                    Text("Elle apparaîtra ici toute seule.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.drives) { drive in
                            DriveRow(drive: drive, obstacle: model.obstacles[drive.id], isSelected: drive.id == model.selectedID) {
                                model.selectedID = drive.id
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 18)
    }
}

private struct DriveRow: View {
    let drive: Drive
    let obstacle: String?
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 14) {
                Image(systemName: drive.bus == "Secure Digital" ? "sdcard.fill" : "externaldrive.fill")
                    .font(.system(size: 24)).foregroundStyle(Color.copper).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(drive.name).font(.body.weight(.semibold)).lineLimit(1)
                    Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                Text(formatBytes(drive.size)).monospacedDigit()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.copper) : AnyShapeStyle(.tertiary))
            }
            .padding(10)
            .background(Color.card, in: .rect(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(isSelected ? Color.copper : Color.hairline, lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(obstacle != nil)
        .opacity(obstacle == nil ? 1 : 0.55)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitle: String {
        if let obstacle { return obstacle }
        let names = drive.volumes.isEmpty ? "Aucun volume lisible" : drive.volumes.joined(separator: ", ")
        return drive.isLarge ? "Grand disque : \(names)" : names
    }
}

// MARK: Travail en cours et résultat

private struct WorkView: View {
    @ObservedObject var model: AppModel
    let progress: Flasher.Progress

    private struct Item { let title: String; let phases: [Flasher.Phase] }
    private var items: [Item] {
        var items = [Item(title: "Flash", phases: [.preparing, .writing, .finishing]),
                     Item(title: "Vérification du disque", phases: [.verifying])]
        if case .system = model.choice {
            items = [Item(title: "Téléchargement", phases: [.downloading]), Item(title: "Contrôle de l'image", phases: [.checking])] + items
        }
        return items
    }

    var body: some View {
        let current = items.firstIndex { $0.phases.contains(progress.phase) } ?? 0
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(title)
            Text(detail).foregroundStyle(.secondary).monospacedDigit().padding(.top, 8)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 14) {
                        Image(systemName: index < current ? "checkmark.circle.fill" : index == current ? "circle.inset.filled" : "circle")
                            .font(.title2)
                            .foregroundStyle(index <= current ? AnyShapeStyle(Color.copper) : AnyShapeStyle(.tertiary))
                        Text(item.title).font(.title3.weight(index == current ? .semibold : .regular))
                            .foregroundStyle(index <= current ? .primary : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 34)
            Spacer()
            Button(model.isCancelling ? "Annulation…" : "Annuler", action: model.cancel)
                .controlSize(.large)
                .disabled(model.isCancelling || progress.phase == .finishing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 34).padding(.top, 64).padding(.bottom, 26)
    }

    private var title: String {
        switch progress.phase {
        case .downloading: "Téléchargement"
        case .checking: "Contrôle de l'image"
        case .preparing: "Préparation du disque"
        case .writing: "Flash"
        case .finishing: "Finalisation"
        case .verifying: "Vérification"
        }
    }

    private var isWindows: Bool { if case .file(let file) = model.choice { file.isWindows } else { false } }

    private var detail: String {
        switch progress.phase {
        case .checking: return "Comparaison avec l'empreinte officielle. Rien n'est encore effacé."
        case .preparing where isWindows: return "Effacement de la clé et lecture de l'ISO."
        case .preparing: return "macOS va te demander ton mot de passe pour ce disque."
        case .finishing: return "Ne débranche pas le disque."
        case .downloading, .writing, .verifying:
            guard progress.bytes > 0 else { return "Démarrage…" }
            var text = "\(formatBytes(progress.bytes)) à \(formatBytes(Int64(progress.bytesPerSecond)))/s"
            if let f = progress.fraction, f > 0.02, progress.bytesPerSecond > 0 {
                text += ", reste \(duration(Double(progress.bytes) / f * (1 - f) / progress.bytesPerSecond))"
            }
            return text
        }
    }
}

private struct DoneView: View {
    @ObservedObject var model: AppModel
    let result: Flasher.Result

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepTitle("Flashé et vérifié")
            Text(result.ejected ? "Tu peux retirer le disque." : "Éjecte le disque dans le Finder avant de le retirer.")
                .font(.title3)
            Text("\(formatBytes(result.bytes)) en \(duration(result.seconds))").foregroundStyle(.secondary)
            if !result.isLikelyBootable {
                Notice(text: "Cette image n'a pas de table de partitions : l'appareil risque de ne pas démarrer dessus.").padding(.top, 8)
            }
            Spacer()
            HStack(spacing: 10) {
                Button("Flasher la même sur un autre disque") { model.startOver(keepingImage: true) }
                Button("Autre image") { model.startOver(keepingImage: false) }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 34).padding(.top, 64).padding(.bottom, 26)
    }
}

private struct FailedView: View {
    @ObservedObject var model: AppModel
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepTitle("Ça n'a pas marché")
            Text(message).font(.title3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Réessayer") { model.startOver(keepingImage: true) }.controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 34).padding(.top, 64).padding(.bottom, 26)
    }
}

private func duration(_ seconds: Double) -> String {
    Duration.seconds(max(1, seconds.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
}
