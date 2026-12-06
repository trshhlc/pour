import Foundation
import Darwin

nonisolated struct TransportError: LocalizedError, Sendable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

nonisolated struct SSHConnection: Sendable, Equatable {
    let host: String
    let user: String
    let port: Int
    let remoteRoot: String
    let credentialID: String

    func validated() throws -> SSHConnection {
        let ordinaryHost = host.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]*$", options: .regularExpression) != nil
        let ipv6 = host.contains(":") && host.range(of: "^[A-Fa-f0-9:]+$", options: .regularExpression) != nil
        guard ordinaryHost || ipv6 else { throw TransportError("Укажи имя сервера или его IP без протокола и пути.") }
        guard user.range(of: "^[A-Za-z0-9_][A-Za-z0-9_.@-]*$", options: .regularExpression) != nil else {
            throw TransportError("Проверь логин SSH.")
        }
        guard (1...65535).contains(port) else { throw TransportError("Порт SSH должен быть от 1 до 65535.") }
        guard UUID(uuidString: credentialID) != nil else { throw TransportError("Нет сохранённого пароля проекта.") }
        try RemoteTransport.validateRemotePath(remoteRoot)
        return self
    }

    var hostLabel: String { port == 22 ? host : "[\(host)]:\(port)" }
    var rsyncHost: String { host.contains(":") ? "[\(host)]" : host }
}

nonisolated struct HostIdentity: Sendable {
    let known: Bool
    let fingerprint: String
    let keyLines: String
}

