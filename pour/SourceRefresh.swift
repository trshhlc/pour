import Foundation

nonisolated enum SourceRefresh {
    struct Change: Sendable {
        let path: String
        let sourceFolder: URL
        let patchFolder: URL
        let base: URL
        let local: URL
        let server: URL
        let baseHash: String
        let localHash: String
        var merged: URL
        var conflict: Bool
    }

    static func prepare(task: URL, package: BrowserTask, in staging: URL, paths: [String],
                        hashes: [String: String]) throws -> [Change] {
        let source = task.appendingPathComponent(package.legacy ? "rollback" : "source")
        let patch = task.appendingPathComponent(package.legacy ? "deploy" : "patch")
        var changes: [Change] = []
        for path in paths {
            try Task.checkCancellation()
            guard let remoteHash = hashes[path] else {
                throw FormError("Файл «\(path)» удалён на сервере. Проверь, нужно ли создать его заново.")
            }
            let baseFolder = staging.appendingPathComponent("base")
            let localFolder = staging.appendingPathComponent("local")
            let baseHash = try DeploymentService.copyFile(from: source, relative: path, to: baseFolder)
            if baseHash == remoteHash { continue }
            let localHash = try DeploymentService.copyFile(from: patch, relative: path, to: localFolder)
            let base = baseFolder.appendingPathComponent(path)
            let local = localFolder.appendingPathComponent(path)
            let server = staging.appendingPathComponent("server").appendingPathComponent(path)
            var change = Change(path: path, sourceFolder: source, patchFolder: patch, base: base, local: local,
                                server: server, baseHash: baseHash, localHash: localHash, merged: server, conflict: false)
            if localHash != baseHash && localHash != remoteHash {
                for version in [local, base, server] {
                    let data = try Data(contentsOf: version, options: .mappedIfSafe)
                    guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
                        throw FormError("«\(path)» изменён с обеих сторон. Автоматическое объединение доступно для текста UTF-8.")
                    }
                }
                change.merged = staging.appendingPathComponent(UUID().uuidString)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/diff3")
                process.arguments = ["-m", "-L", "POUR_TASK", "-L", "POUR_BASE", "-L", "POUR_SERVER", local.path, base.path, server.path]
                try Data().write(to: change.merged)
                let output = try FileHandle(forWritingTo: change.merged)
                defer { try? output.close() }
                process.standardOutput = output
                try process.run()
                process.waitUntilExit()
                guard process.terminationReason == .exit, [0, 1].contains(process.terminationStatus) else {
                    throw FormError("Не удалось объединить версии «\(path)».")
                }
                change.conflict = process.terminationStatus == 1
            }
            changes.append(change)
        }
        return changes
    }

    static func apply(_ changes: [Change], log: @Sendable (String) -> Void = { _ in }) throws {
        func validate(_ change: Change) throws {
            guard try DeploymentService.copyFile(from: change.sourceFolder, relative: change.path, to: nil) == change.baseHash,
                  try DeploymentService.copyFile(from: change.patchFolder, relative: change.path, to: nil) == change.localHash else {
                throw FormError("«\(change.path)» изменился в редакторе. Повтори обновление исходников.")
            }
        }
        for change in changes {
            guard !change.conflict else { throw FormError("Разреши конфликт в «\(change.path)».") }
            try validate(change)
        }
        for change in changes {
            try Task.checkCancellation()
            try validate(change)
            let patch = change.patchFolder.appendingPathComponent(change.path)
            let source = change.sourceFolder.appendingPathComponent(change.path)
            // Write the merged file first. A retry can still use the older base if updating it fails.
            if !FileManager.default.contentsEqual(atPath: patch.path, andPath: change.merged.path) {
                try replace(patch, with: change.merged)
            }
            try replace(source, with: change.server)
            log("Обновлён исходник: " + change.path)
        }
    }

    private static func replace(_ destination: URL, with version: URL) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".pour-refresh-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: version, to: staging)
        if let mode = try fm.attributesOfItem(atPath: destination.path)[.posixPermissions] {
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: staging.path)
        }
        _ = try fm.replaceItemAt(destination, withItemAt: staging)
    }
}
