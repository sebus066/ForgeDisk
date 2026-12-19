import Foundation

public struct ForgeDiskError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    public static let cancelled = ForgeDiskError("Flash annulé.")
}

func errnoText(_ code: Int32 = errno) -> String { String(cString: strerror(code)) }

/// Lance un outil système et renvoie sa sortie ; erreur si le code retour n'est pas nul.
@discardableResult
func runTool(_ path: String, _ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    var environment = ProcessInfo.processInfo.environment
    environment["LC_ALL"] = "en_US.UTF-8"
    process.environment = environment
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw ForgeDiskError("\((path as NSString).lastPathComponent) a échoué : \(text)")
    }
    return data
}

public func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    return formatter.string(fromByteCount: bytes)
}

/// Lit exactement `count` octets, sauf en fin de flux. Renvoie le nombre d'octets lus.
func readFully(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) throws -> Int {
    var done = 0
    while done < count {
        let n = read(fd, buffer + done, count - done)
        if n == 0 { break }
        if n < 0 {
            if errno == EINTR { continue }
            throw ForgeDiskError("Erreur de lecture : \(errnoText())")
        }
        done += n
    }
    return done
}

func writeFully(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int, at offset: Int64) throws {
    var done = 0
    while done < count {
        let n = pwrite(fd, buffer + done, count - done, offset + Int64(done))
        if n < 0 {
            if errno == EINTR { continue }
            throw ForgeDiskError("Erreur d'écriture à \(formatBytes(offset + Int64(done))) : \(errnoText())")
        }
        if n == 0 { throw ForgeDiskError("Le disque n'accepte plus de données.") }
        done += n
    }
}
