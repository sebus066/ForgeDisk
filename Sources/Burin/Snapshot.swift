#if DEBUG
@testable import BurinCore
import SwiftUI

/// Contrôle visuel, absent de la version finale : BURIN_SNAPSHOT=dossier enregistre chaque écran en PNG.
@MainActor
enum Snapshot {
    static func runIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["BURIN_SNAPSHOT"] else { return }
        let drives = [
            Drive(id: "disk4", name: "SanDisk Ultra", size: 31_914_983_424, bus: "USB", volumes: ["RASPI"], isWritable: true, isVirtual: false),
            Drive(id: "disk5", name: "Built In SDXC Reader", size: 1_977_614_336, bus: "Secure Digital", volumes: [], isWritable: true, isVirtual: false),
            Drive(id: "disk6", name: "Samsung T7", size: 1_000_204_886_016, bus: "USB", volumes: ["Sauvegarde"], isWritable: true, isVirtual: false),
        ]
        let image = ImageInfo(url: URL(fileURLWithPath: "/tmp/2026-11-18-raspios-trixie-arm64-lite.img.xz"), kind: .xz,
                              fileSize: 500_000_000, exactSize: 2_900_000_000, minimumSize: 2_900_000_000,
                              zipEntry: nil, hasPartitionTable: true)
        func shot(_ name: String, _ configure: (AppModel) -> Void) {
            for scheme in [NSAppearance.Name.aqua, .darkAqua] {
                let model = AppModel()
                configure(model)
                let view = NSHostingView(rootView: ContentView(model: model))
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 520, height: 500),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                guard let frame = window.contentView?.superview,
                      let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                let suffix = scheme == .aqua ? "clair" : "sombre"
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(suffix).png"))
            }
        }
        shot("1-vide") { _ in }
        shot("2-pret") { $0.image = image; $0.drives = drives; $0.selectedID = "disk4"
            $0.obstacles = ["disk5": "Trop petit pour cette image"] }
        shot("3-gravure") { $0.stage = .flashing(.init(phase: .writing, fraction: 0.42, bytes: 1_218_000_000, bytesPerSecond: 38_000_000)) }
        shot("4-fini") { $0.stage = .done(.init(bytes: 2_900_000_000, sha256: "", seconds: 141, ejected: true)) }
        shot("5-echec") { $0.stage = .failed("La vérification a échoué : le contenu relu ne correspond pas à l'image.") }
        exit(0)
    }
}
#endif
