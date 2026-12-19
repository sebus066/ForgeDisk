import CryptoKit
import Foundation

/// Un système proposé au téléchargement. Son empreinte vient toujours d'une source HTTPS officielle.
public struct SystemImage: Identifiable, Hashable, Codable, Sendable {
    public enum Family: String, Codable, Sendable {
        case pc = "PC", raspberry = "Raspberry Pi", boards = "Autres cartes"
        case network = "Pare-feu et serveurs", tools = "Outils", link = "Lien"
    }
    /// L'algorithme (MD5, SHA-256 ou SHA-512) se déduit de la longueur.
    public enum Checksum: Hashable, Codable, Sendable {
        case download(String)    // empreinte du fichier téléchargé
        case extracted(String)   // empreinte de l'image une fois décompressée
        case published(URL)      // empreinte à lire à cette adresse au moment du téléchargement
        case none                // l'auteur ne publie pas d'empreinte
        public var value: String {
            switch self { case .download(let v), .extracted(let v): v; case .published(let u): u.absoluteString; case .none: "" }
        }
    }

    public let family: Family
    public let name: String
    public let detail: String
    public let url: URL
    public let downloadSize: Int64?
    public let extractedSize: Int64?
    public let checksum: Checksum
    public let icon: URL?
    /// Modèles de Raspberry Pi acceptés, dans les mots de la liste officielle (« pi5-64bit »). Absent : pas encore relevés.
    public var devices: [String]?

    public var id: String { family.rawValue + name + url.absoluteString }
    /// Place nécessaire sur le disque à flasher, si on la connaît.
    public var minimumDriveSize: Int64 { extractedSize ?? downloadSize ?? 0 }

    public init(family: Family, name: String, detail: String, url: URL, downloadSize: Int64?,
                extractedSize: Int64?, checksum: Checksum, icon: URL? = nil, devices: [String]? = nil) {
        self.family = family; self.name = name; self.detail = detail; self.url = url
        self.downloadSize = downloadSize; self.extractedSize = extractedSize; self.checksum = checksum
        self.icon = icon; self.devices = devices
    }

    /// Distingue les versions d'un même nom de fichier dans le dossier de téléchargement.
    var cacheKey: String {
        switch checksum {
        case .download(let sha), .extracted(let sha): String(sha.prefix(12))
        case .published, .none:
            String(SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12))
        }
    }
}

public enum Catalog {
    /// Ce qu'une source a donné la dernière fois qu'elle a répondu.
    struct Snapshot: Codable, Sendable { var date: Date; var systems: [SystemImage] }

    public struct Listing: Sendable {
        var snapshots: [String: Snapshot] = [:]
        /// Sources muettes dont on n'a aucune version gardée.
        public internal(set) var unavailable: [String] = []
        /// Dernière recherche terminée, même si certaines sources n'ont pas répondu.
        public internal(set) var checked: Date?
        public internal(set) var systems: [SystemImage] = []

        public init() {}

        mutating func rebuild() {
            let own = Set(snapshots.keys)
            var seen = Set<String>()
            systems = Catalog.sources.flatMap { source in
                (snapshots[source.name]?.systems ?? []).filter { system in
                    // Le catalogue général recoupe nos sources officielles : elles passent devant.
                    source.name != "Quickemu" || !Catalog.isCovered(system, by: own)
                }
            }.filter { seen.insert($0.id).inserted }
        }
    }

    struct Source: Sendable {
        let name: String
        let load: @Sendable () async throws -> [SystemImage]
    }

    /// L'ordre est celui de l'affichage.
    static let sources: [Source] = [
        Source(name: "Ubuntu", load: ubuntu), Source(name: "Linux Mint", load: mint), Source(name: "Debian", load: debian),
        Source(name: "Fedora", load: fedora), Source(name: "Arch Linux", load: arch), Source(name: "Quickemu", load: quickemu),
        Source(name: "Raspberry Pi", load: raspberry), Source(name: "Armbian", load: armbian),
        Source(name: "OPNsense", load: opnsense), Source(name: "OpenWrt", load: openwrt), Source(name: "IPFire", load: ipfire),
        Source(name: "VyOS", load: vyos), Source(name: "Proxmox", load: proxmox), Source(name: "XCP-ng", load: xcpng),
        Source(name: "TrueNAS", load: truenas), Source(name: "OpenMediaVault", load: openmediavault),
        Source(name: "Home Assistant", load: homeAssistant),
        Source(name: "Tails", load: tails), Source(name: "Kali", load: kali), Source(name: "SystemRescue", load: systemRescue),
        Source(name: "GParted", load: gparted), Source(name: "Clonezilla", load: clonezilla),
        Source(name: "Rescuezilla", load: rescuezilla),
    ]

    static func isCovered(_ system: SystemImage, by own: Set<String>) -> Bool {
        let n = system.name
        if own.contains("Ubuntu"), n.hasPrefix("Ubuntu "), n.dropFirst(7).first?.isNumber == true { return true }
        if own.contains("Arch Linux"), n.hasPrefix("Arch Linux") { return true }
        if own.contains("Debian"), n.hasPrefix("Debian"), ["GNOME", "KDE", "Xfce", "installation réseau"].contains(where: n.hasSuffix) { return true }
        if own.contains("Fedora"), n.hasPrefix("Fedora"), ["Workstation", "KDE"].contains(where: n.hasSuffix) { return true }
        return false
    }

    // MARK: Mise à jour

    private struct Stored: Codable { var checked: Date?; var snapshots: [String: Snapshot] }
    static let storage = URL.applicationSupportDirectory.appending(path: "local.forgedisk/catalogue.json")

