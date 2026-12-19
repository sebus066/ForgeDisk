import ForgeDiskCore
import Foundation

// Outil en ligne de commande, surtout utile pour tester le moteur sur des disques virtuels.
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

final class Box: @unchecked Sendable { var value: Downloader? }

var arguments = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}
let allowVirtual = flag("--virtuel"), confirmed = flag("--oui")
let corrupt = flag("--simuler-corruption"), cancelEarly = flag("--simuler-annulation")

do {
    switch arguments.first {
    case "disques":
        for d in try Drives.list(allowVirtual: allowVirtual) {
            print("\(d.id)\t\(formatBytes(d.size))\t\(d.bus)\t\(d.name)\t\(d.volumes.joined(separator: ", "))")
        }
    case "info" where arguments.count == 2:
        let i = try ImageSource.inspect(URL(fileURLWithPath: arguments[1]))
        print("\(i.kind.rawValue) taille=\(i.exactSize.map(String.init) ?? "inconnue") partitions=\(i.hasPartitionTable)")
    case "flasher" where arguments.count == 3:
        let image = try ImageSource.inspect(URL(fileURLWithPath: arguments[1]))
        guard let drive = try Drives.list(allowVirtual: allowVirtual).first(where: { $0.id == arguments[2] }) else {
            fail("\(arguments[2]) n'est pas un disque amovible utilisable.")
        }
        guard confirmed else { fail("Tout le contenu de \(drive.id) (\(drive.name)) sera effacé. Ajoute --oui pour confirmer.") }
        let flasher = Flasher()
        if corrupt {
            flasher.beforeVerify = { fd in
                let junk = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16384)
                memset(junk, 0x5a, 4096)
                _ = pwrite(fd, junk, 4096, 1 << 20)
            }
        }
        let result = try flasher.run(image: image, drive: drive, allowVirtual: allowVirtual) { p in
            if cancelEarly, p.phase == .writing, p.bytes > 0 { flasher.cancel() }
        }
        print("ok octets=\(result.bytes) sha256=\(result.sha256) ejecte=\(result.ejected)")
    case "catalogue":
        let file = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : NSTemporaryDirectory() + "forgedisk-catalogue.json")
        let listing = await Catalog.refresh(Catalog.stored(at: file), file: file)
        for s in listing.systems {
            print([s.family.rawValue, s.name, s.downloadSize.map(formatBytes) ?? "?", s.checksum == .none ? "SANS" : "\(s.checksum.value.count)", s.url.absoluteString].joined(separator: "\t"))
        }
        if !listing.unavailable.isEmpty { fail("Sans réponse : " + listing.unavailable.joined(separator: ", ")) }
    case "fiches" where arguments.count == 2:
        for s in Catalog.stored(at: URL(fileURLWithPath: arguments[1])).systems {
            let f = Fiches.fiche(s)
            print([s.name, f.text, f.details.joined(separator: " "), f.site?.absoluteString ?? "", f.siteLabel,
                   (Fiches.shared?.modeles ?? []).map(\.nom).filter { Fiches.fits(s, model: $0) }.joined(separator: ",")].joined(separator: "\t"))
        }
    case "test-windows" where arguments.count >= 3:   // ISO, dossier, [limite, outil de découpe]
        let iso = URL(fileURLWithPath: arguments[1])
        print("windows=\(try ImageSource.inspect(iso).isWindows)")
        try WindowsMedia(limit: arguments.count > 3 ? Int64(arguments[3]) : nil, tool: arguments.count > 4 ? arguments[4] : nil)
            .prepareFolder(iso: iso, folder: URL(fileURLWithPath: arguments[2]))
        print("ok")
    case "lien" where arguments.count == 2:
        for s in try await LinkResolver.resolve(arguments[1]) {
            let check = switch s.checksum { case .none: "sans empreinte"; default: "empreinte \(s.checksum.value.prefix(8))" }
            print([s.name, s.detail, s.downloadSize.map(formatBytes) ?? "?", check].joined(separator: "\t"))
        }
    case "test-telechargement" where arguments.count == 5:   // URL, dl|ex|pub, empreinte ou son adresse, dossier
        let system = SystemImage(family: .pc, name: "essai", detail: "", url: URL(string: arguments[1])!, downloadSize: nil,
                                 extractedSize: nil, checksum: ["dl": .download(arguments[3]), "ex": .extracted(arguments[3]),
                                                                   "pub": URL(string: arguments[3]).map { .published($0) } ?? .none][arguments[2]] ?? .none)
        let box = Box()
        let downloader = Downloader(system, folder: URL(fileURLWithPath: arguments[4])) { p in
            if cancelEarly, p.phase == .downloading, p.bytes > 0 { box.value?.cancel() }
        }
        box.value = downloader
        print(try downloader.run().path)
    case "test-descripteur" where arguments.count >= 2:
        let fd = try DeviceOpener.receive(from: arguments[1], Array(arguments.dropFirst(2)), input: Data(count: 32))
        print(String(decoding: FileHandle(fileDescriptor: fd).readDataToEndOfFile(), as: UTF8.self))
    default:
        fail("Usage : forgedisk-cli disques | info IMAGE | flasher IMAGE diskN --oui   [--virtuel]")
    }
} catch { fail("Erreur : \(error.localizedDescription)") }
