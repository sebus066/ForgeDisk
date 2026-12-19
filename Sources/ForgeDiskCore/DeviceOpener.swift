import CDisk
import Foundation
import Security

/// Ouvre un disque brut sans jamais lancer l'app en administrateur : l'outil système
/// `authopen` ouvre ce seul disque, après accord de l'utilisateur, et nous passe le descripteur.
public enum DeviceOpener {
    static func openForWriting(_ drive: Drive) throws -> Int32 {
        let direct = open(drive.rawPath, O_RDWR | O_CLOEXEC)
        if direct >= 0 { return direct }
        guard errno == EACCES || errno == EPERM else {
            throw ForgeDiskError("Impossible d'ouvrir \(drive.id) : \(errnoText())")
        }
        return try authorize(right: "sys.openfile.readwrite.\(drive.rawPath)") { token in
            try receive(from: "/usr/libexec/authopen",
                        ["-stdoutpipe", "-extauth", "-o", "\(O_RDWR)", drive.rawPath], input: token)
        }
    }

    private static func authorize<T>(right: String, _ body: (Data) throws -> T) throws -> T {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else {
            throw ForgeDiskError("Le service d'autorisation de macOS ne répond pas.")
        }
        defer { AuthorizationFree(reference, [.destroyRights]) }
        let status = right.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) {
                var rights = AuthorizationRights(count: 1, items: $0)
                return AuthorizationCopyRights(reference, &rights, nil,
                                               [.interactionAllowed, .extendRights, .preAuthorize], nil)
            }
        }
        if status == errAuthorizationCanceled { throw ForgeDiskError.cancelled }
        guard status == errAuthorizationSuccess else {
            throw ForgeDiskError("Autorisation refusée par macOS (code \(status)).")
        }
        var external = AuthorizationExternalForm()
        guard AuthorizationMakeExternalForm(reference, &external) == errAuthorizationSuccess else {
            throw ForgeDiskError("Impossible de transmettre l'autorisation.")
        }
        return try body(withUnsafeBytes(of: &external) { Data($0) })
    }

    /// Lance un outil qui renvoie un descripteur ouvert sur sa sortie standard.
    public static func receive(from tool: String, _ arguments: [String], input: Data) throws -> Int32 {
        var sockets: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw ForgeDiskError(errnoText()) }
        defer { close(sockets[0]) }
        _ = fcntl(sockets[0], F_SETFD, FD_CLOEXEC)
        let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        let process = Process(), stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = child
        process.standardError = FileHandle.nullDevice
        try process.run()
        try? child.close()   // sinon on attendrait indéfiniment si l'outil échoue
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
        let fd = cdisk_receive_fd(sockets[0])
        process.waitUntilExit()
        guard fd >= 0 else { throw ForgeDiskError("macOS a refusé l'accès au disque.") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }
}