    /// Dernière liste connue, affichée tout de suite et sans réseau.
    public static func stored(at file: URL? = nil) -> Listing {
        guard let data = try? Data(contentsOf: file ?? storage),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return Listing() }
        var listing = Listing()
        listing.snapshots = stored.snapshots
        listing.checked = stored.checked
        listing.rebuild()
        return listing
    }

    /// Interroge toutes les sources. Celle qui ne répond pas garde sa dernière version connue.
    public static func refresh(_ previous: Listing, file: URL? = nil,
                               onUpdate: @escaping @Sendable (Listing) async -> Void = { _ in }) async -> Listing {
        await refresh(previous, sources: sources, file: file ?? storage, onUpdate: onUpdate)
    }

    static func refresh(_ previous: Listing, sources: [Source], file: URL,
                        onUpdate: @escaping @Sendable (Listing) async -> Void) async -> Listing {
        var listing = previous, hasAnswer = false
        listing.unavailable = []
        await withTaskGroup(of: (String, [SystemImage]?).self) { group in
            for source in sources { group.addTask { (source.name, try? await source.load()) } }
            for await (name, systems) in group {
                if let systems, !systems.isEmpty { listing.snapshots[name] = Snapshot(date: Date(), systems: systems); hasAnswer = true }
                else if listing.snapshots[name] == nil { listing.unavailable.append(name) }
                listing.rebuild()
                await onUpdate(listing)
            }
        }
        // Tout a échoué : sans doute pas de réseau. On ne prétend pas avoir vérifié.
        if hasAnswer { listing.checked = Date() }
        if let data = try? JSONEncoder().encode(Stored(checked: listing.checked, snapshots: listing.snapshots)) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return listing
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

    static let editions = ["gnome": "GNOME", "kde": "KDE", "xfce": "Xfce", "cinnamon": "Cinnamon",
                                   "netinst": "installation réseau"]

    static func pc(_ name: String, _ detail: String, _ url: String, _ size: Int64?, _ sha: String,
                   _ family: SystemImage.Family = .pc) -> SystemImage {
        SystemImage(family: family, name: name, detail: detail, url: URL(string: url)!, downloadSize: size,
                    extractedSize: nil, checksum: .download(sha.lowercased()))
    }

    // MARK: Raspberry Pi

    @Sendable private static func raspberry() async throws -> [SystemImage] {
        // Le catalogue public de l'outil officiel Raspberry Pi Imager.
        let found = try parseRaspberry(await fetch("https://downloads.raspberrypi.com/os_list_imagingutility_v4.json"))
        // Cette liste garde des images dont le fichier a disparu : on les écarte. 24 recherches à la fois.
        return await withTaskGroup(of: (Int, Bool).self) { group in
            var dead = Set<Int>(), next = 0
            func add() { if next < found.count { let i = next; next += 1; group.addTask { (i, await isDead(found[i].url)) } } }
            for _ in 0..<24 { add() }
            for await (i, isDead) in group { if isDead { dead.insert(i) }; add() }
            return found.indices.filter { !dead.contains($0) }.map { found[$0] }
        }
    }

    /// Vrai si le lien est mort à coup sûr : fichier supprimé, page web à la place, certificat refusé. Une simple panne ne compte pas.
    static func isDead(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        do {
            let response = try await URLSession.shared.data(for: request).1 as? HTTPURLResponse
            return [404, 410].contains(response?.statusCode) || response?.statusCode == 200 && response?.mimeType == "text/html"
        } catch let error as URLError {
            return [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid].contains(error.code)
        } catch { return false }
    }

    static func parseRaspberry(_ data: Data) throws -> [SystemImage] {
        struct Entry: Decodable {
            let name: String
            let description, icon, url, extract_sha256, image_download_sha256: String?
            let extract_size, image_download_size: Int64?
            let subitems: [Entry]?
            let devices: [String]?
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
                                           checksum: checksum, icon: entry.icon.flatMap(URL.init(string:)), devices: entry.devices ?? []))
            }
        }
        walk(try JSONDecoder().decode(Root.self, from: data).os_list)
        var seen = Set<String>()
        return systems.filter { seen.insert($0.id).inserted }
    }

    /// Complète la taille d'un système que son catalogue n'indique pas.
    public static func measured(_ system: SystemImage) async -> SystemImage {
        system.downloadSize == nil ? await withSizes([system])[0] : system
    }

    // MARK: Outils

    static func fetch(_ address: String) async throws -> Data {
        var request = URLRequest(url: URL(string: address)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.cachePolicy = .reloadRevalidatingCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ForgeDiskError("\(address) ne répond pas.") }
        return data
    }

    /// Lit les SHA-256 d'un fichier d'empreintes, au format GNU (« sha  nom ») ou BSD (« SHA256 (nom) = sha »).
    static func sums(_ address: String) async throws -> [(String, String)] {
        String(decoding: try await fetch(address), as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: { " \t*()=".contains($0) }).map(String.init).filter { $0 != "SHA256" }
            guard words.count == 2, let sha = words.first(where: { $0.wholeMatch(of: #/[0-9a-fA-F]{64}/#) != nil }),
                  let name = words.first(where: { $0 != sha }), !name.contains("/") else { return nil }
            return (name, sha)
        }
    }

    /// Demande aux serveurs la taille des fichiers quand le catalogue ne la donne pas.
    static func withSizes(_ systems: [SystemImage]) async -> [SystemImage] {
        await withTaskGroup(of: (Int, Int64?).self) { group in
            for (index, system) in systems.enumerated() {
                group.addTask {
                    var request = URLRequest(url: system.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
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
                                            downloadSize: size, extractedSize: s.extractedSize, checksum: s.checksum, icon: s.icon, devices: s.devices)
            }
            return result
        }
    }

    static func older(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }
}
