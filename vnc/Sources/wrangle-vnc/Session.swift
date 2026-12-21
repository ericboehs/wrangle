import Darwin
import Foundation
import VNCCore

/// Tracks framebuffer updates applied by the session daemon's continuous reader.
final class FrameUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var failure: Error?

    func bump() {
        lock.withLock { count += 1 }
    }

    func fail(_ error: Error) {
        lock.withLock { if failure == nil { failure = error } }
    }

    func reset() {
        lock.withLock {
            count = 0
            failure = nil
        }
    }

    var value: Int { lock.withLock { count } }

    func checkError() throws {
        if let failure = lock.withLock({ failure }) { throw failure }
    }
}

/// Persistent VNC session: `session start|stop|status`, the detached daemon that holds one RFB
/// connection, and the CLI forwarding path.
extension WrangleVNC {
    static func errorMessageAndCode(_ error: Error) -> (String, Int32) {
        if let error = error as? VNCUsageError { return (error.message, 2) }
        if let error = error as? VNCStateError { return (error.description, 3) }
        if let error = error as? RFBError { return (error.description, 5) }
        if let error = error as? VNCTransportError { return (error.message, 5) }
        return ("\(error)", 5)
    }

    static func sessionId(label: String) -> String {
        VNCSession.id(endpoint: label, username: username)
    }

    // MARK: - session command

    static func runSessionCommand(
        _ args: [String], endpoint: VNCEndpoint, label: String, passwordPath: String?, home: String
    ) async throws -> Int32 {
        guard args.count == 1, let action = args.first, ["start", "stop", "status"].contains(action) else {
            throw VNCUsageError("usage: session start|stop|status")
        }
        let id = sessionId(label: label)
        let socket = VNCSession.socketPath(home: home, endpoint: label, username: username)
        let log = VNCSession.logPath(home: home, endpoint: label, username: username)
        let manager = FileManager.default

        switch action {
        case "start":
            if manager.fileExists(atPath: socket), VNCSession.socketIsLive(path: socket) {
                print("session \(id) already running")
                return 0
            }
            try? manager.removeItem(atPath: socket)
            let directory = VNCSession.directory(home: home).path
            try manager.createDirectory(
                atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
            if manager.fileExists(atPath: log) { try? manager.removeItem(atPath: log) }

            let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
            var daemonArgs = [executable, "--endpoint", label]
            if let passwordPath, !passwordPath.isEmpty {
                daemonArgs += ["--password-file", passwordPath]
            }
            if let username { daemonArgs += ["--username", username] }
            daemonArgs.append("__session-daemon")
            let pid = try spawnDaemon(executable: executable, arguments: daemonArgs, logPath: log)

            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if VNCSession.socketIsLive(path: socket) {
                    print("session \(id) started")
                    return 0
                }
                var status: Int32 = 0
                let waited = waitpid(pid, &status, WNOHANG)
                if waited == pid {
                    fail("session \(id) failed to start (see \(log))")
                    return 5
                }
                usleep(50_000)
            }
            kill(pid, SIGTERM)
            fail("session \(id) did not become ready (see \(log))")
            return 5

        case "stop":
            if manager.fileExists(atPath: socket), VNCSession.socketIsLive(path: socket) {
                _ = forwardToSession(socketPath: socket, args: ["session", "stop"])
                var attempts = 0
                while manager.fileExists(atPath: socket), attempts < 20 {
                    usleep(25_000)
                    attempts += 1
                }
                try? manager.removeItem(atPath: socket)
                print("session \(id) stopped")
                return 0
            }
            try? manager.removeItem(atPath: socket)
            print("session \(id) not running")
            return 0

        default:
            if manager.fileExists(atPath: socket), VNCSession.socketIsLive(path: socket) {
                print("session \(id) running")
                return 0
            }
            try? manager.removeItem(atPath: socket)
            print("session \(id) not running")
            return 1
        }
    }

    // MARK: - daemon

