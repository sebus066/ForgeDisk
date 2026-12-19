import SwiftUI

extension Color {
    private static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// Cuivre, pour les accents posés sur le fond.
    static let copper = adaptive(rgb(0xA3481F), rgb(0xE8935F))
    /// Papier d'épreuve : le fond de la partie droite.
    static let paper = adaptive(rgb(0xF6F5F3), rgb(0x1C1B1B))
    static let card = adaptive(rgb(0xFFFFFF), rgb(0x2A2827))
    static let selectedTab = adaptive(rgb(0xFFFFFF), rgb(0x4A4542))
    static let hairline = adaptive(rgb(0xE2DEDA), rgb(0x3A3735))
    /// Couleurs de la plaque, identiques en clair et en sombre.
    static let plateLight = Color(nsColor: rgb(0xB55A2E))
    static let plateDark = Color(nsColor: rgb(0x5A230E))
    static let plateInk = Color(nsColor: rgb(0x3A1406))
    static let cut = Color(nsColor: rgb(0xFFE9D6))
}

/// Rosace guillochée, le motif que les graveurs tracent d'un seul trait continu.
struct Rosette: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        // Le trait se referme après 23 tours ; les deux rayons laissent le centre libre.
        let turns = 23.0, lobes = 60.0, steps = 4600
        var path = Path()
        for i in 0...steps {
            let t = Double(i) / Double(steps) * turns * 2 * .pi
            let r = radius * (0.81 + 0.19 * cos(t * lobes / turns))
            let point = CGPoint(x: center.x + r * cos(t - .pi / 2), y: center.y + r * sin(t - .pi / 2))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

struct PrimaryPlateButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity).frame(height: 46)
            .foregroundStyle(isEnabled ? Color.plateInk : Color.cut.opacity(0.55))
            .background(isEnabled ? Color.cut.opacity(configuration.isPressed ? 0.8 : 1) : Color.plateInk.opacity(0.35),
                        in: .rect(cornerRadius: 11))
            .contentShape(.rect)
    }
}

/// Logo d'un système : dessin intégré pour les grands noms, icône du catalogue sinon.
struct SystemLogo: View {
    let system: SystemImageLogo
    var size: CGFloat = 44

    var body: some View {
        Group {
            switch system {
            case .brand(let logo):
                Image(nsImage: logo.image).resizable().scaledToFit()
                    .foregroundStyle(.white).padding(size * 0.2)
                    .frame(width: size, height: size)
                    .background(Color(nsColor: logo.color))
            case .remote(let url):
                RemoteIcon(url: url).padding(size * 0.12)
                    .frame(width: size, height: size)
                    .background(.white)
            case .symbol(let name):
                Image(systemName: name).font(.system(size: size * 0.46)).foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Color.plateLight)
            }
        }
        .clipShape(.rect(cornerRadius: size * 0.24))
        .accessibilityHidden(true)
    }
}

enum SystemImageLogo: Equatable { case brand(Logo), remote(URL), symbol(String) }

struct RemoteIcon: View {
    let url: URL
    @State private var image: NSImage?
    private static let cache = NSCache<NSURL, NSImage>()

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "cpu").foregroundStyle(Color.plateLight) }
        }
        .task(id: url) {
            if let known = Self.cache.object(forKey: url as NSURL) { image = known; return }
            guard let (data, _) = try? await URLSession.shared.data(from: url), data.count < 4 << 20,
                  let loaded = NSImage(data: data) else { return }
            Self.cache.setObject(loaded, forKey: url as NSURL)
            image = loaded
        }
    }
}
