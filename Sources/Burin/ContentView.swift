import BurinCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTarget = false

    var body: some View {
        Group {
            switch model.stage {
            case .setup: setup
            case .flashing(let progress): FlashingView(model: model, progress: progress)
            case .done(let result): DoneView(model: model, result: result)
            case .failed(let message): FailedView(model: model, message: message)
            }
        }
        .padding(24)
        .frame(width: 520, height: 500)
        .tint(.burin)
        .onAppear { model.startWatching() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !model.isBusy else { return false }
            model.load(url)
            return true
        } isTargeted: { isDropTarget = $0 && !model.isBusy }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.burin, lineWidth: 3).padding(6)
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Image").font(.headline)
            imageRow
            if let notice = model.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Disque à effacer").font(.headline).padding(.top, 8)
            driveList
            Button(action: model.flash) {
                Text("Graver").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .disabled(!model.canFlash)
        }
    }

    private var imageRow: some View {
        HStack(spacing: 12) {
            Image(systemName: model.image == nil ? "doc.badge.plus" : "opticaldisc.fill")
                .font(.title).foregroundStyle(Color.burin).frame(width: 34)
            if model.isLoadingImage {
                ProgressView().controlSize(.small)
                Text("Lecture de l'image…")
            } else if let image = model.image {
                VStack(alignment: .leading, spacing: 2) {
                    Text(image.name).lineLimit(1).truncationMode(.middle).help(image.url.path)
                    Text(detail(image)).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("Dépose une image ici").foregroundStyle(.secondary)
            }
            Spacer()
            Button(model.image == nil ? "Choisir…" : "Changer…", action: model.chooseImage)
                .disabled(model.isLoadingImage)
        }
        .padding(12)
        .frame(minHeight: 62)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    private func detail(_ image: ImageInfo) -> String {
        if image.kind == .raw { return formatBytes(image.fileSize) }
        guard let size = image.exactSize else { return "\(formatBytes(image.fileSize)), compressée" }
        return "\(formatBytes(size)) une fois décompressée"
    }

    private var driveList: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(model.drives) { drive in
                    DriveRow(drive: drive, obstacle: model.obstacles[drive.id], isSelected: drive.id == model.selectedID) {
                        model.selectedID = drive.id
                    }
                }
            }
            .padding(6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        .overlay {
            if model.drives.isEmpty {
                VStack(spacing: 4) {
                    Text("Branche une clé USB ou une carte SD")
                    Text("Les disques internes du Mac ne sont jamais proposés.").font(.callout)
                }
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DriveRow: View {
    let drive: Drive
    let obstacle: String?
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: drive.bus == "Secure Digital" ? "sdcard.fill" : "externaldrive.fill")
                    .font(.title2).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.name).lineLimit(1)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(formatBytes(drive.size)).monospacedDigit()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.burin) : AnyShapeStyle(.tertiary))
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(isSelected ? Color.burin.opacity(0.16) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(obstacle != nil)
        .opacity(obstacle == nil ? 1 : 0.5)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitle: String {
        if let obstacle { return obstacle }
        let names = drive.volumes.isEmpty ? "Aucun volume lisible" : drive.volumes.joined(separator: ", ")
        return drive.isLarge ? "Grand disque : \(names)" : names
    }
}

private struct FlashingView: View {
    @ObservedObject var model: AppModel
    let progress: Flasher.Progress

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text(title).font(.title2.weight(.semibold))
            if let fraction = progress.fraction {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 64, weight: .light)).monospacedDigit()
                ProgressView(value: fraction)
            } else {
                ProgressView(value: nil as Double?).progressViewStyle(.linear)
            }
            Text(detail).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button(model.isCancelling ? "Annulation…" : "Annuler", action: model.cancel)
                .controlSize(.large)
                .disabled(model.isCancelling || progress.phase == .finishing)
        }
    }

    private var title: String {
        switch progress.phase {
        case .preparing: "Préparation du disque"
        case .writing: "Gravure"
        case .finishing: "Finalisation"
        case .verifying: "Vérification"
        }
    }

    private var detail: String {
        switch progress.phase {
        case .preparing: return "macOS va te demander ton mot de passe pour ce disque."
        case .finishing: return "Ne débranche pas le disque."
        default:
            var text = "\(formatBytes(progress.bytes)) à \(formatBytes(Int64(progress.bytesPerSecond)))/s"
            if let f = progress.fraction, f > 0.02, progress.bytesPerSecond > 0 {
                let left = Double(progress.bytes) / f * (1 - f) / progress.bytesPerSecond
                text += ", reste \(duration(left))"
            }
            return text
        }
    }
}

private struct DoneView: View {
    @ObservedObject var model: AppModel
    let result: Flasher.Result

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(.green)
            Text("Gravé et vérifié").font(.title2.weight(.semibold))
            Text("\(formatBytes(result.bytes)) en \(duration(result.seconds)). "
                 + (result.ejected ? "Tu peux retirer le disque." : "Éjecte le disque dans le Finder avant de le retirer."))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            HStack {
                Button("Autre image") { model.image = nil; model.notice = nil; model.stage = .setup }
                Button("Graver la même sur un autre disque") { model.stage = .setup }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
    }
}

private struct FailedView: View {
    @ObservedObject var model: AppModel
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "xmark.octagon.fill").font(.system(size: 60)).foregroundStyle(.red)
            Text("La gravure a échoué").font(.title2.weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            Spacer()
            Button("Réessayer") { model.stage = .setup }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

private func duration(_ seconds: Double) -> String {
    Duration.seconds(max(1, seconds.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
}

extension Color {
    /// Le cuivre d'une plaque à graver.
    static let burin = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0.90, green: 0.55, blue: 0.35, alpha: 1)
            : NSColor(red: 0.69, green: 0.32, blue: 0.15, alpha: 1)
    })
}
