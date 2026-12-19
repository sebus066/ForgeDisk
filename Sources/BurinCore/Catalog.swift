import CryptoKit
import Foundation

/// Un système proposé au téléchargement. Son empreinte vient toujours d'une source HTTPS officielle.
public struct SystemImage: Identifiable, Hashable, Sendable {
    public enum Family: String, Sendable { case pc = "PC", raspberry = "Raspberry Pi", link = "Lien" }
    public enum Checksum: Hashable, Sendable {
        case download(String)    // empreinte du fichier téléchargé
        case extracted(String)   // empreinte de l'image une fois décompressée
        case none                // lien personnel dont l'auteur ne publie pas d'empreinte
        public var value: String { switch self { case .download(let v), .extracted(let v): v; case .none: "" } }
    }

    public let family: Family
    public let name: String
    public let detail: String
    public let url: URL
    public let downloadSize: Int64?
    public let extractedSize: Int64?
    public let checksum: Checksum
    public let icon: URL?

    public var id: String { family.rawValue + name + url.absoluteString }
    /// Place nécessaire sur le disque à graver, si on la connaît.
    public var minimumDriveSize: Int64 { extractedSize ?? downloadSize ?? 0 }

    public init(family: Family, name: String, detail: String, url: URL, downloadSize: Int64?,
                extractedSize: Int64?, checksum: Checksum, icon: URL? = nil) {
        self.family = family; self.name = name; self.detail = detail; self.url = url
        self.downloadSize = downloadSize; self.extractedSize = extractedSize; self.checksum = checksum
        self.icon = icon
    }

    /// Distingue les versions d'un même nom de fichier dans le dossier de téléchargement.
    var cacheKey: String {
        let source = checksum == .none
            ? SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
            : checksum.value
        return String(source.prefix(12))
    }
}

public enum Catalog {
    public struct Listing: Sendable {
        public var systems: [SystemImage] = []
        /// Sources qui n'ont pas répondu : les autres restent utilisables.
        public var unavailable: [String] = []
    }

