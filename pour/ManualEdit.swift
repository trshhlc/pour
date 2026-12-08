import Foundation

nonisolated enum ManualEdit {
    private static let fm = FileManager.default
    private static let registry = ".pour-manual.json"

    private static func tracked(in task: URL) throws -> Set<String> {
        guard try ProjectBrowser.bundleFileType(under: task, components: [registry]) != nil else { return [] }
        return try JSONDecoder().decode(Set<String>.self, from: ProjectBrowser.readSmallFile(task.appendingPathComponent(registry)))
    }

    static func excludeUnchanged(from task: inout BrowserTask, in directory: URL) throws {
        let paths = try tracked(in: directory)
        for entry in task.files where entry.operation == "modify" && paths.contains(entry.path) {
            let parts = try ProjectBrowser.relativeComponents(entry.path)
            let before = task.legacy ? "rollback" : "source"
            let after = task.legacy ? "deploy" : "patch"
            try ProjectBrowser.requireRegular(under: directory, components: [before] + parts)
            try ProjectBrowser.requireRegular(under: directory, components: [after] + parts)
            if fm.contentsEqual(atPath: directory.appendingPathComponent(before + "/" + entry.path).path,
                                andPath: directory.appendingPathComponent(after + "/" + entry.path).path) {
                task.unchanged.insert(entry.path)
            }
        }
        let excluded = task.unchanged
        task.files.removeAll { excluded.contains($0.path) }
        task.manualChangesOnly = !task.files.isEmpty && task.files.allSatisfy { $0.operation == "modify" && paths.contains($0.path) }
    }

    static func prepare(path: String, project: URL, task: URL, downloadedRoot: URL? = nil) throws -> URL {
        guard let package = try ProjectBrowser.load(root: project, directory: task).task,
              package.status != "invalid" else { throw FormError("Не удалось прочитать задачу.") }
        let parts = try ProjectBrowser.relativeComponents(path)
        let source = package.legacy ? "rollback" : "source"
        let patch = package.legacy ? "deploy" : "patch"
        let output = task.appendingPathComponent(patch + "/" + path)
        let entry = package.files.first { $0.path == path }
        guard entry?.operation != "delete" else { throw FormError("В задаче этот файл помечен на удаление.") }
        if entry != nil || package.unchanged.contains(path) {
            try ProjectBrowser.requireRegular(under: task, components: [patch] + parts)
        } else {
            let base = downloadedRoot ?? project
            let snapshotParts = downloadedRoot == nil ? ["project"] + parts : parts
            try ProjectBrowser.requireRegular(under: base, components: snapshotParts)
            let original = task.appendingPathComponent(source + "/" + path)
            for folder in [source, patch] {
                let type = try ProjectBrowser.bundleFileType(under: task, components: [folder] + parts)
                guard type == nil || type == .typeRegular else { throw FormError("Недопустимый файл в комплекте.") }
                try fm.createDirectory(at: task.appendingPathComponent(folder + "/" + path).deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
            }
            if !fm.fileExists(atPath: original.path) {
                try fm.copyItem(at: base.appendingPathComponent(snapshotParts.joined(separator: "/")), to: original)
            }
            if !fm.fileExists(atPath: output.path) { try fm.copyItem(at: original, to: output) }
        }

        if entry?.operation != "create" {
            var paths = try tracked(in: task)
            if paths.insert(path).inserted {
                try JSONEncoder().encode(paths.sorted()).write(to: task.appendingPathComponent(registry), options: .atomic)
            }
        }
        if !package.legacy && entry == nil && !package.unchanged.contains(path) {
            try updateManifest(in: task) { manifest in
                guard var files = manifest["files"] as? [[String: Any]] else { throw FormError("Некорректный список файлов.") }
                if !files.contains(where: { $0["path"] as? String == path }) {
                    files.append(["path": path, "operation": "modify"])
                    manifest["files"] = files
                }
            }
        }
        return output
    }

    static func saveTesting(in task: URL, testing: String) throws {
        try updateManifest(in: task) { manifest in
            manifest["testing"] = testing.components(separatedBy: .newlines).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
    }

    private static func updateManifest(in task: URL, edit: (inout [String: Any]) throws -> Void) throws {
        let url = task.appendingPathComponent("manifest.json")
        let original = try ProjectBrowser.readSmallFile(url)
        guard var doc = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              doc["schemaVersion"] as? Int == 1 else { throw FormError("Неизвестный формат задачи.") }
        try edit(&doc)
        let updated = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard try ProjectBrowser.readSmallFile(url) == original else { throw FormError("Манифест изменился. Повтори действие.") }
        try updated.write(to: url, options: .atomic)
    }
}
