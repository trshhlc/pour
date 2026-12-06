import Foundation
import CryptoKit
import Darwin

nonisolated struct DeploymentRecord: Codable, Sendable, Identifiable {
    struct FileEntry: Codable, Sendable {
        let path: String
        let operation: String
        let beforeHash: String?
        let afterHash: String?
    }

    let id: String
    let taskPath: String
    let projectPath: String
    let connectionKey: String
    var projectID: String? = nil
    var taskRelativePath: String? = nil
    var summary: String? = nil
    var previousDeploymentID: String? = nil
    var backupRemovedAt: Date? = nil
    let createdAt: Date
    var state: String
    var mutationsStarted = false
    var finishedAt: Date?
    var files: [FileEntry]
    var messages: [String]
    var error: String?
}

nonisolated struct DeploymentHistoryEntry: Identifiable, Sendable {
    let id: String
    let summary: String
    let createdAt: Date
    let finishedAt: Date?
    let state: String
    let fileCount: Int
    let hasBackup: Bool
    let backupRemovedAt: Date?
    let isNextRestore: Bool
    let error: String?
}

nonisolated struct DeploymentRestoreTarget: Sendable {
    let deploymentID: String
    let summary: String
    let createdAt: Date
    let fileCount: Int
    let beforeDescription: String
    let previousDeployment: DeploymentHistoryEntry?
}

nonisolated struct DeploymentHistory: Sendable {
    let entries: [DeploymentHistoryEntry]
    let backupCount: Int
    let activeIDs: [String]
    var availableRestoreCount: Int { activeIDs.count }
    let nextRestore: DeploymentRestoreTarget?

    var usedBackupIDs: Set<String> {
        Set(entries.filter { $0.state == "restored" && $0.hasBackup }.map(\.id))
    }
}

nonisolated enum TaskDeploymentState: String, Sendable, Equatable {
    case draft
    case ready
    case deployed
    case changed
    case invalid
    case recoveryRequired
}

nonisolated struct TaskDeploymentStatus: Sendable, Equatable {
    let state: TaskDeploymentState
    let issues: [String]
    let deploymentID: String?

    var title: String {
        switch state {
        case .draft: return "Черновик"
        case .ready: return "Готово к деплою"
        case .deployed: return "Все правки залиты"
        case .changed: return "Есть незалитые изменения"
        case .invalid: return "Проверь комплект"
        case .recoveryRequired: return "Требуется восстановление"
        }
    }
}

nonisolated struct LegacyHistorySelectionRequired: LocalizedError, Sendable {
    let projectPaths: [String]
    var errorDescription: String? { "Выбери прежнее расположение проекта для восстановления истории." }
}

