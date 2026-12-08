import Foundation
import Darwin

nonisolated struct BrowserFolder: Identifiable, Sendable {
    enum Kind: Sendable { case folder, project, task }
    let url: URL
    let kind: Kind
    var createdAt: Date? = nil
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

nonisolated struct BrowserProject: Sendable {
    let url: URL
    var name: String { url.lastPathComponent }
    let sshAlias: String?
    let remoteRoot: String?
    let host: String?
    let username: String?
    let port: Int?
    let credentialID: String?
}

nonisolated struct BrowserTask: Sendable {
    struct FileEntry: Identifiable, Decodable, Sendable, Equatable {
        let path: String
        let operation: String
        var id: String { path }
    }

    let summary: String
    let status: String
    var files: [FileEntry]
    let testing: [String]
    var issues: [String]
    let legacy: Bool
    var manualChangesOnly = false
    var readyForDeployment: Bool { legacy || status == "ready" || (status == "draft" && manualChangesOnly) }
    var unchanged = Set<String>()
    let readme: String?
}

nonisolated struct BrowserPage: Sendable {
    let folders: [BrowserFolder]
    let project: BrowserProject?
    let task: BrowserTask?
    let issues: [String]
}

nonisolated enum ProjectBrowser {
    private struct Manifest: Decodable {
        let schemaVersion: Int
        let summary: String
        let status: String
        let files: [BrowserTask.FileEntry]
        let testing: [String]?
    }
    private struct Problem: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { detail }
    }
    private static var fm: FileManager { .default }

    static func load(root: URL, directory: URL) throws -> BrowserPage {
        let base = root.standardizedFileURL
        let current = directory.standardizedFileURL
        let baseParts = base.pathComponents
        guard base.isFileURL, current.isFileURL,
              current.pathComponents.starts(with: baseParts) else {
            throw Problem("Эта папка находится за пределами выбранного каталога.")
        }
        var ancestors = [base]
        for name in current.pathComponents.dropFirst(baseParts.count) {
            ancestors.append(ancestors[ancestors.count - 1].appendingPathComponent(name))
        }
        for url in ancestors where try itemType(url) != .typeDirectory {
            throw Problem("«\(url.lastPathComponent)» не является обычной папкой.")
        }

        var project: BrowserProject?
        var issues: [String] = []
        if let owner = ancestors.reversed().first(where: { exists($0.appendingPathComponent("project.json")) }) {
            do {
                let config: ProjectConfiguration = try decode(at: owner.appendingPathComponent("project.json"))
                project = BrowserProject(url: owner,
                                         sshAlias: nonempty(config.sshAlias), remoteRoot: nonempty(config.remoteRoot),
                                         host: nonempty(config.host), username: nonempty(config.username),
                                         port: config.port, credentialID: config.credentialID)
            } catch {
                issues.append("project.json (\(owner.lastPathComponent)): \(error.localizedDescription)")
            }
        }

        var children = try fm.contentsOfDirectory(at: current, includingPropertiesForKeys: nil,
                                                   options: [.skipsHiddenFiles])
        if project?.url.path == current.path {
            let tasks = current.appendingPathComponent("tasks", isDirectory: true)
            children.removeAll { ["project", "tasks"].contains($0.lastPathComponent) }
            if try bundleFileType(under: current, components: ["tasks"]) == .typeDirectory {
                children += try fm.contentsOfDirectory(at: tasks, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            }
        }
        let folders = children.compactMap { url -> BrowserFolder? in
            guard (try? itemType(url)) == .typeDirectory else { return nil }
            let kind = kind(of: url)
            let created = kind == .task ? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) : nil
            return BrowserFolder(url: url, kind: kind, createdAt: created)
        }.sorted { lhs, rhs in
            if (lhs.kind == .project) != (rhs.kind == .project) { return lhs.kind == .project }
            if (lhs.kind == .task) != (rhs.kind == .task) { return lhs.kind != .task }
            if lhs.createdAt != rhs.createdAt { return (lhs.createdAt ?? .distantPast) > (rhs.createdAt ?? .distantPast) }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.url.path < rhs.url.path : order == .orderedAscending
        }

        let manifest = current.appendingPathComponent("manifest.json")
        var task: BrowserTask?
        if exists(manifest) {
            task = readManifest(in: current)
        } else if isLegacy(current) {
            task = readLegacy(in: current)
        } else {
            task = nil
        }
        if var package = task {
            do { try ManualEdit.excludeUnchanged(from: &package, in: current) }
            catch { package.issues.append(error.localizedDescription) }
            task = package
        }
        return BrowserPage(folders: folders, project: project, task: task, issues: issues)
    }

    private static func kind(of directory: URL) -> BrowserFolder.Kind {
        if exists(directory.appendingPathComponent("manifest.json")) { return .task }
        if exists(directory.appendingPathComponent("project.json")) { return .project }
        return isLegacy(directory) ? .task : .folder
    }

    private static func isLegacy(_ directory: URL) -> Bool {
        (try? itemType(directory.appendingPathComponent("deploy"))) == .typeDirectory &&
        (try? itemType(directory.appendingPathComponent("rollback"))) == .typeDirectory &&
        (try? itemType(directory.appendingPathComponent("README.md"))) == .typeRegular
    }

    private static func readManifest(in directory: URL) -> BrowserTask {
        do {
            let doc: Manifest = try decode(at: directory.appendingPathComponent("manifest.json"))
            var issues: [String] = []
            if doc.schemaVersion != 1 { issues.append("Неизвестная версия манифеста: \(doc.schemaVersion).") }
            if !["draft", "ready"].contains(doc.status) { issues.append("Неизвестный статус: \(doc.status).") }
            if doc.status == "ready" {
                if nonempty(doc.summary) == nil { issues.append("Добавьте описание правки.") }
                if doc.files.isEmpty { issues.append("В комплекте нет файлов.") }
            }

            var files: [BrowserTask.FileEntry] = []
            var seen = Set<String>()
            for file in doc.files {
                guard seen.insert(file.path).inserted else {
                    issues.append("Повторяющийся путь: \(file.path).")
                    continue
                }
                files.append(file)
                do {
                    let components = try relativeComponents(file.path)
                    switch file.operation {
                    case "create", "modify", "delete":
                        if file.operation != "delete" {
                            try requireRegular(under: directory, components: ["patch"] + components)
                        }
                        if file.operation != "create" {
                            try requireRegular(under: directory, components: ["source"] + components)
                        }
                    default:
                        throw Problem("Неизвестная операция «\(file.operation)».")
                    }
                } catch {
                    issues.append("\(file.path): \(error.localizedDescription)")
                }
            }
            return BrowserTask(summary: nonempty(doc.summary) ?? directory.lastPathComponent,
                               status: doc.status, files: files, testing: (doc.testing ?? []).compactMap(nonempty),
                               issues: issues, legacy: false, readme: nil)
        } catch {
            return BrowserTask(summary: directory.lastPathComponent, status: "invalid", files: [], testing: [],
                               issues: ["manifest.json: \(error.localizedDescription)"], legacy: false, readme: nil)
        }
    }

    private static func readLegacy(in directory: URL) -> BrowserTask {
        var files: [BrowserTask.FileEntry] = []
        var issues: [String] = []
        var readme: String?
        do {
            let data = try readSmallFile(directory.appendingPathComponent("README.md"))
            guard let text = String(data: data, encoding: .utf8) else { throw Problem("Нужна кодировка UTF-8.") }
            readme = text
        } catch {
            issues.append("README.md: \(error.localizedDescription)")
        }
        // Inspect this bundle only when its card is opened. Never follow directory links.
        let deploy = directory.appendingPathComponent("deploy")
        var pending = [(url: deploy, components: [String]())]
        while let parent = pending.popLast() {
            do {
                for url in try fm.contentsOfDirectory(at: parent.url, includingPropertiesForKeys: nil) {
                    let parts = parent.components + [url.lastPathComponent]
                    let path = parts.joined(separator: "/")
                    switch try itemType(url) {
                    case .typeDirectory: pending.append((url: url, components: parts))
                    case .typeRegular:
                        let oldFile = try bundleFileType(under: directory, components: ["rollback"] + parts)
                        if let oldFile, oldFile != .typeRegular {
                            issues.append("rollback/\(path) не является обычным файлом.")
                        }
                        files.append(.init(path: path, operation: oldFile == nil ? "create" : "modify"))
                    default: issues.append("Пропущен особый файл или ссылка: deploy/\(path).")
                    }
                }
            } catch {
                issues.append("\(parent.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let title = readme?.components(separatedBy: .newlines).first(where: { $0.hasPrefix("# ") })
            .map { String($0.dropFirst(2)) }
        return BrowserTask(summary: nonempty(title) ?? directory.lastPathComponent, status: "legacy",
                           files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                           testing: [], issues: issues, legacy: true, readme: readme)
    }

    private static func itemType(_ url: URL) throws -> FileAttributeType {
        guard let type = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType else {
            throw Problem("Не удалось определить тип файла.")
        }
        return type
    }

    private static func exists(_ url: URL) -> Bool {
        (try? itemType(url)) != nil
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let result = value?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty else { return nil }
        return result
    }

    static func relativeComponents(_ path: String) throws -> [String] {
        let parts = path.components(separatedBy: "/")
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !path.hasPrefix("~"), !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Problem("Нужен относительный путь внутри комплекта.")
        }
        return parts
    }

    static func bundleFileType(under base: URL, components: [String]) throws -> FileAttributeType? {
        var url = base
        for (index, name) in components.enumerated() {
            url.appendPathComponent(name)
            let type: FileAttributeType
            do { type = try itemType(url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return nil
            }
            if index == components.count - 1 { return type }
            guard type == .typeDirectory else { throw Problem("Недопустимая папка или ссылка: \(name).") }
        }
        return nil
    }

    static func requireRegular(under directory: URL, components: [String]) throws {
        guard try bundleFileType(under: directory, components: components) == .typeRegular else {
            throw Problem("Проверьте \(components.joined(separator: "/")) — требуется обычный файл.")
        }
    }

    private static func decode<T: Decodable>(at url: URL) throws -> T {
        let bytes = try readSmallFile(url)
        return try JSONDecoder().decode(T.self, from: bytes)
    }

    static func readSmallFile(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Problem("Не удалось открыть файл: \(String(cString: strerror(errno))).") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Problem("Требуется обычный файл.")
        }
        let limit = 1024 * 1024
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw Problem("Файл больше 1 МБ.") }
        return bytes
    }
}
