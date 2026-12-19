#if DEBUG
@testable import ForgeDiskCore
import SwiftUI

/// Contrôle visuel, absent de la version finale : FORGEDISK_SNAPSHOT=dossier enregistre chaque écran en PNG.
@MainActor
enum Snapshot {
    static func runIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["FORGEDISK_SNAPSHOT"] else { return }
        Task { await run(folder); exit(0) }
    }

    private static func run(_ folder: String) async {
        let listing = await Catalog.refresh(Catalog.Listing(), file: URL(fileURLWithPath: "\(folder)/catalogue.json"))
        let drives = [
            Drive(id: "disk4", name: "SanDisk Ultra", size: 31_914_983_424, bus: "USB", volumes: ["RASPI"], isWritable: true, isVirtual: false),
            Drive(id: "disk5", name: "Built In SDXC Reader", size: 1_977_614_336, bus: "Secure Digital", volumes: [], isWritable: true, isVirtual: false),
            Drive(id: "disk6", name: "Samsung T7", size: 1_000_204_886_016, bus: "USB", volumes: ["Sauvegarde"], isWritable: true, isVirtual: false),
        ]
        let pi = listing.systems.first { $0.family == .raspberry }
        let links = (try? await LinkResolver.resolve("home-assistant/operating-system")) ?? []
        func shot(_ name: String, _ configure: (AppModel) -> Void) async {
            for scheme in [NSAppearance.Name.aqua, .darkAqua] {
                let model = AppModel()
                model.isDemo = true
                model.catalog = listing
                model.choice = pi.map { .system($0) }
                model.drives = drives
                model.obstacles = ["disk5": "Trop petit pour ce système"]
                configure(model)
                let view = NSHostingView(rootView: ContentView(model: model))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 900, height: 620),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
                window.titlebarAppearsTransparent = true
                window.appearance = NSAppearance(named: scheme)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .seconds(name.contains("pi") ? 2 : 0.5))   // laisse venir les icônes
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(scheme == .aqua ? "clair" : "sombre").png"))
            }
        }
        await shot("1-pc") { $0.choice = nil }
        for (i, name) in ["Ubuntu 2", "Raspberry Pi OS (Legacy, 32-bit) Lite", "Orange Pi 5"].enumerated() {
            guard let system = listing.systems.first(where: { $0.name.hasPrefix(name) }) else { continue }
            let view = NSHostingView(rootView: FicheView(system: system) {}.background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: i == 1 ? .darkAqua : .aqua)
            view.frame.size = view.fittingSize
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            try? await Task.sleep(for: .seconds(1))
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/fiche-\(i).png"))
        }
        await shot("2-pi") { $0.source = .raspberry }
        await shot("2-pi-modele") { $0.source = .raspberry; $0.piModel = "Pi Zero"; $0.choice = nil }
        await shot("2-pi-recherche") { $0.source = .raspberry; $0.search = "player" }
        await shot("2-cartes-pi") { $0.source = .boards; $0.choice = nil }
        await shot("2-reseau-pi") { $0.source = .network; $0.choice = nil }
        await shot("2-outils") { $0.source = .tools; $0.choice = nil }
        await shot("2-windows") { $0.source = .windows; $0.choice = nil }
        await shot("2-ailleurs") { $0.search = "opnsense"; $0.choice = nil }
        await shot("3-lien") { $0.source = .link; $0.linkText = "home-assistant/operating-system"; $0.linkResults = links }
        await shot("4-fichier") { $0.source = .file; $0.choice = nil }
        await shot("5-disque") { $0.step = .drive; $0.selectedID = "disk4" }
        await shot("6-flash") { $0.selectedID = "disk4"
            $0.stage = .flashing(.init(phase: .writing, fraction: 0.42, bytes: 1_218_000_000, bytesPerSecond: 38_000_000)) }
        await shot("7-fini") { $0.selectedID = "disk4"
            $0.stage = .done(.init(bytes: 2_900_000_000, sha256: "", seconds: 141, ejected: true)) }
        await shot("8-echec") { $0.stage = .failed("La vérification a échoué : le contenu relu ne correspond pas à l'image.") }
    }
}
#endif
