import Foundation

// Les sources au-delà des grandes distributions. Toutes cherchent elles-mêmes la dernière version :
// rien à changer dans ForgeDisk quand un projet publie.
extension Catalog {
    // MARK: Catalogue général de distributions, refait chaque jour par le projet Quickemu

    @Sendable static func quickemu() async throws -> [SystemImage] {
        try parseQuickemu(await fetch("https://github.com/quickemu-project/quickget_configs/releases/download/daily/quickget_data.json"))
    }

    static func parseQuickemu(_ data: Data) throws -> [SystemImage] {
        struct Web: Decodable { let url: String; let checksum: String? }
        struct Item: Decodable { let web: Web? }
        struct Release: Decodable { let release: String; let edition, arch: String?; let iso, img: [Item]? }
        struct System: Decodable { let name, pretty_name: String; let description: String?; let releases: [Release] }
        var found: [SystemImage] = []
        let unstable = #/(?i).*(beta|alpha|rc|unstable|nightly).*/#
        for system in try JSONDecoder().decode([System].self, from: data)
            // BlendOS : adresse morte et pas d'empreinte (contrôlé en décembre 2026).
            .filter({ $0.name != "blendos" })
            .sorted(by: { $0.pretty_name.localizedStandardCompare($1.pretty_name) == .orderedAscending }) {
            var kept: [String: Int] = [:]
            for release in system.releases {
                let edition = release.edition ?? ""
                // Une version par édition ; deux pour la famille Ubuntu, dont une longue durée.
                let limit = system.name.contains("ubuntu") ? 2 : 1
                guard release.arch ?? "x86_64" == "x86_64", release.release.wholeMatch(of: unstable) == nil,
                      kept[edition, default: 0] < limit,
                      let web = ((release.iso ?? []) + (release.img ?? [])).compactMap(\.web).first,
                      var parts = URLComponents(string: web.url) else { continue }
                parts.scheme = "https"
                guard let url = parts.url, !url.lastPathComponent.contains("beta") else { continue }
                kept[edition, default: 0] += 1
                let version = release.release == "latest" ? "" : " " + release.release
                let label = editions[edition] ?? edition.replacingOccurrences(of: "_", with: " ")
                let sum = web.checksum?.lowercased() ?? ""
                found.append(SystemImage(
                    family: system.name == "ubuntu-server" ? .network : .pc,
                    name: (system.pretty_name + version + " " + label).trimmingCharacters(in: .whitespaces),
                    detail: descriptions[system.name] ?? system.description ?? "", url: url, downloadSize: nil, extractedSize: nil,
                    checksum: [32, 64, 128].contains(sum.count) ? .download(sum) : .none))
            }
        }
        return found
    }

    /// Le catalogue décrit les systèmes en anglais ; un nouveau venu garde son texte d'origine.
    private static let descriptions: [String: String] = [
        "alma": "Serveur et poste de travail, compatible Red Hat",
        "alpine": "Très léger, orienté sécurité",
        "antix": "Rapide et léger, pour les vieux PC",
        "archcraft": "Arch Linux prêt à l'emploi, minimaliste",
        "artixlinux": "Arch Linux sans systemd",
        "athenaos": "Arch Linux pour la sécurité informatique",
        "batocera": "Console de jeux rétro",
        "biglinux": "Simple, basé sur Manjaro",
        "bodhi": "Léger, bureau Moksha",
        "cachyos": "Arch Linux optimisé pour la vitesse",
        "centos-stream": "Avant-goût de Red Hat Enterprise Linux",
        "chimeralinux": "Linux avec les outils de FreeBSD",
        "crunchbang++": "Debian minimaliste",
        "debian": "Stable et universel",
        "devuan": "Debian sans systemd",
        "dragonflybsd": "Système BSD",
        "easyos": "Expérimental, à base de conteneurs",
        "edubuntu": "Ubuntu pour l'école",
        "endeavouros": "Arch Linux facile à installer",
        "endless": "Simple, utilisable sans Internet",
        "fedora": "Récent et soigné",
        "freebsd": "Système BSD, serveur et bureau",
        "freedos": "Compatible DOS",
        "garuda": "Arch Linux pour le jeu",
        "gentoo": "Compilé sur mesure, pour experts",
        "ghostbsd": "FreeBSD avec un bureau",
        "gnomeos": "Aperçu du prochain GNOME",
        "kubuntu": "Ubuntu avec le bureau KDE",
        "lubuntu": "Ubuntu léger, bureau LXQt",
        "nixos": "Configuration décrite dans un fichier",
        "ubuntu": "Le plus répandu",
        "ubuntu-budgie": "Ubuntu avec le bureau Budgie",
        "ubuntu-cinnamon": "Ubuntu avec le bureau Cinnamon",
        "ubuntu-kylin": "Ubuntu pour la Chine",
        "ubuntu-mate": "Ubuntu avec le bureau MATE",
        "ubuntu-server": "Ubuntu pour serveur, sans bureau",
        "ubuntu-studio": "Ubuntu pour le son, l'image et la vidéo",
        "ubuntu-unity": "Ubuntu avec le bureau Unity",
        "xubuntu": "Ubuntu léger, bureau Xfce",
    ]

