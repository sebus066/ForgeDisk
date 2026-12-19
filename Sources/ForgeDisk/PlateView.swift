import ForgeDiskCore
import SwiftUI

/// La plaque de cuivre, à gauche : résume le choix, dont le motif se trace pendant le travail.
struct PlateView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Rosette().stroke(Color.plateInk.opacity(0.38), lineWidth: 0.8)
                Rosette().trim(from: 0, to: engraved)
                    .stroke(Color.cut.opacity(0.9), lineWidth: 0.9)
                    .animation(.linear(duration: 0.25), value: engraved)
                center
            }
            .frame(width: 236, height: 236)
            .padding(.top, 54)
            Spacer(minLength: 16)
            footer
        }
        .padding(22)
        .frame(width: 292)
        .frame(maxHeight: .infinity)
        .background {
            LinearGradient(colors: [.plateLight, .plateDark], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .foregroundStyle(Color.cut)
    }

    /// Part du motif déjà tracée, sur l'ensemble du travail en cours.
    private var engraved: Double {
        switch model.stage {
        case .setup, .failed: 0
        case .done: 1
        case .flashing(let p): p.fraction ?? (p.phase == .finishing ? 1 : 0)
        }
    }

    @ViewBuilder private var center: some View {
        switch model.stage {
        case .flashing(let progress):
            if let fraction = progress.fraction {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 40, weight: .medium, design: .serif)).monospacedDigit()
            } else {
                ProgressView().controlSize(.large).environment(\.colorScheme, .dark)
            }
        case .done: Image(systemName: "checkmark").font(.system(size: 50, weight: .medium))
        case .failed: Image(systemName: "xmark").font(.system(size: 50, weight: .medium))
        case .setup:
            if let choice = model.choice { SystemLogo(system: choice.logo, size: 76) }
            else { Text("ForgeDisk").font(.system(size: 26, weight: .medium, design: .serif)) }
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 10) {
            row("Image", model.choice?.name ?? "À choisir", .image)
            row("Disque", model.workingDriveName ?? model.selected?.name ?? "À choisir", .drive)
            if case .setup = model.stage {
                Button(isDownload ? "Télécharger et flasher" : "Flasher", action: model.flash)
                    .buttonStyle(PrimaryPlateButton())
                    .disabled(!model.canFlash)
                    .padding(.top, 6)
            }
        }
    }

    private var isDownload: Bool {
        if case .system(let system) = model.choice { !Downloader.isDownloaded(system) } else { false }
    }

    private func row(_ label: String, _ value: String, _ step: AppModel.Step) -> some View {
        let isSetup = if case .setup = model.stage { true } else { false }
        let isCurrent = isSetup && model.step == step
        return Button { model.step = step } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.callout).opacity(0.8)
                Text(value).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.plateInk.opacity(isCurrent ? 0.55 : 0.25), in: .rect(cornerRadius: 11))
            .overlay { if isCurrent { RoundedRectangle(cornerRadius: 11).strokeBorder(Color.cut.opacity(0.55)) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(isSetup)
        .focusable(isSetup)
        .accessibilityLabel("\(label) : \(value)")
    }
}

extension ImageChoice {
    var logo: SystemImageLogo {
        switch self { case .file(let file): .symbol(file.isWindows ? "macwindow" : "opticaldisc.fill"); case .system(let system): system.logo }
    }
}

extension SystemImage {
    var logo: SystemImageLogo {
        switch family {
        case .link: return url.host() == "github.com" ? .brand(.github) : .symbol("link")
        case .raspberry:
            if name.hasPrefix("Raspberry Pi OS") { return .brand(.raspberrypi) }
            if name.hasPrefix("Ubuntu") { return .brand(.ubuntu) }
            return icon.map { .remote($0) } ?? .symbol("cpu")
        case .boards: return icon.map { .remote($0) } ?? .symbol("cpu")
        case .pc, .network, .tools:
            // Le plus précis d'abord : « Ubuntu MATE » avant « Ubuntu ».
            let brands: [(String, Logo)] = [
                ("Ubuntu MATE", .ubuntumate), ("Ubuntu", .ubuntu), ("Edubuntu", .ubuntu), ("Kubuntu", .kubuntu),
                ("Xubuntu", .xubuntu), ("Lubuntu", .lubuntu), ("Debian", .debian), ("Fedora", .fedora),
                ("Linux Mint", .linuxmint), ("Arch Linux", .archlinux), ("Artix", .artixlinux), ("AlmaLinux", .almalinux),
                ("Alpine", .alpinelinux), ("CentOS", .centos), ("EndeavourOS", .endeavouros), ("FreeBSD", .freebsd),
                ("Gentoo", .gentoo), ("NixOS", .nixos), ("GNOME", .gnome), ("Kali", .kalilinux), ("Proxmox", .proxmox),
                ("OpenWrt", .openwrt), ("OPNsense", .opnsense), ("Tails", .tails), ("TrueNAS", .truenas),
                ("OpenMediaVault", .openmediavault), ("Home Assistant", .homeassistant)]
            if let brand = brands.first(where: { name.hasPrefix($0.0) }) { return .brand(brand.1) }
            return .symbol(family == .network ? "network" : family == .tools ? "wrench.and.screwdriver.fill" : "desktopcomputer")
        }
    }
}