    static func runSessionDaemon(endpointString: String?, passwordPath: String?) async -> Int32 {
        do {
            let endpoint = try parseEndpoint(endpointString)
            let password = try loadPassword(passwordPath)
            let label = "\(endpoint.host):\(endpoint.port)"
            let home = wrangleHome()
            let id = sessionId(label: label)
            let socket = VNCSession.socketPath(home: home, endpoint: label, username: username)
            let manager = FileManager.default
            let directory = VNCSession.directory(home: home).path
            try manager.createDirectory(
                atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
            try? manager.removeItem(atPath: socket)

            var (client, _, server) = try await open(endpoint, password)
            // Establish a complete initial frame once; later commands refresh incrementally.
            _ = try await waitForCompleteFrame(client)
            let updates = FrameUpdates()
            var reader: Task<Void, Never>? = startFrameReader(client: client, updates: updates)
            activeUpdates = updates
            let listenFD = try bindUnixSocket(path: socket)
            logLine("session \(id) ready")

            let idle = SessionIdle.configuredSeconds(environment: ProcessInfo.processInfo.environment)
            var lastActivity = Date()
            defer {
                unlink(socket)
                close(listenFD)
                reader?.cancel()
                activeUpdates = nil
                client.close()
            }

            while true {
                let now = Date()
                if SessionIdle.shouldExit(lastActivity: lastActivity, now: now, idle: idle) {
                    logLine("session \(id) idle")
                    return 0
                }
                let remaining = SessionIdle.remaining(lastActivity: lastActivity, now: now, idle: idle)
                let timeoutMs = Int32(max(1, min(remaining, 1.0) * 1000))
                var descriptor = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, timeoutMs)
                if ready <= 0 { continue }
                let connection = accept(listenFD, nil, nil)
                if connection < 0 { continue }
                defer { close(connection) }

                guard let line = readLine(fd: connection), !line.isEmpty,
                    let request = VNCSessionProtocol.decodeRequest(line)
                else { continue }

                if request.args == ["session", "stop"] {
                    let response = VNCSessionResponse(stdout: "", stderr: "", exit: 0)
                    _ = writeAll(fd: connection, data: VNCSessionProtocol.encodeResponse(response))
                    unlink(socket)
                    logLine("session \(id) stopped")
                    return 0
                }

                var merged = ProcessInfo.processInfo.environment
                for (key, value) in request.env { merged[key] = value }
                merged.removeValue(forKey: "WRANGLE_VNC_PASSWORD_FILE")
                commandEnvironment = merged
                if !request.cwd.isEmpty {
                    _ = manager.changeCurrentDirectoryPath(request.cwd)
                }

                let response = await handleSessionRequest(
                    request, endpoint: endpoint, password: password, label: label, home: home,
                    client: &client, server: &server, updates: updates, reader: &reader)
                lastActivity = Date()
                output.capture = false
                _ = writeAll(fd: connection, data: VNCSessionProtocol.encodeResponse(response))
            }
        } catch {
            let (message, code) = errorMessageAndCode(error)
            logLine(message)
            return code
        }
    }

    static func handleSessionRequest(
        _ request: VNCSessionRequest, endpoint: VNCEndpoint, password: String?, label: String,
        home: String, client: inout RFBClient, server: inout RFBClient.ServerInit,
        updates: FrameUpdates, reader: inout Task<Void, Never>?
    ) async -> VNCSessionResponse {
        output.capture = true
        output.clear()
        inputSent = false
        preFramed = false
        guard let command = request.args.first else {
            return VNCSessionResponse(stdout: "", stderr: "session request has no command\n", exit: 2)
        }
        let args = Array(request.args.dropFirst())

        func runOnce() async throws -> Int32 {
            inputSent = false
            preFramed = false
            try updates.checkError()
            try await refreshSessionFrame(client)
            preFramed = true
            defer { preFramed = false }
            return try await executeCommand(
                command, args, client: client, server: server, label: label, home: home)
        }

        var exit: Int32
        do {
            exit = try await runOnce()
        } catch RFBError.closed where !inputSent {
            reader?.cancel()
            _ = await reader?.value
            client.close()
            recordSessionEnd()
            do {
                let (newClient, _, newServer) = try await open(endpoint, password)
                client = newClient
                server = newServer
                updates.reset()
                activeUpdates = updates
                reader = startFrameReader(client: client, updates: updates)
                _ = try await waitForCompleteFrame(client)
                output.clear()
                do {
                    exit = try await runOnce()
                } catch {
                    let (message, code) = errorMessageAndCode(error)
                    output.err(message)
                    exit = code
                }
            } catch {
                let (message, code) = errorMessageAndCode(error)
                output.err(message)
                exit = code
            }
        } catch {
            let (message, code) = errorMessageAndCode(error)
            output.err(message)
            exit = code
        }
        return VNCSessionResponse(stdout: output.stdout, stderr: output.stderr, exit: Int(exit))
    }