nonisolated enum RemoteTransport {
    typealias Logger = @Sendable (String) -> Void

    private struct SharedConnection: Sendable {
        let connection: SSHConnection
        let socket: String
    }

    @TaskLocal private static var sharedConnection: SharedConnection?

    static func withSharedConnection<T: Sendable>(_ connection: SSHConnection, log: Logger,
                                                   body: @Sendable () async throws -> T) async throws -> T {
        let connection = try connection.validated()
        var template = FileManager.default.temporaryDirectory.appendingPathComponent("p.XXXXXX").path.utf8CString
        // OpenSSH appends a dot and sixteen characters while creating the socket.
        guard template.count + 2 + 17 <= MemoryLayout.size(ofValue: sockaddr_un().sun_path),
              let directory = template.withUnsafeMutableBufferPointer({ buffer in
                  mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
              }) else {
            log("Общее SSH-соединение здесь недоступно. Использую отдельные подключения.")
            return try await body()
        }
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/s"
        let socket = path.replacingOccurrences(of: "%", with: "%%")
        let base = try sshArguments(connection)
        let close = base + ["-S", socket, "-O", "exit", connection.host]

        do {
            log("Открываю SSH-соединение для операции.")
            let started = ContinuousClock.now
            let environment = try authenticationEnvironment(connection)
            do {
                _ = try await CommandRunner.run("/usr/bin/ssh",
                    base + ["-S", socket, "-o", "ControlMaster=auto", "-o", "ControlPersist=20",
                            connection.host, "true"], environment: environment)
            } catch {
                log("Тайминг · Открытие SSH: " + DeploymentService.elapsed(since: started))
                throw error
            }
            log("Тайминг · Открытие SSH: " + DeploymentService.elapsed(since: started))
            guard FileManager.default.fileExists(atPath: path) else {
                log("Общее SSH-соединение не открылось. Использую отдельные подключения.")
                return try await body()
            }
            log("SSH-соединение открыто. Переиспользую его для проверок и передачи файлов.")
            let result = try await $sharedConnection.withValue(SharedConnection(connection: connection, socket: socket)) {
                try await body()
            }
            await closeSharedConnection(path: path, arguments: close)
            return result
        } catch {
            await closeSharedConnection(path: path, arguments: close)
            throw error
        }
    }

    private static func closeSharedConnection(path: String, arguments: [String]) async {
        guard FileManager.default.fileExists(atPath: path) else { return }
        // Cleanup must also run when the operation was cancelled.
        await Task.detached {
            _ = try? await CommandRunner.run("/usr/bin/ssh", arguments)
        }.value
    }

    static func hostKeys(_ connection: SSHConnection, scanKnown: Bool = true) async throws -> HostIdentity {
        let connection = try connection.validated()
        let paths = try storage()
        let existing = try await CommandRunner.run("/usr/bin/ssh-keygen", ["-F", connection.hostLabel, "-f", paths.knownHosts.path], allowedExitCodes: [0, 1])
        let old = existing.output.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
        // The actual SSH handshake still checks the saved keys with StrictHostKeyChecking=yes.
        if !scanKnown, !old.isEmpty {
            return HostIdentity(known: true, fingerprint: "", keyLines: "")
        }
        let scan = try await CommandRunner.run("/usr/bin/ssh-keyscan", ["-T", "10", "-p", String(connection.port), connection.host])
        let keys = scan.output.split(separator: "\n").filter { !$0.hasPrefix("#") && $0.split(separator: " ").count >= 3 }.map(String.init)
        guard !keys.isEmpty else { throw TransportError("Сервер не предоставил ключ SSH. Проверь адрес и порт.") }
        if !old.isEmpty && Set(old.map(keyValue)).isDisjoint(with: Set(keys.map(keyValue))) {
            throw TransportError("Ключ SSH-сервера изменился. Подключение остановлено. Сверь новый ключ с администратором сервера.")
        }
        let file = paths.directory.appendingPathComponent("key-" + UUID().uuidString)
        try Data((keys.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        let fingerprints = try await CommandRunner.run("/usr/bin/ssh-keygen", ["-l", "-f", file.path, "-E", "sha256"])
        return HostIdentity(known: !old.isEmpty, fingerprint: fingerprints.output.trimmingCharacters(in: .whitespacesAndNewlines), keyLines: keys.joined(separator: "\n") + "\n")
    }

    static func trust(_ identity: HostIdentity, connection: SSHConnection) throws {
        _ = try connection.validated()
        let paths = try storage()
        let lines = identity.keyLines.split(separator: "\n").map(String.init)
        guard !lines.isEmpty, lines.allSatisfy({ $0.split(separator: " ").first.map(String.init) == connection.hostLabel }) else {
            throw TransportError("Ключ сервера не соответствует этому подключению.")
        }
        let handle = try FileHandle(forWritingTo: paths.knownHosts)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(identity.keyLines.utf8))
    }

    static func execute(connection: SSHConnection, script: String, log: @escaping Logger = { _ in }) async throws -> String {
        let connection = try connection.validated()
        return try await withAuthentication(connection) { environment in
            let arguments = try sshArguments(connection) + [connection.host, script]
            let result = try await CommandRunner.run("/usr/bin/ssh", arguments, environment: environment, log: log)
            return result.output
        }
    }

    static func download(connection: SSHConnection, remotePath: String, local: URL, excludes: [String] = [], files: [String]? = nil, log: @escaping Logger = { _ in }) async throws {
        try await transfer(connection: connection, remotePath: remotePath, local: local, excludes: excludes, files: files, upload: false, log: log)
    }

    static func upload(connection: SSHConnection, local: URL, remotePath: String, files: [String], log: @escaping Logger = { _ in }) async throws {
        guard !files.isEmpty else { return }
        try await transfer(connection: connection, remotePath: remotePath, local: local, excludes: [], files: files, upload: true, log: log)
    }

    static func shellQuote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func validateRemotePath(_ path: String) throws {
        guard !path.isEmpty, !path.hasPrefix("-"), !path.hasPrefix("~"), !path.contains("\\"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.split(separator: "/").contains("..") else {
            throw TransportError("Укажи корень сайта, например public_html/ или /var/www/site/. Переходы .. недопустимы.")
        }
    }

    static func terminalLaunch(_ connection: SSHConnection) throws -> (arguments: [String], environment: [String: String]) {
        let connection = try connection.validated()
        let command = "cd " + shellQuote(connection.remoteRoot) + " && exec \"${SHELL:-/bin/sh}\" -l"
        let arguments = try sshArguments(connection, externalTerminal: true) + ["-t", connection.host, command]
        let keys: Set<String> = ["SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "DISPLAY",
                                 "POUR_ASKPASS_ACTIVE", "POUR_CREDENTIAL_ID", "LC_ALL", "LANG"]
        let environment = try authenticationEnvironment(connection).filter { keys.contains($0.key) }
        return (["/usr/bin/ssh"] + arguments, environment)
    }

    // External terminals obtain public host keys through the signed application,
    // which retains access to its protected app-data container.
    static func runKnownHostsIfRequested() -> Bool {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.first == "--pour-known-hosts" else { return false }
        do {
            guard arguments.count == 2, arguments[1].utf8.count <= 4096,
                  let data = Data(base64Encoded: arguments[1]),
                  let host = String(data: data, encoding: .utf8),
                  host.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw TransportError("Некорректный запрос доверенного ключа.")
            }
            let content = try String(contentsOf: storage().knownHosts, encoding: .utf8)
            let lines = content.split(separator: "\n").filter { line in
                guard let names = line.split(separator: " ").first else { return false }
                return names.split(separator: ",").contains(Substring(host))
            }
            guard !lines.isEmpty else { throw TransportError("Нет сохранённого ключа для этого сервера.") }
            try FileHandle.standardOutput.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
            return true
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data(("Pour: " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func transfer(connection: SSHConnection, remotePath: String, local: URL, excludes: [String], files: [String]?, upload: Bool, log: @escaping Logger) async throws {
        let connection = try connection.validated()
        try validateRemotePath(remotePath)
        guard local.isFileURL else { throw TransportError("Нужна локальная папка для синхронизации.") }
        let values = try local.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw TransportError("Папка синхронизации должна быть обычной папкой.") }
        try await withAuthentication(connection) { environment in
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("pour-files-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            // Preserve file times and permissions while omitting symlinks, devices and ownership.
            var arguments = [files == nil ? "-crtpz" : "-ctpz", "--progress", "--stats", "--timeout=120"]
            guard let wrapper = environment["POUR_SSH_WRAPPER"] else { throw TransportError("Не подготовлен запуск SSH.") }
            arguments += ["-e", "/bin/sh " + shellQuote(wrapper)]
            for exclude in excludes {
                guard exclude.rangeOfCharacter(from: .controlCharacters) == nil else { throw TransportError("Некорректное исключение синхронизации.") }
                arguments.append("--exclude=" + exclude)
            }
            if let files {
                guard !files.isEmpty else { return }
                for path in files {
                    guard !path.hasPrefix("/"), !path.hasPrefix("-"), !path.hasPrefix("~"),
                          path.rangeOfCharacter(from: .controlCharacters) == nil,
                          path.components(separatedBy: "/").allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                        throw TransportError("Недопустимый путь в списке переноса.")
                    }
                }
                try Data((files.joined(separator: "\0") + "\0").utf8).write(to: temp, options: .atomic)
                arguments += ["-0", "--files-from=" + temp.path]
            }
            let remote = connection.rsyncHost + ":" + shellQuote(withTrailingSlash(remotePath))
            let folder = withTrailingSlash(local.path)
            arguments += upload ? [folder, remote] : [remote, folder]
            _ = try await CommandRunner.run("/usr/bin/rsync", arguments, environment: environment, captureCompleteOutput: false, log: log)
        }
    }

    private static func sshArguments(_ connection: SSHConnection, externalTerminal: Bool = false) throws -> [String] {
        let trust: [String]
        if externalTerminal {
            guard let executable = Bundle.main.executableURL else { throw TransportError("Не найден исполняемый файл Pour.") }
            let host = Data(connection.hostLabel.utf8).base64EncodedString()
            let helper = [executable.path, "--pour-known-hosts", host].map(sshConfigQuote).joined(separator: " ")
            trust = ["-o", "UserKnownHostsFile=/dev/null", "-o", "KnownHostsCommand=" + helper]
        } else {
            trust = ["-o", "UserKnownHostsFile=" + sshConfigQuote(try storage().knownHosts.path)]
        }
        let reuse = !externalTerminal && sharedConnection?.connection == connection
            ? sharedConnection.map { ["-S", $0.socket, "-o", "ControlMaster=no"] } ?? []
            : []
        return ["-F", "/dev/null", "-p", String(connection.port), "-l", connection.user,
                "-o", "StrictHostKeyChecking=yes"] + trust +
               ["-o", "GlobalKnownHostsFile=/dev/null", "-o", "ConnectTimeout=15",
                "-o", "ConnectionAttempts=1", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                "-o", "NumberOfPasswordPrompts=1", "-o", "PreferredAuthentications=password,keyboard-interactive",
                "-o", "PubkeyAuthentication=no", "-o", "LogLevel=ERROR"] + reuse
    }

    private static func sshConfigQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func withAuthentication<T: Sendable>(_ connection: SSHConnection, body: @Sendable ([String: String]) async throws -> T) async throws -> T {
        var environment = try authenticationEnvironment(connection)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pour-auth-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        // rsync parses -e using its own limited tokenizer. Keep its command simple
        // and let a real shell preserve SSH options, including paths with spaces.
        let wrapper = folder.appendingPathComponent("ssh")
        let sshCommand = try (["/usr/bin/ssh"] + sshArguments(connection)).map(shellQuote).joined(separator: " ")
        let wrapperScript = "#!/bin/sh\nexec " + sshCommand + " \"$@\"\n"
        try Data(wrapperScript.utf8).write(to: wrapper, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        environment["POUR_SSH_WRAPPER"] = wrapper.path
        return try await body(environment)
    }

    private static func authenticationEnvironment(_ connection: SSHConnection) throws -> [String: String] {
        _ = try CredentialStore.password(for: connection.credentialID)
        guard let executable = Bundle.main.executableURL else { throw TransportError("Не найден исполняемый файл Pour.") }
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS"] = executable.path
        environment["POUR_ASKPASS_ACTIVE"] = "1"
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment["DISPLAY"] = "pour:0"
        environment["POUR_CREDENTIAL_ID"] = connection.credentialID
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        return environment
    }

    private static func keyValue(_ line: String) -> String { line.split(separator: " ").dropFirst().prefix(2).joined(separator: " ") }
    private static func withTrailingSlash(_ path: String) -> String { path.hasSuffix("/") ? path : path + "/" }

    private static func storage() throws -> (directory: URL, knownHosts: URL) {
        let fm = FileManager.default
        let directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Pour/SSH", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let knownHosts = directory.appendingPathComponent("known_hosts")
        if !fm.fileExists(atPath: knownHosts.path) {
            guard fm.createFile(atPath: knownHosts.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                throw TransportError("Не удалось создать хранилище ключей серверов.")
            }
        }
        return (directory, knownHosts)
    }
}

private nonisolated struct CommandResult: Sendable {
    let output: String
    let diagnostic: String
}

private nonisolated final class CommandRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                    allowedExitCodes: Set<Int32> = [0], captureCompleteOutput: Bool = true, log: @escaping RemoteTransport.Logger = { _ in }) async throws -> CommandResult {
        let runner = CommandRunner()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try runner.perform(executable, arguments, environment: environment, allowedExitCodes: allowedExitCodes, captureCompleteOutput: captureCompleteOutput, log: log)
            }.value
        } onCancel: { runner.cancel() }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let active = process
        lock.unlock()
        if let active, active.isRunning { active.terminate() }
    }

    private func perform(_ executable: String, _ arguments: [String], environment: [String: String]?, allowedExitCodes: Set<Int32>, captureCompleteOutput: Bool, log: @escaping RemoteTransport.Logger) throws -> CommandResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        let output = Pipe(), diagnostic = Pipe()
        task.standardOutput = output
        task.standardError = diagnostic
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        process = task
        do { try task.run() } catch { process = nil; lock.unlock(); throw TransportError("Не удалось запустить \(URL(fileURLWithPath: executable).lastPathComponent): \(error.localizedDescription)") }
        lock.unlock()
        let out = CommandOutput(), err = CommandOutput()
        let readers = DispatchGroup()
        for (pipe, buffer) in [(output, out), (diagnostic, err)] {
            readers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { readers.leave() }
                while let data = try? pipe.fileHandleForReading.read(upToCount: 16_384), !data.isEmpty {
                    buffer.append(data)
                    let text = String(decoding: data, as: UTF8.self)
                    log(text)
                }
            }
        }
        task.waitUntilExit()
        readers.wait()
        lock.lock()
        process = nil
        let stopped = cancelled
        lock.unlock()
        if stopped { throw CancellationError() }
        let result = CommandResult(output: out.text, diagnostic: err.text)
        guard allowedExitCodes.contains(task.terminationStatus) else {
            let detail = (result.diagnostic.isEmpty ? result.output : result.diagnostic).trimmingCharacters(in: .whitespacesAndNewlines)
            throw TransportError("\(URL(fileURLWithPath: executable).lastPathComponent) завершился с кодом \(task.terminationStatus).\(detail.isEmpty ? "" : "\n" + detail)")
        }
        guard !captureCompleteOutput || !out.truncated else { throw TransportError("Ответ сервера слишком большой для этой операции.") }
        return result
    }
}

private nonisolated final class CommandOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private(set) var truncated = false
    func append(_ data: Data) {
        lock.lock()
        let remaining = max(0, 4 * 1024 * 1024 - bytes.count)
        bytes.append(data.prefix(remaining))
        if data.count > remaining { truncated = true }
        lock.unlock()
    }
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: bytes, as: UTF8.self)
    }
}