    // MARK: Armbian, pour les cartes autres que Raspberry Pi

    @Sendable static func armbian() async throws -> [SystemImage] {
        try parseArmbian(await fetch("https://github.armbian.com/armbian-images.json"))
    }

    static func parseArmbian(_ data: Data) throws -> [SystemImage] {
        struct Asset: Decodable {
            let board_slug, board_name, company_logo, armbian_version, branch, distro, variant: String
            let file_application, file_extension, file_url, file_url_sha, file_size, promoted, download_repository: String
        }
        struct Root: Decodable { let assets: [Asset] }
        let images = try JSONDecoder().decode(Root.self, from: data).assets
            .filter { $0.file_extension == "img.xz" && $0.file_application.isEmpty && !$0.board_slug.hasPrefix("rpi") }
        let names = ["resolute": "Ubuntu 26.04", "noble": "Ubuntu 24.04", "trixie": "Debian 13", "forky": "Debian 14 (essai)",
                     "sid": "Debian sid (instable)"]
        // Versions stables d'abord, puis l'image mise en avant par Armbian, puis le noyau le plus courant.
        func score(_ a: Asset) -> Int {
            (a.download_repository == "archive" ? 100 : 0) + (a.promoted == "true" ? 50 : 0)
                + (["current": 20, "vendor": 15, "edge": 5][a.branch] ?? 0)
                + (["trixie": 4, "resolute": 3, "noble": 2][a.distro] ?? 0)
        }
        var found: [SystemImage] = []
        for (_, assets) in Dictionary(grouping: images, by: \.board_slug)
            .sorted(by: { $0.value[0].board_name.localizedStandardCompare($1.value[0].board_name) == .orderedAscending }) {
            let minimal = assets.filter { $0.variant == "minimal" || $0.variant == "server" }.max { score($0) < score($1) }
            let desktop = assets.filter { $0.variant != "minimal" && $0.variant != "server" }.max { score($0) < score($1) }
            for (asset, note) in [(desktop, "avec bureau"), (minimal, "sans bureau")] {
                guard let asset, let url = URL(string: asset.file_url), url.scheme == "https",
                      let sum = URL(string: asset.file_url_sha) else { continue }
                let trial = asset.download_repository == "archive" ? "" : ", version d'essai"
                found.append(SystemImage(
                    family: .boards, name: asset.board_name.isEmpty ? asset.board_slug : asset.board_name,
                    detail: "Armbian, \(names[asset.distro] ?? asset.distro), \(note)\(trial)", url: url,
                    downloadSize: Int64(asset.file_size), extractedSize: nil, checksum: .published(sum),
                    icon: URL(string: asset.company_logo)))
            }
        }
        // Les cartes suivies par Armbian passent avant celles qui n'ont que des versions d'essai.
        return found.filter { !$0.detail.hasSuffix("d'essai") } + found.filter { $0.detail.hasSuffix("d'essai") }
    }

