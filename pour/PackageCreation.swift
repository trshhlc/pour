import Foundation

enum NewFolderKind: String, CaseIterable {
    case project = "Проект"
    case task = "Задача"
}

struct NewFolderForm {
    var kind: NewFolderKind = .project
    var name = ""
    var host = ""
    var username = ""
    var password = ""
    var port = "22"
    var remoteRoot = ""
    var summary = ""

    // The temporary folder is moved into place only after all files have been written.
    func create(in parent: URL, workspace: URL) throws -> URL {
        let fm = FileManager.default
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.hasPrefix("."), title.utf8.count <= 200,
              title.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil else {
            throw FormError("Введи название папки без слешей, двоеточий и начальной точки.")
        }
        let base = workspace.resolvingSymlinksInPath().standardizedFileURL
        let current = parent.resolvingSymlinksInPath().standardizedFileURL
        guard current == parent.standardizedFileURL,
              current.pathComponents.starts(with: base.pathComponents) else {
            throw FormError("Расположение папки изменилось. Выбери рабочую папку ещё раз.")
        }
        let destination = current.appendingPathComponent(title, isDirectory: true)
        guard !fm.fileExists(atPath: destination.path) else {
            throw FormError("В этой папке уже есть «\(title)».")
        }
        let staging = current.appendingPathComponent(".pour-new-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }

        switch kind {
        case .project:
            guard !password.isEmpty else { throw FormError("Введи пароль SSH.") }
            let credentialID = UUID().uuidString
            let config = try projectConfiguration(credentialID: credentialID)
            try config.write(in: staging)
            try fm.createDirectory(at: staging.appendingPathComponent("tasks"), withIntermediateDirectories: false)
            try Self.projectInstructions.write(to: staging.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            try CredentialStore.save(password: password, for: credentialID)
            do { try fm.moveItem(at: staging, to: destination) }
            catch { try? CredentialStore.remove(credentialID); throw error }
            return destination
        case .task:
            let brief = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            for folder in ["source", "patch"] {
                try fm.createDirectory(at: staging.appendingPathComponent(folder), withIntermediateDirectories: false)
            }
            try (brief.isEmpty ? title : brief).write(to: staging.appendingPathComponent("task.md"), atomically: true, encoding: .utf8)
            try Self.taskInstructions.write(to: staging.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            let manifest: [String: Any] = [
                "schemaVersion": 1, "status": "draft", "summary": brief.isEmpty ? title : brief,
                "files": [], "testing": []
            ]
            try writeJSON(manifest, to: staging.appendingPathComponent("manifest.json"))
        }
        try fm.moveItem(at: staging, to: destination)
        return destination
    }

    private func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    func projectConfiguration(credentialID: String) throws -> ProjectConfiguration {
        guard let number = Int(port), (1...65535).contains(number) else {
            throw FormError("SSH-порт должен быть числом от 1 до 65535.")
        }
        let config = ProjectConfiguration(
            remoteRoot: remoteRoot.trimmingCharacters(in: .whitespacesAndNewlines),
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            port: number, credentialID: credentialID, exclusions: ProjectConfiguration.defaultExclusions
        )
        _ = try config.connection()
        return config
    }

    private static let projectInstructions = """
    Базовый снимок сайта находится в project/. Он скачан без картинок, ядра Битрикса, кешей, upload и конфигураций с секретами. Это файловый снимок, содержимое базы данных сюда не входит.
    Изучай project/ при подготовке задач. Изменённые файлы сохраняй в папке соответствующей задачи, базовый снимок используй как исходную точку.
    Задачи находятся в tasks/. У каждой задачи есть task.md, source/, patch/ и manifest.json.
    Для изменения или удаления файла скопируй его исходную версию из project/ в source/ задачи с тем же относительным путём. Изменённые и новые версии записывай в patch/.
    Установка и восстановление выполняются пользователем через Pour.
    """

    private static let taskInstructions = """
    Прочитай task.md. Найди ближайший project.json вверх по дереву папок. Базовый снимок сайта лежит в project/ рядом с этим project.json.
    Изучи этот снимок перед подготовкой правки. Для каждого изменяемого или удаляемого файла скопируй ожидаемую исходную версию в source/ этой задачи.
    Подготовь изменённые и новые файлы в patch/. Пути в source/ и patch/ должны совпадать с путями относительно корня сайта.
    Обнови manifest.json версии 1. Укажи summary, files (path и operation: create, modify или delete), testing и status. Когда комплект готов, поставь status в ready.
    Опиши ручную проверку, зависимости и влияние на данные. Установка и восстановление выполняются пользователем через Pour.
    """
}

struct FormError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
