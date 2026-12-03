import Foundation

nonisolated struct ProjectConfiguration: Codable, Sendable {
    var sshAlias: String?
    var remoteRoot: String?
    var host: String?
    var username: String?
    var port: Int?
    var credentialID: String?
    var exclusions: [String]?

    static let defaultExclusions = [
        "/upload/", "/bitrix/modules/", "/bitrix/admin/", "/bitrix/tools/",
        "/bitrix/js/", "/bitrix/css/", "/bitrix/images/", "/bitrix/fonts/",
        "/bitrix/themes/", "/bitrix/panel/", "/bitrix/wizards/",
        "/bitrix/gadgets/", "/bitrix/activities/", "/bitrix/components/bitrix/",
        "/bitrix/cache/", "/bitrix/managed_cache/", "/bitrix/stack_cache/",
        "/bitrix/html_pages/", "/bitrix/backup/", "/bitrix/tmp/", "/bitrix/updates/",
        "/bitrix/.settings.php", "/bitrix/.settings_extra.php",
        "/bitrix/php_interface/dbconn.php", ".env", ".env.*",
        ".git/", ".svn/", "node_modules/", "cache/", "managed_cache/", "stack_cache/", "*.log"
    ]

    private static let snapshotImageExclusions = [
        "avif", "bmp", "gif", "heic", "heif", "ico", "jpeg", "jpg", "jxl",
        "png", "apng", "svg", "svgz", "tif", "tiff", "webp"
    ].map { ext in
        // rsync matches case-sensitive globs, so cover mixed-case extensions too.
        "*." + ext.map { "[\($0)\($0.uppercased())]" }.joined()
    }

    var snapshotExclusions: [String] {
        (exclusions ?? Self.defaultExclusions) + Self.snapshotImageExclusions
    }

    static func read(in project: URL) throws -> Self {
        let url = project.appendingPathComponent("project.json")
        guard try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw FormError("Настройки проекта должны быть обычным файлом.")
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func write(in project: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: project.appendingPathComponent("project.json"), options: .atomic)
    }

    func connection() throws -> SSHConnection {
        guard let host, let username, let remoteRoot, let credentialID,
              !credentialID.isEmpty else {
            throw FormError("Открой настройки проекта и укажи сервер, логин, пароль и корень сайта.")
        }
        let connection = SSHConnection(host: host, user: username, port: port ?? 22,
                                       remoteRoot: remoteRoot, credentialID: credentialID)
        _ = try connection.validated()
        return connection
    }
}