    public static func load() async -> Listing {
        let sources: [(String, @Sendable () async throws -> [SystemImage])] = [
            ("Ubuntu", ubuntu), ("Linux Mint", mint), ("Debian", debian),
            ("Fedora", fedora), ("Arch Linux", arch), ("Raspberry Pi", raspberry),
        ]
        return await withTaskGroup(of: (Int, [SystemImage]?).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    let found = try? await source.1()
                    return (index, found?.isEmpty == false ? found : nil)
                }
            }
            var results = [[SystemImage]?](repeating: nil, count: sources.count)
            for await (index, systems) in group { results[index] = systems }
            var listing = Listing()
            for (source, systems) in zip(sources, results) {
                if let systems { listing.systems += systems } else { listing.unavailable.append(source.0) }
            }
            return listing
        }
    }

    // MARK: PC

    @Sendable private static func ubuntu() async throws -> [SystemImage] {
        struct Index: Decodable {
            struct Product: Decodable { let versions: [String: Version] }
            struct Version: Decodable { let items: [String: Item] }
            struct Item: Decodable { let path: String?; let size: Int64?; let sha256: String? }
            let products: [String: Product]
        }
        let index = try JSONDecoder().decode(Index.self, from:
            await fetch("https://releases.ubuntu.com/streams/v1/com.ubuntu.releases:ubuntu.json"))
        var releases: [(version: String, item: Index.Item)] = []
        for (key, product) in index.products {
            let parts = key.split(separator: ":")   // com.ubuntu.releases:ubuntu:desktop:26.04:amd64
            guard parts.count == 5, parts[2] == "desktop", parts[4] == "amd64",
                  let latest = product.versions.keys.max(by: older),
                  let item = product.versions[latest]?.items["iso"] else { continue }
            releases.append((String(parts[3]), item))
        }
        releases.sort { older($1.version, $0.version) }
        // Versions longue durée : avril des années paires.
        func isLTS(_ v: String) -> Bool { v.hasSuffix(".04") && (Int(v.prefix(2)) ?? 1) % 2 == 0 }
        let lts = releases.first { isLTS($0.version) }
        let newest = releases.first.flatMap { $0.version == lts?.version ? nil : $0 }
        return [(lts, "Version longue durée, conseillée"), (newest, "Dernière version")].compactMap { release, note in
            guard let release, let path = release.item.path, let sha = release.item.sha256 else { return nil }
            return pc("Ubuntu \(release.version)", note, "https://releases.ubuntu.com/\(path)", release.item.size, sha)
        }
    }

    @Sendable private static func fedora() async throws -> [SystemImage] {
        struct Release: Decodable {
            let version, arch, link, variant: String
            let sha256, size: String?
        }
        let releases = try JSONDecoder().decode([Release].self, from: await fetch("https://fedoraproject.org/releases.json"))
            .filter { $0.arch == "x86_64" && Int($0.version) != nil && $0.link.hasSuffix(".iso") }
        guard let latest = releases.compactMap({ Int($0.version) }).max() else { return [] }
        return [("Workstation", "Bureau GNOME"), ("KDE", "Bureau KDE Plasma")].compactMap { variant, note in
            guard let r = releases.first(where: { $0.version == "\(latest)" && $0.variant == variant }),
                  let sha = r.sha256 else { return nil }
            return pc("Fedora \(latest) \(variant)", note, r.link, r.size.flatMap { Int64($0) }, sha)
        }
    }

    @Sendable private static func debian() async throws -> [SystemImage] {
        let root = "https://cdimage.debian.org/debian-cd/"
        async let installer = sums(root + "current/amd64/iso-cd/SHA256SUMS")
        async let live = sums(root + "current-live/amd64/iso-hybrid/SHA256SUMS")
        let wanted: [(String, String, String, [(String, String)])] = try await [
            ("-amd64-gnome.iso", "Bureau GNOME, utilisable sans installer", root + "current-live/amd64/iso-hybrid/", live),
            ("-amd64-kde.iso", "Bureau KDE Plasma, utilisable sans installer", root + "current-live/amd64/iso-hybrid/", live),
            ("-amd64-xfce.iso", "Bureau Xfce, léger, utilisable sans installer", root + "current-live/amd64/iso-hybrid/", live),
            ("-amd64-netinst.iso", "Petit installateur, télécharge le reste", root + "current/amd64/iso-cd/", installer),
        ]
        return await withSizes(wanted.compactMap { suffix, note, folder, files in
            guard let (file, sha) = files.first(where: {
                $0.0.hasSuffix(suffix) && $0.0.range(of: #"^debian-(live-)?\d"#, options: .regularExpression) != nil
            }) else { return nil }
            let version = file.split(separator: "-").first { $0.first?.isNumber == true } ?? ""
            let key = String(suffix.dropFirst("-amd64-".count).dropLast(4))
            return pc("Debian \(version) \(editions[key] ?? key)", note, folder + file, nil, sha)
        })
    }

    @Sendable private static func mint() async throws -> [SystemImage] {
        let root = "https://mirrors.edge.kernel.org/linuxmint/stable/"
        let page = String(decoding: try await fetch(root), as: UTF8.self)
        let versions = page.matches(of: #/href="([0-9.]+)\/"/#).map { String($0.1) }.sorted { older($1, $0) }
        // Un dossier peut exister avant la sortie officielle : on prend le premier qui est complet.
        for version in versions.prefix(3) {
            guard let files = try? await sums(root + version + "/sha256sum.txt") else { continue }
            let found = [("cinnamon", "Bureau Cinnamon, le plus courant"), ("xfce", "Bureau Xfce, léger")].compactMap { edition, note in
                files.first { $0.0.contains("-\(edition)-64bit") && $0.0.hasSuffix(".iso") && !$0.0.contains("beta") }.map {
                    pc("Linux Mint \(version) \(editions[edition] ?? edition)", note, root + version + "/" + $0.0, nil, $0.1)
                }
            }
            if !found.isEmpty { return await withSizes(found) }
        }
        return []
    }

    @Sendable private static func arch() async throws -> [SystemImage] {
        let root = "https://geo.mirror.pkgbuild.com/iso/latest/"
        guard let (file, sha) = try await sums(root + "sha256sums.txt")
            .first(where: { $0.0.range(of: #"^archlinux-\d.*\.iso$"#, options: .regularExpression) != nil }) else { return [] }
        return await withSizes([pc("Arch Linux", "Installation en ligne de commande", root + file, nil, sha)])
    }

    private static let editions = ["gnome": "GNOME", "kde": "KDE", "xfce": "Xfce", "cinnamon": "Cinnamon",
                                   "netinst": "installation réseau"]

    private static func pc(_ name: String, _ detail: String, _ url: String, _ size: Int64?, _ sha: String) -> SystemImage {
        SystemImage(family: .pc, name: name, detail: detail, url: URL(string: url)!, downloadSize: size,
                    extractedSize: nil, checksum: .download(sha.lowercased()))
    }

    // MARK: Raspberry Pi

    @Sendable private static func raspberry() async throws -> [SystemImage] {
        // Le catalogue public de l'outil officiel Raspberry Pi Imager.
        try parseRaspberry(await fetch("https://downloads.raspberrypi.com/os_list_imagingutility_v4.json"))
    }

    static func parseRaspberry(_ data: Data) throws -> [SystemImage] {
        struct Entry: Decodable {
            let name: String
            let description, icon, url, extract_sha256, image_download_sha256: String?
            let extract_size, image_download_size: Int64?
            let subitems: [Entry]?
        }
        struct Root: Decodable { let os_list: [Entry] }
        var systems: [SystemImage] = []
        func walk(_ entries: [Entry]) {
            for entry in entries {
                if let children = entry.subitems { walk(children); continue }
                guard let text = entry.url, var parts = URLComponents(string: text) else { continue }
                parts.scheme = "https"
                let checksum: SystemImage.Checksum
                if let sha = entry.image_download_sha256, sha.count == 64 { checksum = .download(sha.lowercased()) }
                else if let sha = entry.extract_sha256, sha.count == 64 { checksum = .extracted(sha.lowercased()) }
                else { continue }   // sans empreinte, rien à vérifier : on ne propose pas
                guard let url = parts.url else { continue }
                systems.append(SystemImage(family: .raspberry, name: entry.name, detail: entry.description ?? "", url: url,
                                           downloadSize: entry.image_download_size, extractedSize: entry.extract_size,
                                           checksum: checksum, icon: entry.icon.flatMap(URL.init(string:))))
            }
        }
        walk(try JSONDecoder().decode(Root.self, from: data).os_list)
        var seen = Set<String>()
        return systems.filter { seen.insert($0.id).inserted }
    }

    // MARK: Outils

    static func fetch(_ address: String) async throws -> Data {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 20)
        request.cachePolicy = .reloadRevalidatingCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BurinError("\(address) ne répond pas.") }
        return data
    }

    /// Lit un fichier d'empreintes au format de `sha256sum`.
    static func sums(_ address: String) async throws -> [(String, String)] {
        String(decoding: try await fetch(address), as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, parts[0].count == 64 else { return nil }
            let name = parts[1].drop { $0 == " " || $0 == "*" }
            return name.contains("/") ? nil : (String(name), String(parts[0]))
        }
    }

    /// Demande aux serveurs la taille des fichiers quand le catalogue ne la donne pas.
    static func withSizes(_ systems: [SystemImage]) async -> [SystemImage] {
        await withTaskGroup(of: (Int, Int64?).self) { group in
            for (index, system) in systems.enumerated() {
                group.addTask {
                    var request = URLRequest(url: system.url, timeoutInterval: 10)
                    request.httpMethod = "HEAD"
                    let response = try? await URLSession.shared.data(for: request).1
                    let size = response?.expectedContentLength ?? -1
                    return (index, (response as? HTTPURLResponse)?.statusCode == 200 && size > 0 ? size : nil)
                }
            }
            var result = systems
            for await (index, size) in group {
                let s = systems[index]
                result[index] = SystemImage(family: s.family, name: s.name, detail: s.detail, url: s.url,
                                            downloadSize: size, extractedSize: nil, checksum: s.checksum)
            }
            return result
        }
    }

    private static func older(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }
}
