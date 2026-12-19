import Foundation

public struct Drive: Identifiable, Hashable, Sendable {
    public let id: String            // « disk4 »
    public let name: String
    public let size: Int64
    public let bus: String
    public let volumes: [String]
    public let isWritable: Bool
    public let isVirtual: Bool

    public var rawPath: String { "/dev/r\(id)" }
    /// Au-delà de 128 Go, c'est plus souvent un disque de sauvegarde qu'une carte SD.
    public var isLarge: Bool { size > 128_000_000_000 }
}

public enum Drives {
    /// Disques qu'on peut flasher. Le disque de démarrage et les disques internes
    /// fixes n'apparaissent jamais ici : c'est la première protection.
    public static func list(allowVirtual: Bool = false) throws -> [Drive] {
        let system = try physicalDisks(containing: "/")
        // Sans disque système identifié, on ne peut rien garantir : on refuse.
        guard !system.isEmpty else { throw ForgeDiskError("Disque système introuvable.") }
        let table = try plist(["list", "-plist"])
        let entries = table["AllDisksAndPartitions"] as? [[String: Any]] ?? []

        // Noms des volumes APFS, rattachés au disque physique qui les porte.
        var apfsVolumes: [String: [String]] = [:]
        for entry in entries {
            for store in stores(entry) {
                apfsVolumes[wholeDisk(store), default: []] += volumeNames(entry["APFSVolumes"])
            }
        }

        var drives: [Drive] = []
        for entry in entries where stores(entry).isEmpty {
            guard let id = entry["DeviceIdentifier"] as? String, !system.contains(id),
                  let info = try? plist(["info", "-plist", id]) else { continue }
            let bus = info["BusProtocol"] as? String ?? "?"
            let isVirtual = bus == "Disk Image" || info["VirtualOrPhysical"] as? String == "Virtual"
            let isInternal = info["Internal"] as? Bool ?? true
            let isRemovable = info["RemovableMedia"] as? Bool ?? false
            let size = (info["Size"] as? NSNumber)?.int64Value ?? 0
            guard size > 0, !isVirtual || allowVirtual, !isInternal || isRemovable else { continue }

            var volumes = volumeNames(entry["Partitions"]) + (apfsVolumes[id] ?? [])
            if let name = entry["VolumeName"] as? String, !name.isEmpty { volumes.append(name) }
            let name = (info["MediaName"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            drives.append(Drive(
                id: id, name: name.isEmpty ? "Disque \(bus)" : name, size: size, bus: bus,
                volumes: volumes.filter { $0 != "EFI" },
                isWritable: info["WritableMedia"] as? Bool ?? false, isVirtual: isVirtual))
        }
        return drives.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Disques physiques sur lesquels se trouve un fichier (traverse les conteneurs APFS).
    public static func physicalDisks(containing path: String) throws -> Set<String> {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { throw ForgeDiskError("\(path) : \(errnoText())") }
        let device = withUnsafeBytes(of: &fs.f_mntfromname) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard device.hasPrefix("/dev/disk") else { return [] }   // partage réseau, etc.
        let info = try plist(["info", "-plist", device])
        let physical = (info["APFSPhysicalStores"] as? [[String: Any]] ?? [])
            .compactMap { $0["APFSPhysicalStore"] as? String }
        if !physical.isEmpty { return Set(physical.map(wholeDisk)) }
        return [wholeDisk(String(device.dropFirst(5)))]
    }

    static func unmount(_ drive: Drive) throws {
        try runTool("/usr/sbin/diskutil", ["unmountDisk", "force", drive.id])
    }

    static func mountPoint(of volume: String) throws -> URL {
        // Le montage suit l'effacement de peu : on lui laisse quelques secondes.
        for _ in 0..<20 {
            if let path = try plist(["info", "-plist", volume])["MountPoint"] as? String, !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw ForgeDiskError("La clé a été effacée mais macOS ne l'a pas montée. Débranche-la, rebranche-la et réessaie.")
    }

    static func eject(_ drive: Drive) throws {
        try runTool("/usr/sbin/diskutil", ["eject", drive.id])
    }

    /// « disk4s2s1 » → « disk4 »
    static func wholeDisk(_ id: String) -> String {
        guard let range = id.range(of: #"^disk\d+"#, options: .regularExpression) else { return id }
        return String(id[range])
    }

    private static func stores(_ entry: [String: Any]) -> [String] {
        (entry["APFSPhysicalStores"] as? [[String: Any]] ?? []).compactMap { $0["DeviceIdentifier"] as? String }
    }

    private static func volumeNames(_ value: Any?) -> [String] {
        (value as? [[String: Any]] ?? []).compactMap { $0["VolumeName"] as? String }.filter { !$0.isEmpty }
    }

    private static func plist(_ arguments: [String]) throws -> [String: Any] {
        let data = try runTool("/usr/sbin/diskutil", arguments)
        guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ForgeDiskError("Réponse de diskutil illisible.")
        }
        return result
    }
}
