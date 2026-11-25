import AppKit

@MainActor
enum TerminalLauncher {
    static func open(connection: SSHConnection, title: String, preferences: AppPreferences? = nil) async throws {
        let application = (preferences ?? .shared).effectiveTerminal
        guard application.isAvailable else {
            throw TransportError("Не удалось найти " + application.title + " для открытия SSH.")
        }
        let launch = try RemoteTransport.terminalLaunch(connection)
        let source = try script(for: application, arguments: launch.arguments,
                                environment: launch.environment, title: title)
        try await Task.detached(priority: .userInitiated) {
            try execute(source, applicationName: application.title)
        }.value
    }

    nonisolated static func script(for application: TerminalApplication, arguments: [String],
                                   environment: [String: String], title: String) throws -> String {
        let command = arguments.map(RemoteTransport.shellQuote).joined(separator: " ")
        switch application {
        case .ghostty:
            let variables = environment.sorted { $0.key < $1.key }
                .map { literal($0.key + "=" + $0.value) }.joined(separator: ", ")
            return """
            tell application id "com.mitchellh.ghostty"
                set cfg to new surface configuration
                set command of cfg to \(literal(command))
                set environment variables of cfg to {\(variables)}
                set wait after command of cfg to true
                set sshWindow to new window with configuration cfg
                set name override of selected tab of sshWindow to \(literal("SSH · " + title))
                activate window sshWindow
            end tell
            """
        case .terminal:
            let assignments = environment.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }
            let terminalCommand = (["/usr/bin/env"] + assignments + arguments)
                .map(RemoteTransport.shellQuote).joined(separator: " ")
            return """
            tell application id "com.apple.Terminal"
                set sshTab to do script \(literal(terminalCommand))
                set custom title of sshTab to \(literal("SSH · " + title))
                activate
            end tell
            """
        case .automatic:
            throw TransportError("Не выбран терминал для открытия SSH.")
        }
    }

    private nonisolated static func literal(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    private nonisolated static func execute(_ source: String, applicationName: String) throws {
        guard let script = NSAppleScript(source: source) else {
            throw TransportError("Не удалось подготовить запуск " + applicationName + ".")
        }
        var details: NSDictionary?
        script.executeAndReturnError(&details)
        guard let details else { return }
        if details[NSAppleScript.errorNumber] as? Int == -1743 {
            throw TransportError("Разреши Pour управлять " + applicationName + " в настройках macOS → Конфиденциальность и безопасность → Автоматизация.")
        }
        let message = details[NSAppleScript.errorMessage] as? String ?? "Неизвестная ошибка."
        throw TransportError("Не удалось открыть SSH в " + applicationName + ": " + message)
    }
}
