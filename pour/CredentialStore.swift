import Foundation
import Security
import Darwin

nonisolated enum CredentialStore {
    private static let service = "Pour.SSH.Password"

    static func save(password: String, for id: String) throws {
        guard !password.isEmpty, !password.contains("\n"), !password.contains("\r"), UUID(uuidString: id) != nil else {
            throw TransportError("Укажи пароль подключения.")
        }
        let query = baseQuery(id)
        let attributes: [String: Any] = [kSecValueData as String: Data(password.utf8)]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(password.utf8)
            item[kSecAttrLabel as String] = "Пароль SSH для Pour"
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw keychainError(status) }
        } else if update != errSecSuccess {
            throw keychainError(update)
        }
    }

    static func password(for id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw TransportError("Некорректная ссылка на пароль проекта.") }
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw keychainError(status) }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8), !password.isEmpty else {
            throw TransportError("Пароль проекта не удалось прочитать из Связки ключей.")
        }
        return password
    }

    static func remove(_ id: String) throws {
        let status = SecItemDelete(baseQuery(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw keychainError(status) }
    }

    // OpenSSH launches the same signed executable only for its password prompt.
    // Its stdout is a private pipe to SSH. The password never enters command arguments.
    static func runAskpassIfRequested() -> Bool {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let explicitMode = arguments.first == "--pour-askpass"
        let environment = ProcessInfo.processInfo.environment
        guard explicitMode || environment["POUR_ASKPASS_ACTIVE"] == "1" else { return false }
        let promptArguments = explicitMode ? Array(arguments.dropFirst()) : arguments
        guard let id = environment["POUR_CREDENTIAL_ID"],
              promptArguments.joined(separator: " ").lowercased().contains("password") else {
            // Unrecognised SSH challenges must fail closed instead of opening the app.
            exit(1)
        }
        do {
            let password = try password(for: id)
            try FileHandle.standardOutput.write(contentsOf: Data((password + "\n").utf8))
            return true
        } catch {
            fputs("Pour could not unlock the SSH password.\n", stderr)
            exit(1)
        }
    }

    private static func baseQuery(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id]
    }

    private static func keychainError(_ status: OSStatus) -> TransportError {
        if status == errSecItemNotFound { return TransportError("Пароль проекта отсутствует в Связке ключей. Сохрани данные подключения ещё раз.") }
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "код \(status)"
        return TransportError("Связка ключей: \(detail)")
    }
}