    // MARK: Pare-feu et routeurs

    @Sendable static func opnsense() async throws -> [SystemImage] {
        let root = "https://pkg.opnsense.org/releases/"
        guard let version = try await versions(in: root).first else { return [] }
        let files = try await sums("\(root)\(version)/OPNsense-\(version)-checksums-amd64.sha256")
        return await withSizes(pick(files, from: "\(root)\(version)/", family: .network, [
            (#"-vga-amd64\.img\.bz2$"#, "OPNsense \(version)", "Pare-feu, installation avec écran et clavier"),
            (#"-serial-amd64\.img\.bz2$"#, "OPNsense \(version) série", "Pare-feu, installation par port série"),
            (#"-nano-amd64\.img\.bz2$"#, "OPNsense \(version) nano", "Pare-feu, fonctionne directement sur la clé ou la carte"),
        ]))
    }

    @Sendable static func openwrt() async throws -> [SystemImage] {
        struct Versions: Decodable { let stable_version: String }
        let version = try JSONDecoder().decode(Versions.self, from: await fetch("https://downloads.openwrt.org/.versions.json")).stable_version
        let folder = "https://downloads.openwrt.org/releases/\(version)/targets/x86/64/"
        return await withSizes(pick(try await sums(folder + "sha256sums"), from: folder, family: .network, [
            (#"-squashfs-combined-efi\.img\.gz$"#, "OpenWrt \(version) x86 UEFI", "Routeur, pour PC récents"),
            (#"-squashfs-combined\.img\.gz$"#, "OpenWrt \(version) x86 BIOS", "Routeur, pour PC anciens"),
        ]))
    }

    @Sendable static func ipfire() async throws -> [SystemImage] {
        let page = String(decoding: try await fetch("https://www.ipfire.org/downloads"), as: UTF8.self)
        guard let match = page.firstMatch(of: #/https:\/\/downloads\.ipfire\.org\/releases\/[^"]*\/ipfire-([0-9.]+)-core(\d+)-/#) else { return [] }
        let base = String(match.0)
        return [try await describe(base + "x86_64.iso", "IPFire \(match.1) (mise à jour \(match.2))", "Pare-feu pour PC", .network)]
    }

    @Sendable static func vyos() async throws -> [SystemImage] {
        try await release("vyos", "vyos-nightly-build", #"-generic-amd64\.iso$"#, .network, "Routeur et pare-feu, version du jour") {
            "VyOS " + ($0.firstMatch(of: #/\d{4}\.\d\d\.\d\d/#).map { String($0.0) } ?? "")
        }
    }

    // MARK: Serveurs

    @Sendable static func proxmox() async throws -> [SystemImage] {
        let root = "https://enterprise.proxmox.com/iso/"
        let files = try await sums(root + "SHA256SUMS")
        let products = [("proxmox-ve", "Proxmox VE", "Serveur de machines virtuelles"),
                        ("proxmox-backup-server", "Proxmox Backup Server", "Serveur de sauvegarde"),
                        ("proxmox-mail-gateway", "Proxmox Mail Gateway", "Filtrage du courrier")]
        return await withSizes(products.compactMap { key, name, note in
            let pattern = "^\(key)_([0-9.]+-[0-9]+)\\.iso$"
            guard let (file, sha) = files.filter({ $0.0.range(of: pattern, options: .regularExpression) != nil })
                .max(by: { older($0.0, $1.0) }) else { return nil }
            let version = file.dropFirst(key.count + 1).dropLast(4)
            return pc("\(name) \(version)", note, root + file, nil, sha, .network)
        })
    }

    @Sendable static func xcpng() async throws -> [SystemImage] {
        let root = "https://updates.xcp-ng.org/isos/"
        for version in try await versions(in: root).prefix(3) {
            guard let files = try? await sums("\(root)\(version)/SHA256SUMS"),
                  let (file, sha) = files.filter({ $0.0.wholeMatch(of: #/xcp-ng-[0-9.]+-\d+(\.\d+)?\.iso/#) != nil })
                    .max(by: { older($0.0, $1.0) }) else { continue }
            return await withSizes([pc("XCP-ng \(version)", "Serveur de machines virtuelles", "\(root)\(version)/\(file)", nil, sha, .network)])
        }
        return []
    }

    @Sendable static func truenas() async throws -> [SystemImage] {
        let page = String(decoding: try await fetch("https://www.truenas.com/download-truenas-community-edition/"), as: UTF8.self)
        let links = Set(page.matches(of: #/https:\/\/[a-z.]+\.truenas\.net\/[^"]*\/TrueNAS-(?:SCALE-)?([0-9.]+)\.iso/#).map { String($0.0) })
        func version(_ link: String) -> String { link.firstMatch(of: #/([0-9.]+)\.iso$/#).map { String($0.1) } ?? "" }
        guard let latest = links.max(by: { older(version($0), version($1)) }) else { return [] }
        return [try await describe(latest, "TrueNAS \(version(latest))", "Serveur de stockage (NAS)", .network)]
    }

    @Sendable static func openmediavault() async throws -> [SystemImage] {
        struct Best: Decodable {
            struct Release: Decodable { let filename, md5sum: String; let bytes: Int64 }
            let release: Release
        }
        let best = try JSONDecoder().decode(Best.self, from:
            await fetch("https://sourceforge.net/projects/openmediavault/best_release.json")).release
        guard best.filename.hasSuffix("-amd64.iso") else { return [] }
        let version = best.filename.firstMatch(of: #/_([0-9.]+)-/#).map { String($0.1) } ?? ""
        return [pc("OpenMediaVault \(version)", "Serveur de stockage (NAS), basé sur Debian",
                   "https://downloads.sourceforge.net/project/openmediavault" + best.filename, best.bytes, best.md5sum, .network)]
    }

    @Sendable static func homeAssistant() async throws -> [SystemImage] {
        try await release("home-assistant", "operating-system", #"^haos_generic-x86-64-.*\.img\.xz$"#, .network, "Domotique, pour PC") {
            "Home Assistant OS " + ($0.firstMatch(of: #/-([0-9.]+)\.img/#).map { String($0.1) } ?? "")
        }
    }

    // MARK: Outils de dépannage et de sécurité

    @Sendable static func tails() async throws -> [SystemImage] {
        struct Root: Decodable {
            struct Installation: Decodable {
                struct Path: Decodable {
                    struct File: Decodable { let sha256: String; let size: Int64; let url: String }
                    let files: [File]; let type: String
                    enum CodingKeys: String, CodingKey { case files = "target-files", type }
                }
                let paths: [Path]; let version: String
                enum CodingKeys: String, CodingKey { case paths = "installation-paths", version }
            }
            let installations: [Installation]
        }
        let root = try JSONDecoder().decode(Root.self, from: await fetch("https://tails.net/install/v2/Tails/amd64/stable/latest.json"))
        return root.installations.prefix(1).flatMap { installation in
            installation.paths.filter { $0.type == "img" }.flatMap(\.files).map {
                pc("Tails \(installation.version)", "Système anonyme qui ne laisse pas de trace", $0.url, $0.size, $0.sha256, .tools)
            }
        }
    }

    @Sendable static func kali() async throws -> [SystemImage] {
        let root = "https://cdimage.kali.org/current/"
        let files = try await sums(root + "SHA256SUMS")
        let version = files.first?.0.firstMatch(of: #/-(\d{4}\.\d)/#).map { String($0.1) } ?? ""
        return await withSizes(pick(files, from: root, family: .tools, [
            (#"-installer-amd64\.iso$"#, "Kali Linux \(version)", "Tests de sécurité, installateur complet"),
            (#"-installer-netinst-amd64\.iso$"#, "Kali Linux \(version) installation réseau", "Tests de sécurité, télécharge le reste"),
        ]))
    }

    @Sendable static func systemRescue() async throws -> [SystemImage] {
        let page = String(decoding: try await fetch("https://www.system-rescue.org/Download/"), as: UTF8.self)
        guard let match = page.firstMatch(of: #/https:\/\/[^"]*\/systemrescue-([0-9.]+)-amd64\.iso/#) else { return [] }
        return [try await describe(String(match.0), "SystemRescue \(match.1)", "Dépannage de PC et récupération de fichiers", .tools)]
    }

    @Sendable static func gparted() async throws -> [SystemImage] {
        try await live("https://gparted.org/gparted-live/stable/CHECKSUMS.TXT", "gparted", "GParted Live", "Partitionnement de disques")
    }

    @Sendable static func clonezilla() async throws -> [SystemImage] {
        try await live("https://clonezilla.org/downloads/stable/checksums-contents.php", "clonezilla", "Clonezilla Live", "Copie et sauvegarde de disques")
    }

    private static func live(_ sumsURL: String, _ project: String, _ name: String, _ note: String) async throws -> [SystemImage] {
        let files = try await sums(sumsURL)
        guard let (file, sha) = files.first(where: { $0.0.hasPrefix(project + "-live-") && $0.0.hasSuffix("-amd64.iso") }) else { return [] }
        let version = file.dropFirst(project.count + 6).dropLast("-amd64.iso".count)
        return await withSizes([pc("\(name) \(version)", note, "https://downloads.sourceforge.net/\(project)/\(file)", nil, sha, .tools)])
    }

    @Sendable static func rescuezilla() async throws -> [SystemImage] {
        try await release("rescuezilla", "rescuezilla", #"-64bit\..*\.iso$"#, .tools, "Copie et restauration de disques, avec interface graphique") {
            "Rescuezilla " + ($0.firstMatch(of: #/-([0-9.]+)-/#).map { String($0.1) } ?? "")
        }
    }

    // MARK: Aides

    /// Dossiers numérotés d'une page d'index, du plus récent au plus ancien.
    private static func versions(in address: String) async throws -> [String] {
        let page = String(decoding: try await fetch(address), as: UTF8.self)
        return Set(page.matches(of: #/href="([0-9]+\.[0-9.]*[0-9])\/"/#).map { String($0.1) }).sorted { older($1, $0) }
    }

    private static func pick(_ files: [(String, String)], from folder: String, family: SystemImage.Family,
                             _ wanted: [(pattern: String, name: String, note: String)]) -> [SystemImage] {
        wanted.compactMap { item in
            files.first { $0.0.range(of: item.pattern, options: .regularExpression) != nil }
                .map { pc(item.name, item.note, folder + $0.0, nil, $0.1, family) }
        }
    }

    /// Dernière version stable d'un projet GitHub qui contient le fichier voulu.
    private static func release(_ owner: String, _ project: String, _ pattern: String, _ family: SystemImage.Family,
                                _ note: String, name: (String) -> String) async throws -> [SystemImage] {
        let images = try await LinkResolver.github(owner, project)
            .filter { !$0.detail.hasSuffix("version d'essai") && $0.name.range(of: pattern, options: .regularExpression) != nil }
        guard let first = images.first else { return [] }
        // Plusieurs variantes dans la même version : la dernière par ordre alphabétique est la plus récente.
        let image = images.filter { $0.detail == first.detail }.max { older($0.name, $1.name) } ?? first
        return [SystemImage(family: family, name: name(image.name), detail: note, url: image.url,
                            downloadSize: image.downloadSize, extractedSize: nil, checksum: image.checksum)]
    }

    /// Image connue seulement par son adresse : taille et empreinte sont cherchées à côté du fichier.
    private static func describe(_ address: String, _ name: String, _ note: String, _ family: SystemImage.Family) async throws -> SystemImage {
        let found = try await LinkResolver.direct(URL(string: address)!)
        return SystemImage(family: family, name: name, detail: note, url: found.url, downloadSize: found.downloadSize,
                           extractedSize: nil, checksum: found.checksum)
    }
}