    /// Continuously reads framebuffer updates on the daemon's live connection; RFBClient settles
    /// each update with the next incremental request, so the framebuffer stays fresh without a
    /// per-command reader that would have to be cancelled mid-stream.
    static func startFrameReader(client: RFBClient, updates: FrameUpdates) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                do {
                    guard case .framebufferUpdate = try await client.readMessage() else { continue }
                    updates.bump()
                } catch is CancellationError {
                    break
                } catch {
                    if !Task.isCancelled { updates.fail(error) }
                    break
                }
            }
        }
    }

    static func logLine(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    // MARK: - forwarding and spawning

    static func forwardToSession(socketPath: String, args: [String]) -> VNCSessionResponse? {
        let fd = connectUnix(path: socketPath)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 300, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let request = VNCSessionRequest(
            args: args, cwd: FileManager.default.currentDirectoryPath,
            env: VNCSessionProtocol.filterEnvironment(ProcessInfo.processInfo.environment))
        let data = VNCSessionProtocol.encodeRequest(request)
        guard writeAll(fd: fd, data: data) else { return nil }
        guard let reply = readLine(fd: fd, maxBytes: 32 * 1024 * 1024) else { return nil }
        return VNCSessionProtocol.decodeResponse(reply)
    }

    static func spawnDaemon(executable: String, arguments: [String], logPath: String) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { if let pointer = $0 { free(pointer) } } }
        var envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map {
            strdup("\($0.key)=\($0.value)")
        }
        envp.append(nil)
        defer { envp.forEach { if let pointer = $0 { free(pointer) } } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp)
        guard result == 0 else {
            throw VNCTransportError("cannot start session daemon: \(String(cString: strerror(result)))")
        }
        return pid
    }

    // MARK: - Unix socket helpers

    static func fillAddress(_ address: inout sockaddr_un, path: String) -> Bool {
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return false }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                for (index, byte) in bytes.enumerated() {
                    destination[index] = CChar(bitPattern: byte)
                }
                destination[bytes.count] = 0
            }
        }
        return true
    }

    static func bindUnixSocket(path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw VNCTransportError("cannot create session socket: \(String(cString: strerror(errno)))")
        }
        var address = sockaddr_un()
        guard fillAddress(&address, path: path) else {
            close(fd)
            throw VNCTransportError("session socket path is too long")
        }
        unlink(path)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                bind(fd, socketPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw VNCTransportError("cannot bind session socket: \(message)")
        }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw VNCTransportError("cannot listen on session socket: \(message)")
        }
        return fd
    }

    static func connectUnix(path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var address = sockaddr_un()
        guard fillAddress(&address, path: path) else {
            close(fd)
            return -1
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                connect(fd, socketPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let n = write(fd, base + sent, raw.count - sent)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }

    static func readLine(fd: Int32, maxBytes: Int = 4 * 1024 * 1024) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < maxBytes {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
            if let newline = data.firstIndex(of: 0x0A) {
                return Data(data[..<newline])
            }
        }
        return data.isEmpty ? nil : data
    }
}
