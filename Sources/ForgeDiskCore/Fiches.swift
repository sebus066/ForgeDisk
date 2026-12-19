import Foundation

/// Descriptions des systèmes, lues dans Resources/fiches.json. La même règle existe en JavaScript, dans bureau/www/fiches.js.
public struct Fiches: Decodable, Sendable {
    struct Entry: Decodable, Sendable { let nom, site, texte: String }
    struct Word: Decodable, Sendable { let mot, texte: String }
    struct Board: Decodable, Sendable { let texte, site: String; let sansPage: [String] }
    let fiches: [Entry], mots: [Word], carte: Board

    public struct Fiche: Sendable { public let text: String, details: [String], site: URL?, siteLabel: String }

    public static let shared: Fiches? = {
        var file = Bundle.main.url(forResource: "fiches", withExtension: "json")
        #if DEBUG
        file = file ?? URL(fileURLWithPath: #filePath).appending(path: "../../../Resources/fiches.json").standardizedFileURL
        #endif
        return file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Fiches.self, from: $0) }
    }()

    public static func fiche(_ s: SystemImage) -> Fiche { shared?.find(s) ?? Fiche(text: s.detail, details: [], site: search(s.name), siteLabel: "Chercher sur le web") }

    static func search(_ name: String) -> URL? {
        let words = name.split { !($0.isLetter || $0.isNumber || $0 == ".") }.joined(separator: "+")
        return URL(string: "https://duckduckgo.com/" + (words.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""))
    }

    func find(_ s: SystemImage) -> Fiche {
        var text = s.detail, site = Self.search(s.name), label = "Chercher sur le web", rest = s.name
        switch s.family {
        case .boards:
            text = carte.texte.replacingOccurrences(of: "{nom}", with: s.name)
            // Le nom du fichier contient le modèle : Armbian_26.11_Orangepi5_…
            if let model = s.url.lastPathComponent.firstMatch(of: #/(?i)^Armbian_(?:community_)?[^_]+_([^_]+)_/#)?.1 {
                site = URL(string: carte.site + (carte.sansPage.contains(model.lowercased()) ? "" : model.lowercased())); label = "Page de la carte"
            }
            rest = s.detail
        case .link:
            if s.url.host() == "github.com", s.url.pathComponents.count > 2 {
                site = URL(string: "https://github.com/" + s.url.pathComponents[1...2].joined(separator: "/")); label = "Page du dépôt"
            }
            rest = ""
        default:
            if let f = fiches.filter({ s.name.lowercased().hasPrefix($0.nom.lowercased()) }).max(by: { $0.nom.count < $1.nom.count }) {
                text = f.texte; rest = String(s.name.dropFirst(f.nom.count))
                if !f.site.isEmpty { site = URL(string: f.site); label = "Site officiel" }
            }
        }
        let place = " " + rest.lowercased().split { " (),".contains($0) }.joined(separator: " ") + " "
        var details: [String] = []
        for m in mots where place.contains(" \(m.mot.lowercased()) ") && !details.contains(m.texte) { details.append(m.texte) }
        return Fiche(text: text, details: details, site: site, siteLabel: label)
    }
}
