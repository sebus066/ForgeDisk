import BurinCore
import Foundation

// Outil en ligne de commande, surtout utile pour tester le moteur sur des disques virtuels.
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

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
    case "graver" where arguments.count == 3:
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
    case "test-descripteur" where arguments.count >= 2:
        let fd = try DeviceOpener.receive(from: arguments[1], Array(arguments.dropFirst(2)), input: Data(count: 32))
        print(String(decoding: FileHandle(fileDescriptor: fd).readDataToEndOfFile(), as: UTF8.self))
    default:
        fail("Usage : burin-cli disques | info IMAGE | graver IMAGE diskN --oui   [--virtuel]")
    }
} catch { fail("Erreur : \(error.localizedDescription)") }
