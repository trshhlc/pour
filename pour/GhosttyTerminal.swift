import AppKit

@MainActor
enum GhosttyTerminal {
    static func open(connection: SSHConnection, title: String) async throws {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") != nil else {
            throw TransportError("Ghostty не найден. Установи его в папку «Программы».")
        }
        let launch = try RemoteTransport.terminalLaunch(connection)
        let command = launch.arguments.map(RemoteTransport.shellQuote).joined(separator: " ")
        let environment = launch.environment.sorted { $0.key < $1.key }
            .map { literal($0.key + "=" + $0.value) }.joined(separator: ", ")
        let source = """
        tell application id "com.mitchellh.ghostty"
            set cfg to new surface configuration
            set command of cfg to \(literal(command))
            set environment variables of cfg to {\(environment)}
            set wait after command of cfg to true
            set sshWindow to new window with configuration cfg
            set name override of selected tab of sshWindow to \(literal("SSH · " + title))
            activate window sshWindow
        end tell
        """
        try await Task.detached(priority: .userInitiated) {
            try execute(source)
        }.value
    }

    private nonisolated static func literal(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    private nonisolated static func execute(_ source: String) throws {
        guard let script = NSAppleScript(source: source) else {
            throw TransportError("Не удалось подготовить запуск Ghostty.")
        }
        var details: NSDictionary?
        script.executeAndReturnError(&details)
        guard let details else { return }
        if details[NSAppleScript.errorNumber] as? Int == -1743 {
            throw TransportError("Разреши Pour управлять Ghostty в настройках macOS → Конфиденциальность и безопасность → Автоматизация.")
        }
        let message = details[NSAppleScript.errorMessage] as? String ?? "Неизвестная ошибка."
        throw TransportError("Не удалось открыть SSH в Ghostty: " + message)
    }
}
