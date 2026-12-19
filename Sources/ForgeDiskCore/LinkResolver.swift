import Foundation

/// Transforme une adresse collée par l'utilisateur en images à flasher :
/// lien direct, dépôt GitHub (ses « releases »), ou forme courte « auteur/projet ».
public enum LinkResolver {
    public static func resolve(_ text: String) async throws -> [SystemImage] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.wholeMatch(of: #/[\w.-]+/[\w.-]+/#) != nil, !text.split(separator: "/")[0].contains(".") {
            let parts = text.split(separator: "/").map(String.init)
            return try await github(parts[0], parts[1])
        }
        let address = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: address), let host = url.host(), host.contains(".") else {
            throw ForgeDiskError("Cette adresse n'est pas valide.")
        }
        guard url.scheme == "https" else { throw ForgeDiskError("L'adresse doit commencer par https://") }

        let path = url.pathComponents.filter { $0 != "/" }
        if host == "github.com" || host == "www.github.com", path.count >= 2 {
            let project = path[1].hasSuffix(".git") ? String(path[1].dropLast(4)) : path[1]
            if path.count >= 6, path[2] == "releases", path[3] == "download" {
                // Lien direct vers un fichier publié : l'API en donne l'empreinte.
                let found = try? await github(path[0], project, tag: path[4])
                if let match = found?.first(where: { $0.name == path[5] }) { return [match] }
                return [try await direct(url)]
            }
            if path.count >= 5, path[2] == "releases", path[3] == "tag" {
                return try await github(path[0], project, tag: path[4])
            }
            // /raw/ et /blob/ désignent un fichier, le reste désigne le dépôt.
            if path.count < 5 || !["raw", "blob"].contains(path[2]) { return try await github(path[0], project) }
            if path[2] == "blob", let raw = URL(string: address.replacingOccurrences(of: "/blob/", with: "/raw/")) {
                return [try await direct(raw)]
            }
        }
        return [try await direct(url)]
    }

    // MARK: GitHub

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: URL
            let digest: String?
        }
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]
    }

    static func github(_ owner: String, _ project: String, tag: String? = nil) async throws -> [SystemImage] {
        let base = "https://api.github.com/repos/\(owner)/\(project)/releases"
        var request = URLRequest(url: URL(string: base)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let tag { request.url = URL(string: base + "/tags/")!.appending(path: tag) }
        else { request.url?.append(queryItems: [URLQueryItem(name: "per_page", value: "10")]) }
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await load(request)
        switch response.statusCode {
        case 200: break
        case 404: throw ForgeDiskError("Dépôt introuvable. Les dépôts privés ne sont pas pris en charge.")
        case 403, 429: throw ForgeDiskError("GitHub limite les demandes pour le moment. Réessaie dans une heure.")
        default: throw ForgeDiskError("GitHub a répondu par une erreur (\(response.statusCode)).")
        }
        return try images(in: data, isSingle: tag != nil, project: project)
    }

    static func images(in data: Data, isSingle: Bool, project: String) throws -> [SystemImage] {
        let decoder = JSONDecoder()
        let releases = isSingle ? [try decoder.decode(Release.self, from: data)] : try decoder.decode([Release].self, from: data)
        let found = releases.filter { !$0.draft }.flatMap { release in
            release.assets.filter { isImage($0.name) }.map { asset in
                let digest = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
                return SystemImage(family: .link, name: asset.name,
                                   detail: "\(project) \(release.tag_name)" + (release.prerelease ? ", version d'essai" : ""),
                                   url: asset.browser_download_url, downloadSize: asset.size, extractedSize: nil,
                                   checksum: digest.map { .download($0) } ?? .none)
            }
        }
        guard !found.isEmpty else { throw ForgeDiskError("Ce dépôt ne publie pas d'image disque dans ses « releases ».") }
        return found
    }

    /// « haos_rpi5-64-18.5.img.xz » oui ; « source.zip », « disque.vmdk.zip » ou « firmware.bin » non.
    static func isImage(_ name: String) -> Bool {
        var parts = name.lowercased().split(separator: ".").map(String.init)
        guard let last = parts.last else { return false }
        let images: Set<String> = ["img", "iso", "raw", "wic", "sdcard", "hddimg"]
        if images.contains(last) { return true }
        guard ["gz", "xz", "bz2", "zst", "zip"].contains(last) else { return false }
        parts.removeLast()
        if let inner = parts.last, images.contains(inner) { return true }
        if let inner = parts.last, ["tar", "vmdk", "vdi", "vhdx", "qcow2", "ova"].contains(inner) { return false }
        return ["image", "sdcard", "raspi", "raspberry", "rpi"].contains { name.lowercased().contains($0) }
    }

    // MARK: Lien direct

    static func direct(_ url: URL) async throws -> SystemImage {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "HEAD"
        let (_, response) = try await load(request)
        let accepted = (200..<300).contains(response.statusCode)
        // Certains serveurs refusent HEAD : on laissera le téléchargement trancher.
        guard accepted || [403, 405, 501].contains(response.statusCode) else {
            throw ForgeDiskError(response.statusCode == 404 ? "Aucun fichier à cette adresse."
                             : "Le serveur a répondu par une erreur (\(response.statusCode)).")
        }
        if accepted, response.mimeType == "text/html" {
            throw ForgeDiskError("Cette adresse mène à une page web, pas à une image. Copie le lien du fichier lui-même.")
        }
        let size = accepted && response.expectedContentLength > 0 ? response.expectedContentLength : nil
        let name = url.lastPathComponent
        let sha = await publishedChecksum(for: url, name: name)
        return SystemImage(family: .link, name: name, detail: url.host() ?? "", url: url, downloadSize: size,
                           extractedSize: nil, checksum: sha.map { .download($0) } ?? .none)
    }

    /// Cherche l'empreinte là où les projets la publient d'habitude, à côté du fichier.
    private static func publishedChecksum(for url: URL, name: String) async -> String? {
        var sibling = URLComponents(url: url, resolvingAgainstBaseURL: false)
        sibling?.query = nil
        guard let clean = sibling?.url else { return nil }
        let folder = clean.deletingLastPathComponent()
        let candidates = [clean.appendingPathExtension("sha256"), clean.appendingPathExtension("sha256sum")]
            + ["SHA256SUMS", "sha256sums.txt", "sha256sum.txt", "SHA256SUMS.txt"].map { folder.appending(path: $0) }
        return await withTaskGroup(of: String?.self) { group in
            for candidate in candidates {
                group.addTask {
                    let request = URLRequest(url: candidate, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
                    guard let (data, response) = try? await load(request), response.statusCode == 200,
                          data.count < 1 << 20 else { return nil }
                    return checksum(in: String(decoding: data, as: UTF8.self), for: name)
                }
            }
            for await sha in group { if let sha { group.cancelAll(); return sha } }
            return nil
        }
    }

    static func checksum(in text: String, for name: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline)
        for line in lines {
            let words = line.split(whereSeparator: { " \t*()=".contains($0) }).map(String.init)
            guard let sha = words.first(where: { $0.wholeMatch(of: #/[0-9a-fA-F]{64}/#) != nil }) else { continue }
            // Un fichier .sha256 peut ne contenir que l'empreinte, sans nom.
            let names = words.filter { $0 != sha && $0 != "SHA256" }.map { ($0 as NSString).lastPathComponent }
            if names.contains(name) || (names.isEmpty && lines.count == 1) { return sha.lowercased() }
        }
        return nil
    }

    private static func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw ForgeDiskError("Réponse illisible.") }
            return (data, response)
        } catch let error as URLError {
            throw ForgeDiskError(error.code == .notConnectedToInternet ? "Pas de connexion à Internet."
                             : "Ce serveur ne répond pas : \(error.localizedDescription)")
        }
    }
}