nonisolated enum DeploymentService {
    private static var fm: FileManager { .default }

    static func deploy(taskURL: URL, projectURL: URL, connection: SSHConnection, confirmedFiles: [BrowserTask.FileEntry],
                       log: @escaping @Sendable (String) -> Void) async throws -> DeploymentRecord {
        _ = try connection.validated()
        let projectLock = try acquireProjectLock(projectURL)
        defer { releaseLock(projectLock) }
        let lock = try acquireLock(connection)
        defer { releaseLock(lock) }
        let page = try ProjectBrowser.load(root: projectURL, directory: taskURL)
        guard let task = page.task, task.issues.isEmpty,
              task.legacy || task.status == "ready", !task.files.isEmpty else {
            throw Failure("Комплект ещё не готов к установке. Проверь описание и файлы.")
        }
        guard task.files.sorted(by: { $0.path < $1.path }) == confirmedFiles.sorted(by: { $0.path < $1.path }) else {
            throw Failure("Список файлов изменился. Проверь комплект и подтверди деплой ещё раз.")
        }
        let paths = task.files.map(\.path)
        try validatePaths(paths)
        let history = try records(taskURL: taskURL, projectURL: projectURL, connection: connection)
        if history.contains(where: { restorable($0) && $0.state != "deployed" }) {
            throw Failure("Предыдущая операция этой задачи прервана. Сначала выполни восстановление.")
        }
        let previous = history.first(where: { $0.state == "deployed" })
        var record = DeploymentRecord(id: UUID().uuidString, taskPath: taskURL.standardizedFileURL.path,
                                      projectPath: projectURL.standardizedFileURL.path,
                                      connectionKey: key(connection), createdAt: Date(), state: "preparing",
                                      files: [], messages: [])
        record.summary = task.summary
        record.projectID = try projectIdentity(in: projectURL, create: true)?.id
        record.taskRelativePath = try relativeTaskPath(taskURL: taskURL, projectURL: projectURL)
        let directory = try recordDirectory(record.id)
        let patch = directory.appendingPathComponent("patch", isDirectory: true)
        let backup = directory.appendingPathComponent("backup", isDirectory: true)
        try fm.createDirectory(at: patch, withIntermediateDirectories: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try save(record)
        do {
            note("Проверяю комплект и сохраняю его копию.", record: &record, log: log)
            var expected: [String: String] = [:]
            var prepared: [String: String] = [:]
            for file in task.files {
                try Task.checkCancellation()
                if file.operation != "create" {
                    expected[file.path] = try copyFile(from: taskURL.appendingPathComponent(task.legacy ? "rollback" : "source"),
                                                       relative: file.path, to: nil)
                }
                if file.operation != "delete" {
                    prepared[file.path] = try copyFile(from: taskURL.appendingPathComponent(task.legacy ? "deploy" : "patch"),
                                                       relative: file.path, to: patch)
                }
            }
            note("Скачиваю актуальные версии для восстановления.", record: &record, log: log)
            let before = try await snapshot(connection: connection, paths: paths, into: backup, log: log)
            for file in task.files {
                let current = before[file.path]
                let last = previous?.files.first(where: { $0.path == file.path })
                let matchesPrevious = previous != nil && last != nil && current == last?.afterHash
                guard current == expected[file.path] || matchesPrevious else {
                    let action = file.operation == "modify" && current != nil
                        ? "Нажми «Обновить исходники» в карточке задачи."
                        : "Сверь наличие файла на сервере и операцию в комплекте."
                    throw Failure("Файл «\(file.path)» на сервере отличается от исходной версии. " + action)
                }
                if current != nil && file.operation != "delete" {
                    let mode = try fm.attributesOfItem(atPath: backup.appendingPathComponent(file.path).path)[.posixPermissions]
                    if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: patch.appendingPathComponent(file.path).path) }
                }
                record.files.append(.init(path: file.path, operation: file.operation,
                                          beforeHash: current, afterHash: prepared[file.path]))
            }
            if let previous, record.files.allSatisfy({ file in
                previous.files.contains { $0.path == file.path && $0.afterHash == file.beforeHash }
            }) {
                record.previousDeploymentID = previous.id
            }
            try save(record)
            let recheck = directory.appendingPathComponent("recheck", isDirectory: true)
            note("Проверяю файлы перед деплоем.", record: &record, log: log)
            let stillCurrent = try await verifyFiles(connection: connection, paths: paths, fallback: recheck, log: log)
            guard before == stillCurrent else { throw Failure("Файлы на сервере изменились во время проверки. Повтори установку после сверки.") }
            try Task.checkCancellation()
            record.state = "deploying"
            record.mutationsStarted = true
            note("Устанавливаю правки.", record: &record, log: log)
            try save(record)
            let uploads = record.files.filter { $0.afterHash != nil }.map(\.path)
            if !uploads.isEmpty {
                try await measured("Загрузка правок", log: log) {
                    try await RemoteTransport.upload(connection: connection, local: patch,
                                                     remotePath: connection.remoteRoot, files: uploads, log: log)
                }
            }
            let deletions = record.files.filter { $0.afterHash == nil }.map(\.path)
            if !deletions.isEmpty { try await remove(connection: connection, paths: deletions, log: log) }
            let verify = directory.appendingPathComponent("verification", isDirectory: true)
            note("Проверяю файлы после деплоя.", record: &record, log: log)
            let actual = try await verifyFiles(connection: connection, paths: paths, fallback: verify, log: log)
            guard record.files.allSatisfy({ actual[$0.path] == $0.afterHash }) else {
                throw Failure("Передача завершилась, но проверка содержимого не совпала. Доступно восстановление из сохранённой копии.")
            }
            record.state = "deployed"
            record.finishedAt = Date()
            note("Деплой завершён. Файлы на сервере проверены.", record: &record, log: log)
            try save(record)
            return record
        } catch {
            record.state = "failed"
            record.error = error.localizedDescription
            record.finishedAt = Date()
            try? save(record)
            throw error
        }
    }

    static func restore(taskURL: URL, projectURL: URL, connection: SSHConnection,
                        confirmedIDs: [String],
                        log: @escaping @Sendable (String) -> Void) async throws {
        _ = try connection.validated()
        let projectLock = try acquireProjectLock(projectURL)
        defer { releaseLock(projectLock) }
        let lock = try acquireLock(connection)
        defer { releaseLock(lock) }
        let active = try records(taskURL: taskURL, projectURL: projectURL, connection: connection, forRestore: true).filter(restorable)
        let plan = active.prefix(confirmedIDs.count)
        guard !plan.isEmpty, plan.map(\.id) == confirmedIDs else {
            throw Failure("История установок изменилась. Проверь шаги восстановления ещё раз.")
        }
        for (index, record) in plan.enumerated() {
            try Task.checkCancellation()
            log("Шаг восстановления \(index + 1) из \(plan.count) · " + PourDate.full(record.createdAt))
            try await restoreRecord(record, connection: connection, log: log)
        }
    }

    private static func restoreRecord(_ saved: DeploymentRecord, connection: SSHConnection,
                                      log: @escaping @Sendable (String) -> Void) async throws {
        var record = saved
        try validatePaths(record.files.map(\.path))
        let directory = try recordDirectory(record.id)
        let backup = directory.appendingPathComponent("backup", isDirectory: true)
        do {
            note("Проверяю локальную резервную копию.", record: &record, log: log)
            let localCheck = ContinuousClock.now
            for file in record.files where file.beforeHash != nil {
                guard try copyFile(from: backup, relative: file.path, to: nil) == file.beforeHash else {
                    throw Failure("Резервная копия «\(file.path)» повреждена. Восстановление остановлено.")
                }
            }
            log("Тайминг · Проверка локальной копии: " + elapsed(since: localCheck))
            let check = directory.appendingPathComponent("restore-check-" + UUID().uuidString, isDirectory: true)
            note("Проверяю сервер перед восстановлением.", record: &record, log: log)
            let actual = try await verifyFiles(connection: connection, paths: record.files.map(\.path), fallback: check, log: log)
            for file in record.files {
                guard actual[file.path] == file.afterHash || actual[file.path] == file.beforeHash else {
                    throw Failure("Файл «\(file.path)» изменён после установки. Восстановление остановлено, чтобы сохранить последующие правки.")
                }
            }
            record.state = "restoring"
            record.error = nil
            try save(record)
            note("Восстанавливаю версии, сохранённые перед деплоем.", record: &record, log: log)
            let existing = record.files.filter { $0.beforeHash != nil }.map(\.path)
            if !existing.isEmpty {
                try await measured("Загрузка резервной копии", log: log) {
                    try await RemoteTransport.upload(connection: connection, local: backup,
                                                     remotePath: connection.remoteRoot, files: existing, log: log)
                }
            }
            let created = record.files.filter { $0.beforeHash == nil }.map(\.path)
            if !created.isEmpty { try await remove(connection: connection, paths: created, log: log) }
            let verify = directory.appendingPathComponent("restore-verification-" + UUID().uuidString, isDirectory: true)
            note("Проверяю файлы после восстановления.", record: &record, log: log)
            let restored = try await verifyFiles(connection: connection, paths: record.files.map(\.path), fallback: verify, log: log)
            guard record.files.allSatisfy({ restored[$0.path] == $0.beforeHash }) else {
                throw Failure("Проверка восстановления не совпала. Копия сохранена, операцию можно повторить.")
            }
            record.state = "restored"
            record.finishedAt = Date()
            note("Восстановление завершено. Исходные версии проверены.", record: &record, log: log)
            try save(record)
        } catch {
            record.state = "restoreFailed"
            record.error = error.localizedDescription
            try? save(record)
            throw error
        }
    }

    static func history(taskURL: URL, projectURL: URL, connection: SSHConnection) throws -> DeploymentHistory {
        _ = try connection.validated()
        let matching = try readOnlyRecords(taskURL: taskURL, projectURL: projectURL, connection: connection)
        let next = matching.first(where: restorable)
        let entries = matching.map { record in
            let savedSummary = record.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            return DeploymentHistoryEntry(id: record.id,
                                          summary: savedSummary.flatMap { $0.isEmpty ? nil : $0 } ?? taskURL.lastPathComponent,
                                          createdAt: record.createdAt, finishedAt: record.finishedAt,
                                          state: record.state, fileCount: record.files.count,
                                          hasBackup: record.mutationsStarted && record.backupRemovedAt == nil,
                                          backupRemovedAt: record.backupRemovedAt,
                                          isNextRestore: record.id == next?.id, error: record.error)
        }
        var nextRestore: DeploymentRestoreTarget?
        if let next, let entry = entries.first(where: { $0.id == next.id }) {
            nextRestore = DeploymentRestoreTarget(deploymentID: entry.id, summary: entry.summary,
                                                  createdAt: entry.createdAt, fileCount: entry.fileCount,
                                                  beforeDescription: "Файлы задачи непосредственно перед этой загрузкой.",
                                                  previousDeployment: entries.first { $0.id == next.previousDeploymentID })
        }
        return DeploymentHistory(entries: entries,
                                 backupCount: entries.filter(\.hasBackup).count,
                                 activeIDs: matching.filter(restorable).map(\.id),
                                 nextRestore: nextRestore)
    }

    static func removeUsedBackups(taskURL: URL, projectURL: URL, connection: SSHConnection,
                                  confirmedIDs: Set<String>) throws -> Int {
        _ = try connection.validated()
        let projectLock = try acquireProjectLock(projectURL)
        defer { releaseLock(projectLock) }
        let lock = try acquireLock(connection)
        defer { releaseLock(lock) }

        let history = try readOnlyRecords(taskURL: taskURL, projectURL: projectURL, connection: connection)
        var removed = 0
        for var record in history where confirmedIDs.contains(record.id) && record.state == "restored"
            && record.mutationsStarted && record.backupRemovedAt == nil {
            try Task.checkCancellation()
            let directory = try recordDirectory(record.id)
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw Failure("Не удалось открыть папку использованной копии.")
            }
            let contents = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for item in contents where isBackupArtifact(item.lastPathComponent) {
                try fm.removeItem(at: item)
            }
            // Write the marker only after deletion so an interrupted cleanup can be retried.
            record.backupRemovedAt = Date()
            try save(record)
            removed += 1
        }
        return removed
    }

    private static func isBackupArtifact(_ name: String) -> Bool {
        if ["backup", "patch", "recheck", "verification"].contains(name) { return true }
        for prefix in ["restore-check-", "restore-verification-"] where name.hasPrefix(prefix) {
            return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        }
        return false
    }

    static func taskStatus(taskURL: URL, projectURL: URL, connection: SSHConnection) throws -> TaskDeploymentStatus {
        _ = try connection.validated()
        let history = try readOnlyRecords(taskURL: taskURL, projectURL: projectURL, connection: connection)
        return try taskStatus(taskURL: taskURL, projectURL: projectURL, history: history)
    }

    static func deployedTaskStates(in folders: [BrowserFolder], projectURL: URL) throws -> [URL: TaskDeploymentState] {
        let connection = try ProjectConfiguration.read(in: projectURL).connection()
        let history = try readOnlyProjectHistory(projectURL: projectURL, connection: connection)
        var deployed: [URL: TaskDeploymentState] = [:]
        for folder in folders where folder.kind == .task {
            try Task.checkCancellation()
            let relative = try relativeTaskPath(taskURL: folder.url, projectURL: projectURL)
            guard let records = history[relative],
                  records.contains(where: { $0.state == "deployed" && $0.mutationsStarted }) else { continue }
            let state = try taskStatus(taskURL: folder.url, projectURL: projectURL, history: records).state
            if state == .deployed || state == .changed {
                deployed[folder.url] = state
            }
        }
        return deployed
    }

    private static func taskStatus(taskURL: URL, projectURL: URL, history: [DeploymentRecord]) throws -> TaskDeploymentStatus {
        if let interrupted = history.first(where: { restorable($0) && $0.state != "deployed" }) {
            return TaskDeploymentStatus(state: .recoveryRequired,
                                        issues: [interrupted.error ?? "Предыдущая операция не завершена. Сначала восстанови её файлы."],
                                        deploymentID: interrupted.id)
        }
        let active = history.first { $0.state == "deployed" && $0.mutationsStarted }
        let task: BrowserTask
        do {
            guard let current = try ProjectBrowser.load(root: projectURL, directory: taskURL).task else {
                return payloadProblem(["Не найдено описание комплекта правок."], active: active)
            }
            task = current
        } catch { return payloadProblem([error.localizedDescription], active: active) }

        let expected = Set(task.files.filter { $0.operation != "delete" }.map(\.path))
        var issues = task.issues
        let actual: Set<String>
        do {
            let audit = try payloadFiles(in: taskURL.appendingPathComponent(task.legacy ? "deploy" : "patch"), expected: expected)
            actual = audit.paths.subtracting(task.unchanged)
            issues.append(contentsOf: audit.issues)
        } catch {
            if error is CancellationError { throw error }
            return payloadProblem(issues + [error.localizedDescription], active: active)
        }
        for path in actual.subtracting(expected).sorted() {
            issues.append("Файл «\(path)» ещё не указан в manifest.json.")
        }
        for path in expected.subtracting(actual).sorted() {
            issues.append("В комплекте отсутствует файл «\(path)».")
        }
        guard issues.isEmpty else { return payloadProblem(issues, active: active) }
        guard !task.files.isEmpty else {
            return TaskDeploymentStatus(state: active == nil ? .draft : .changed, issues: [], deploymentID: active?.id)
        }

        var currentPayload: [String: PayloadFile] = [:]
        do {
            try validatePaths(task.files.map(\.path))
            for file in task.files {
                try Task.checkCancellation()
                guard ["create", "modify", "delete"].contains(file.operation) else {
                    throw Failure("Неизвестная операция для «\(file.path)».")
                }
                let hash = file.operation == "delete" ? nil : try copyFile(
                    from: taskURL.appendingPathComponent(task.legacy ? "deploy" : "patch"), relative: file.path, to: nil)
                currentPayload[file.path] = PayloadFile(operation: file.operation, afterHash: hash)
            }
        } catch {
            if error is CancellationError { throw error }
            return payloadProblem([error.localizedDescription], active: active)
        }
        guard let active else {
            return TaskDeploymentStatus(state: task.legacy || task.status == "ready" ? .ready : .draft,
                                        issues: [], deploymentID: nil)
        }
        var deployedPayload: [String: PayloadFile] = [:]
        for file in active.files {
            guard deployedPayload[file.path] == nil else {
                return payloadProblem(["В записи установки повторяется путь «\(file.path)»."], active: active)
            }
            deployedPayload[file.path] = PayloadFile(operation: file.operation, afterHash: file.afterHash)
        }
        return TaskDeploymentStatus(state: currentPayload == deployedPayload ? .deployed : .changed,
                                    issues: [], deploymentID: active.id)
    }

    static func prepareHistory(taskURL: URL, projectURL: URL, connection: SSHConnection,
                               forRestore: Bool = false) throws {
        _ = try connection.validated()
        let projectLock = try acquireProjectLock(projectURL)
        defer { releaseLock(projectLock) }
        let lock = try acquireLock(connection)
        defer { releaseLock(lock) }
        _ = try records(taskURL: taskURL, projectURL: projectURL, connection: connection, forRestore: forRestore)
    }

    static func adoptLegacyHistory(fromProjectPath oldProjectPath: String, taskURL: URL,
                                   projectURL: URL, connection: SSHConnection) throws {
        _ = try connection.validated()
        let projectLock = try acquireProjectLock(projectURL)
        defer { releaseLock(projectLock) }
        let lock = try acquireLock(connection)
        defer { releaseLock(lock) }
        let relative = try relativeTaskPath(taskURL: taskURL, projectURL: projectURL)
        var history = try loadRecords(createStore: true)
        let candidates = anonymousLegacyProjectPaths(in: history, taskRelativePath: relative,
                                                     projectURL: projectURL, connectionKey: key(connection))
        guard candidates.contains(oldProjectPath) else {
            throw Failure("Эта история больше не подходит выбранному проекту. Обнови список и повтори выбор.")
        }
        guard let identity = try projectIdentity(in: projectURL, create: true,
                                                  pendingLegacyPaths: [oldProjectPath]) else {
            throw Failure("Не удалось сохранить идентификатор проекта.")
        }
        try migrate(&history, fromProjectPaths: Set(identity.pendingLegacyPaths), toProjectID: identity.id)
        try finishMigration(in: projectURL, identity: identity)
    }

    static func canRestore(taskURL: URL, projectURL: URL) -> Bool {
        do {
            let relative = try relativeTaskPath(taskURL: taskURL, projectURL: projectURL)
            let identity = try projectIdentity(in: projectURL, create: false)
            let history = try loadRecords(createStore: false)
            let connection = try? ProjectConfiguration.read(in: projectURL).connection()
            let target = connection.map(key)
            let currentPath = projectURL.standardizedFileURL.path
            let boundPaths = Set(history.filter { identity != nil && $0.projectID == identity?.id }.map(\.projectPath))
                .union(identity?.pendingLegacyPaths ?? [])
            let current = history.filter { record in
                guard target == nil || record.connectionKey == target else { return false }
                if let identity, record.projectID == identity.id {
                    return record.taskRelativePath == relative
                }
                return record.projectID == nil && legacyRelativePath(record) == relative
                    && (record.projectPath == currentPath || boundPaths.contains(record.projectPath))
            }
            if current.contains(where: restorable) { return true }
            guard let target else { return false }
            let candidates: Set<String>
            if identity != nil {
                candidates = Set(anonymousLegacyProjectPaths(in: history, taskRelativePath: relative,
                                                             projectURL: projectURL, connectionKey: target))
            } else {
                candidates = Set(legacyProjectPaths(in: history, taskRelativePath: relative,
                                                    projectURL: projectURL, projectID: nil, connectionKey: target))
            }
            return history.contains {
                restorable($0) && $0.projectID == nil && $0.connectionKey == target
                    && legacyRelativePath($0) == relative && candidates.contains($0.projectPath)
            }
        } catch { return false }
    }

    private static func newestFirst(_ lhs: DeploymentRecord, _ rhs: DeploymentRecord) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id > rhs.id
    }

    private static func restorable(_ record: DeploymentRecord) -> Bool {
        record.mutationsStarted && ["deploying", "deployed", "failed", "restoring", "restoreFailed"].contains(record.state)
    }

    static func snapshot(connection: SSHConnection, paths: [String], into folder: URL,
                                 log: @escaping @Sendable (String) -> Void) async throws -> [String: String] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let present = try await measured("Проверка путей перед скачиванием", log: log) {
            try await presence(connection: connection, paths: paths)
        }
        if !present.isEmpty {
            try await measured("Скачивание файлов (\(present.count))", log: log) {
                try await RemoteTransport.download(connection: connection, remotePath: connection.remoteRoot,
                                                   local: folder, excludes: [], files: present, log: log)
            }
        }
        let started = ContinuousClock.now
        var hashes: [String: String] = [:]
        for path in present { hashes[path] = try copyFile(from: folder, relative: path, to: nil) }
        log("Тайминг · Сверка содержимого скачанных файлов: " + elapsed(since: started))
        let finalPresence = try await measured("Проверка путей после скачивания", log: log) {
            try await presence(connection: connection, paths: paths)
        }
        guard present == finalPresence else { throw Failure("Состав файлов на сервере изменился во время скачивания.") }
        return hashes
    }

    private static func verifyFiles(connection: SSHConnection, paths: [String], fallback: URL,
                                    log: @escaping @Sendable (String) -> Void) async throws -> [String: String] {
        let output = try await measured("Контрольные суммы на сервере", log: log) {
            var script = rootCommand(connection)
            script += """
            if command -v sha256sum >/dev/null 2>&1; then
                hash_file() { sha256sum; }
            elif command -v shasum >/dev/null 2>&1; then
                hash_file() { shasum -a 256; }
            else
                printf '%s\\n' 'POUR_NO_SHA256'
                exit 0
            fi

            """
            for (index, path) in paths.enumerated() {
                try Task.checkCancellation()
                script += try inspect(path)
                let name = q("./" + path)
                script += """
                if [ -f \(name) ]; then
                    result=$(hash_file < \(name))
                    printf '%s\\n' "\(index):F:${result%% *}"
                elif [ ! -e \(name) ]; then
                    printf '%s\\n' '\(index):M'
                else
                    exit 43
                fi

                """
            }
            return try await RemoteTransport.execute(connection: connection, script: script)
        }
        if output == "POUR_NO_SHA256\n" {
            log("На сервере нет утилиты SHA-256. Проверяю через скачивание.")
            return try await snapshot(connection: connection, paths: paths, into: fallback, log: log)
        }
        let lines = output.split(separator: "\n")
        guard lines.count == paths.count else { throw Failure("Не удалось прочитать контрольные суммы файлов на сервере.") }
        var hashes: [String: String] = [:]
        for (index, line) in lines.enumerated() {
            if line == "\(index):M" { continue }
            let prefix = "\(index):F:"
            guard line.hasPrefix(prefix) else { throw Failure("Сервер вернул неожиданный ответ при проверке файлов.") }
            let hash = line.dropFirst(prefix.count)
            guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw Failure("Сервер вернул неверную контрольную сумму файла.")
            }
            hashes[paths[index]] = String(hash)
        }
        return hashes
    }

    private static func measured<T>(_ label: String, log: @Sendable (String) -> Void,
                                    operation: () async throws -> T) async rethrows -> T {
        let started = ContinuousClock.now
        defer { log("Тайминг · " + label + ": " + elapsed(since: started)) }
        return try await operation()
    }

    static func elapsed(since started: ContinuousClock.Instant) -> String {
        let duration = started.duration(to: .now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        return String(format: "%.2f с", seconds)
    }

    private static func presence(connection: SSHConnection, paths: [String]) async throws -> [String] {
        var script = rootCommand(connection)
        for (index, path) in paths.enumerated() {
            script += try inspect(path)
            script += "if [ -f \(q("./" + path)) ]; then printf '\(index):F\\n'; elif [ ! -e \(q("./" + path)) ]; then printf '\(index):M\\n'; else printf '%s\\n' 'Неподдерживаемый тип удалённого файла' >&2; exit 43; fi\n"
        }
        let output = try await RemoteTransport.execute(connection: connection, script: script)
        let lines = output.split(separator: "\n").map(String.init)
        guard lines.count == paths.count else { throw Failure("Не удалось прочитать список файлов на сервере.") }
        var present: [String] = []
        for (index, line) in lines.enumerated() {
            if line == "\(index):F" { present.append(paths[index]) }
            else if line != "\(index):M" { throw Failure("Сервер вернул неожиданный ответ при проверке файлов.") }
        }
        return present
    }

    private static func remove(connection: SSHConnection, paths: [String],
                               log: @escaping @Sendable (String) -> Void) async throws {
        var script = rootCommand(connection)
        for path in paths {
            script += try inspect(path)
            script += "if [ -f \(q("./" + path)) ]; then rm -f \(q("./" + path)); elif [ -e \(q("./" + path)) ]; then exit 43; fi\n"
        }
        let command = script
        _ = try await measured("Удаление файлов на сервере", log: log) {
            try await RemoteTransport.execute(connection: connection, script: command)
        }
        log("Адресные удаления завершены: \(paths.count).")
    }

    static func directoryListingScript(connection: SSHConnection, folder: String) throws -> String {
        var script = rootCommand(connection)
        if !folder.isEmpty {
            script += try inspect(folder)
            script += "cd " + q("./" + folder) + "\n"
        }
        return script + #"""
        [ -r . ] && [ -x . ] || exit 43
        for item in ./* ./.[!.]* ./..?*; do
            [ ! -L "$item" ] || continue
            if [ -d "$item" ]; then kind=d
            elif [ -f "$item" ]; then kind=f
            else continue
            fi
            printf '%s%s\0' "$kind" "${item#./}"
        done
        """#
    }

    static func downloadSelected(_ path: String, connection: SSHConnection, into folder: URL,
                                 log: @escaping @Sendable (String) -> Void) async throws {
        guard try await presence(connection: connection, paths: [path]) == [path] else {
            throw Failure("Файл на сервере больше недоступен.")
        }
        try await RemoteTransport.download(connection: connection, remotePath: connection.remoteRoot,
                                           local: folder, files: [path], log: log)
        try ProjectBrowser.requireRegular(under: folder, components: ProjectBrowser.relativeComponents(path))
    }

    private static func rootCommand(_ connection: SSHConnection) -> String {
        let root = connection.remoteRoot.hasPrefix("/") ? connection.remoteRoot : "./" + connection.remoteRoot
        return "set -eu\ncd \(q(root))\n"
    }

    private static func inspect(_ path: String) throws -> String {
        try validatePaths([path])
        let components = path.split(separator: "/").map(String.init)
        var prefix = "."
        var script = ""
        for (index, part) in components.enumerated() {
            prefix += "/" + part
            script += "if [ -L \(q(prefix)) ]; then printf '%s\\n' 'Символическая ссылка в удалённом пути' >&2; exit 42; fi\n"
            if index < components.count - 1 {
                script += "if [ -e \(q(prefix)) ] && [ ! -d \(q(prefix)) ]; then printf '%s\\n' 'Недопустимая удалённая папка' >&2; exit 42; fi\n"
            }
        }
        return script
    }

    private static func validatePaths(_ paths: [String]) throws {
        var seen = Set<String>()
        for path in paths {
            let parts = path.components(separatedBy: "/")
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  !path.hasPrefix("~"), !path.contains("\\"),
                  path.rangeOfCharacter(from: .controlCharacters) == nil,
                  seen.insert(path).inserted else { throw Failure("Недопустимый или повторяющийся путь в комплекте.") }
        }
        let sorted = paths.sorted()
        for pair in zip(sorted, sorted.dropFirst()) where pair.1.hasPrefix(pair.0 + "/") {
            throw Failure("Один путь комплекта одновременно используется как файл и папка.")
        }
    }

    // Walk with openat + O_NOFOLLOW so a changed link cannot redirect a copy outside its package.
    @discardableResult
    static func copyFile(from base: URL, relative path: String, to destination: URL?) throws -> String {
        try validatePaths([path])
        var directoryFD = Darwin.open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw Failure("Не удалось открыть папку \(base.lastPathComponent).") }
        defer { Darwin.close(directoryFD) }
        let parts = path.split(separator: "/").map(String.init)
        for part in parts.dropLast() {
            let next = openat(directoryFD, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Failure("Проверь папки в пути «\(path)».") }
            Darwin.close(directoryFD)
            directoryFD = next
        }
        let fd = openat(directoryFD, parts.last!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("Не удалось прочитать «\(path)».") }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else {
            throw Failure("«\(path)» должен быть обычным файлом.")
        }
        var target: FileHandle?
        if let destination {
            let url = destination.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: url.path, contents: nil) else { throw Failure("Не удалось сохранить копию «\(path)».") }
            target = try FileHandle(forWritingTo: url)
            _ = fchmod(target!.fileDescriptor, attributes.st_mode & 0o777)
        }
        defer { try? target?.close() }
        var hash = SHA256()
        while let data = try source.read(upToCount: 1024 * 1024), !data.isEmpty {
            hash.update(data: data)
            try target?.write(contentsOf: data)
        }
        try target?.synchronize()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct PayloadFile: Equatable {
        let operation: String
        let afterHash: String?
    }

    private static func payloadProblem(_ issues: [String], active: DeploymentRecord?) -> TaskDeploymentStatus {
        var seen = Set<String>()
        return TaskDeploymentStatus(state: active == nil ? .invalid : .changed,
                                    issues: issues.filter { seen.insert($0).inserted }, deploymentID: active?.id)
    }

    private static func payloadFiles(in folder: URL, expected: Set<String>) throws -> (paths: Set<String>, issues: [String]) {
        guard pathExists(folder.path) else { return ([], []) }
        guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            return ([], ["Папка \(folder.lastPathComponent) должна быть обычной папкой."])
        }
        var pending = [(url: folder, relative: "")]
        var paths = Set<String>()
        var issues: [String] = []
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            for file in try fm.contentsOfDirectory(at: directory.url, includingPropertiesForKeys: nil) {
                let relative = directory.relative.isEmpty ? file.lastPathComponent : directory.relative + "/" + file.lastPathComponent
                let type = try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
                switch type {
                case .typeDirectory: pending.append((url: file, relative: relative))
                case .typeRegular:
                    if file.lastPathComponent != ".DS_Store" || expected.contains(relative) { paths.insert(relative) }
                default: issues.append("Недопустимый файл или ссылка в комплекте: \(relative).")
                }
            }
        }
        return (paths, issues)
    }

    private static func readOnlyRecords(taskURL: URL, projectURL: URL, connection: SSHConnection) throws -> [DeploymentRecord] {
        let relative = try relativeTaskPath(taskURL: taskURL, projectURL: projectURL)
        return try readOnlyProjectHistory(projectURL: projectURL, connection: connection)[relative] ?? []
    }

    private static func readOnlyProjectHistory(projectURL: URL, connection: SSHConnection) throws -> [String: [DeploymentRecord]] {
        let identity = try projectIdentity(in: projectURL, create: false)
        let all = try loadRecords(createStore: false)
        let targetKey = key(connection)
        let currentPath = projectURL.standardizedFileURL.path
        let boundPaths = Set(all.filter { identity != nil && $0.projectID == identity?.id }.map(\.projectPath))
            .union(identity?.pendingLegacyPaths ?? [])
        var history: [String: [DeploymentRecord]] = [:]
        for record in all.sorted(by: newestFirst) where record.connectionKey == targetKey {
            if let identity, record.projectID == identity.id {
                if let relative = record.taskRelativePath {
                    history[relative, default: []].append(record)
                }
            } else if record.projectID == nil, let relative = legacyRelativePath(record),
                      record.projectPath == currentPath || boundPaths.contains(record.projectPath) {
                history[relative, default: []].append(record)
            }
        }
        return history
    }

    // The target lock is already held by deploy, restore, prepareHistory or adoptLegacyHistory.
    private static func records(taskURL: URL, projectURL: URL, connection: SSHConnection,
                                forRestore: Bool = false) throws -> [DeploymentRecord] {
        let relative = try relativeTaskPath(taskURL: taskURL, projectURL: projectURL)
        var history = try loadRecords(createStore: true)
        let existingID = try projectIdentity(in: projectURL, create: false)
        let currentPath = projectURL.standardizedFileURL.path
        var projectPaths = Set(history.filter { existingID != nil && $0.projectID == existingID?.id }.map(\.projectPath))
        projectPaths.formUnion(existingID?.pendingLegacyPaths ?? [])
        projectPaths.insert(currentPath)
        let candidates = legacyProjectPaths(in: history, taskRelativePath: relative, projectURL: projectURL,
                                            projectID: existingID?.id, connectionKey: key(connection))
        if candidates.count > 1 { throw LegacyHistorySelectionRequired(projectPaths: candidates) }
        projectPaths.formUnion(candidates)
        let pendingPaths = projectPaths.filter { path in
            history.contains { $0.projectID == nil && $0.projectPath == path && legacyRelativePath($0) != nil }
        }
        guard let identity = try projectIdentity(in: projectURL, create: true,
                                                  pendingLegacyPaths: pendingPaths) else {
            throw Failure("Не удалось сохранить идентификатор проекта.")
        }
        try migrate(&history, fromProjectPaths: Set(identity.pendingLegacyPaths), toProjectID: identity.id)
        try finishMigration(in: projectURL, identity: identity)
        let matching = history.filter {
            $0.projectID == identity.id && $0.taskRelativePath == relative && $0.connectionKey == key(connection)
        }.sorted(by: newestFirst)
        if forRestore, existingID != nil, !matching.contains(where: restorable) {
            let candidates = anonymousLegacyProjectPaths(in: history, taskRelativePath: relative,
                                                         projectURL: projectURL, connectionKey: key(connection),
                                                         restorableOnly: true)
            if !candidates.isEmpty { throw LegacyHistorySelectionRequired(projectPaths: candidates) }
        }
        return matching
    }

    private static func legacyProjectPaths(in history: [DeploymentRecord], taskRelativePath: String,
                                           projectURL: URL, projectID: String?, connectionKey: String) -> [String] {
        // A project with its own identity or exact-path history must keep its own task history.
        let currentPath = projectURL.standardizedFileURL.path
        guard projectID == nil,
              !history.contains(where: { $0.projectPath == currentPath }) else { return [] }
        return anonymousLegacyProjectPaths(in: history, taskRelativePath: taskRelativePath,
                                            projectURL: projectURL, connectionKey: connectionKey)
    }

    private static func anonymousLegacyProjectPaths(in history: [DeploymentRecord], taskRelativePath: String,
                                                    projectURL: URL, connectionKey: String,
                                                    restorableOnly: Bool = false) -> [String] {
        let currentPath = projectURL.standardizedFileURL.path
        let paths = history.compactMap { record -> String? in
            guard record.projectID == nil, record.projectPath != currentPath,
                  !restorableOnly || restorable(record),
                  record.connectionKey == connectionKey, legacyRelativePath(record) == taskRelativePath,
                  !pathExists(record.projectPath) else { return nil }
            return record.projectPath
        }
        return Set(paths).sorted()
    }

    private static func migrate(_ history: inout [DeploymentRecord], fromProjectPaths paths: Set<String>,
                                toProjectID identity: String) throws {
        for index in history.indices {
            guard history[index].projectID == nil, paths.contains(history[index].projectPath),
                  let relative = legacyRelativePath(history[index]) else { continue }
            history[index].projectID = identity
            history[index].taskRelativePath = relative
            try save(history[index])
        }
    }

    private static func loadRecords(createStore: Bool) throws -> [DeploymentRecord] {
        let base = try storeDirectory(create: createStore)
        guard pathExists(base.path) else { return [] }
        return try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).compactMap { url in
            guard UUID(uuidString: url.lastPathComponent) != nil,
                  let bytes = try? Data(contentsOf: url.appendingPathComponent("record.json")),
                  let record = try? JSONDecoder().decode(DeploymentRecord.self, from: bytes),
                  record.id == url.lastPathComponent else { return nil }
            return record
        }
    }

    private static func relativeTaskPath(taskURL: URL, projectURL: URL) throws -> String {
        let project = projectURL.standardizedFileURL
        let task = taskURL.standardizedFileURL
        guard project.isFileURL, task.isFileURL,
              task.pathComponents.starts(with: project.pathComponents) else {
            throw Failure("Задача находится вне выбранного проекта.")
        }
        let relative = task.pathComponents.dropFirst(project.pathComponents.count).joined(separator: "/")
        return relative
    }

    private static func legacyRelativePath(_ record: DeploymentRecord) -> String? {
        guard record.projectPath.hasPrefix("/"), record.taskPath.hasPrefix("/") else { return nil }
        return try? relativeTaskPath(taskURL: URL(fileURLWithPath: record.taskPath),
                                     projectURL: URL(fileURLWithPath: record.projectPath))
    }

    private static func pathExists(_ path: String) -> Bool {
        var attributes = stat()
        if lstat(path, &attributes) == 0 { return true }
        return errno != ENOENT && errno != ENOTDIR
    }

    private struct ProjectIdentity: Codable {
        let id: String
        var pendingLegacyPaths: [String]
    }

    private static func projectIdentity(in project: URL, create: Bool,
                                         pendingLegacyPaths: Set<String> = []) throws -> ProjectIdentity? {
        let directory = try openProjectDirectory(project)
        defer { Darwin.close(directory) }
        if let identity = try readIdentity(in: directory) {
            return try addingPendingPaths(pendingLegacyPaths, to: identity, in: directory)
        }
        guard create else { return nil }
        let identity = ProjectIdentity(id: UUID().uuidString, pendingLegacyPaths: pendingLegacyPaths.sorted())
        if try publishIdentity(identity, in: directory, exclusive: true) { return identity }
        // Another operation created the identity first. Keep its UUID and preserve both durable plans.
        guard let winner = try readIdentity(in: directory) else {
            throw Failure("Не удалось прочитать созданный идентификатор проекта.")
        }
        return try addingPendingPaths(pendingLegacyPaths, to: winner, in: directory)
    }

    private static func addingPendingPaths(_ paths: Set<String>, to identity: ProjectIdentity,
                                           in directory: Int32) throws -> ProjectIdentity {
        let combined = Set(identity.pendingLegacyPaths).union(paths).sorted()
        guard combined != identity.pendingLegacyPaths else { return identity }
        let updated = ProjectIdentity(id: identity.id, pendingLegacyPaths: combined)
        _ = try publishIdentity(updated, in: directory, exclusive: false)
        return updated
    }

    private static func finishMigration(in project: URL, identity: ProjectIdentity) throws {
        guard !identity.pendingLegacyPaths.isEmpty else { return }
        let directory = try openProjectDirectory(project)
        defer { Darwin.close(directory) }
        guard let current = try readIdentity(in: directory), current.id == identity.id else {
            throw Failure("Идентификатор проекта изменился во время переноса истории.")
        }
        let remaining = Set(current.pendingLegacyPaths).subtracting(identity.pendingLegacyPaths).sorted()
        _ = try publishIdentity(ProjectIdentity(id: current.id, pendingLegacyPaths: remaining),
                                in: directory, exclusive: false)
    }

    private static func openProjectDirectory(_ project: URL) throws -> Int32 {
        let descriptor = Darwin.open(project.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure("Не удалось открыть папку проекта.") }
        return descriptor
    }

    private static func readIdentity(in directory: Int32) throws -> ProjectIdentity? {
        let descriptor = openat(directory, ".pour-project-id", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw Failure("Не удалось прочитать идентификатор проекта.")
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var attributes = stat()
        let limit = 64 * 1024
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_size > 0, attributes.st_size <= limit else {
            throw Failure("Файл идентификатора проекта повреждён.")
        }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Failure("Файл идентификатора проекта повреждён.") }
        if let text = String(data: data, encoding: .utf8),
           let identity = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return ProjectIdentity(id: identity.uuidString, pendingLegacyPaths: [])
        }
        guard var identity = try? JSONDecoder().decode(ProjectIdentity.self, from: data),
              let uuid = UUID(uuidString: identity.id), identity.pendingLegacyPaths.count <= 256,
              identity.pendingLegacyPaths.allSatisfy({ path in
                  path.hasPrefix("/") && URL(fileURLWithPath: path).standardizedFileURL.path == path
                      && path.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { throw Failure("Файл идентификатора проекта повреждён.") }
        identity = ProjectIdentity(id: uuid.uuidString, pendingLegacyPaths: Set(identity.pendingLegacyPaths).sorted())
        return identity
    }

    // Publish a complete fsynced inode. An app interruption can leave a temporary file,
    // while the final filename always refers to either the old or the complete new identity.
    @discardableResult
    private static func publishIdentity(_ identity: ProjectIdentity, in directory: Int32,
                                         exclusive: Bool) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(identity)
        guard bytes.count <= 64 * 1024, identity.pendingLegacyPaths.count <= 256,
              identity.pendingLegacyPaths.allSatisfy({ path in
                  path.hasPrefix("/") && URL(fileURLWithPath: path).standardizedFileURL.path == path
                      && path.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { throw Failure("Слишком большой или повреждённый план переноса истории.") }
        let temporary = ".pour-project-id." + UUID().uuidString + ".tmp"
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure("Не удалось подготовить идентификатор проекта.") }
        defer { _ = unlinkat(directory, temporary, 0) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        try file.write(contentsOf: bytes)
        try file.synchronize()
        try file.close()
        if exclusive {
            if linkat(directory, temporary, directory, ".pour-project-id", 0) != 0 {
                if errno == EEXIST { return false }
                throw Failure("Не удалось сохранить идентификатор проекта.")
            }
        } else {
            guard let current = try readIdentity(in: directory), current.id == identity.id else {
                throw Failure("Идентификатор проекта изменился во время переноса истории.")
            }
            guard renameat(directory, temporary, directory, ".pour-project-id") == 0 else {
                throw Failure("Не удалось обновить идентификатор проекта.")
            }
        }
        _ = fsync(directory)
        return true
    }

    private static func storeDirectory(create: Bool = true) throws -> URL {
        let directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: create).appendingPathComponent("Pour/deployments", isDirectory: true)
        if create {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        }
        return directory
    }

    private static func recordDirectory(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw Failure("Повреждён идентификатор резервной копии.") }
        return try storeDirectory().appendingPathComponent(id, isDirectory: true)
    }

    private static func save(_ record: DeploymentRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: try recordDirectory(record.id).appendingPathComponent("record.json"), options: .atomic)
    }

    private static func note(_ text: String, record: inout DeploymentRecord,
                             log: @Sendable (String) -> Void) {
        record.messages.append(text)
        log(text)
    }

    private static func key(_ connection: SSHConnection) -> String {
        let value = "\(connection.user)@\(connection.host):\(connection.port)/\(connection.remoteRoot)"
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func acquireProjectLock(_ project: URL) throws -> Int32 {
        let descriptor = try openProjectDirectory(project)
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw Failure("Для этого проекта уже выполняется операция. Дождись её завершения.")
        }
        return descriptor
    }

    private static func acquireLock(_ connection: SSHConnection) throws -> Int32 {
        let url = try storeDirectory().appendingPathComponent("lock-" + key(connection))
        let descriptor = Darwin.open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure("Не удалось открыть журнал операций.") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw Failure("С этим сервером уже выполняется операция. Дождись её завершения.")
        }
        return descriptor
    }

    private static func releaseLock(_ descriptor: Int32) {
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    private static func q(_ value: String) -> String { RemoteTransport.shellQuote(value) }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
