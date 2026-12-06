import AppKit
import Observation

@MainActor @Observable
final class Workspace {
    private(set) var root: URL?
    private(set) var directory: URL?
    private(set) var page: BrowserPage?
    private(set) var isLoading = false
    var browsingSnapshot = false
    var formKind: NewFolderKind?
    var error: String?
    private(set) var isBusy = false
    private(set) var isOpeningTerminal = false
    private(set) var operationTitle = ""
    private(set) var operationLog = ""
    private(set) var operationState: OperationState = .idle
    private(set) var operationMessage = ""
    private(set) var deploymentHistory: DeploymentHistory?
    private(set) var taskStatus: TaskDeploymentStatus?
    private(set) var deployedTaskStates: [URL: TaskDeploymentState] = [:]
    private(set) var historyError: String?
    private(set) var isLoadingHistory = false
    let preferences = AppPreferences.shared
    var editingProject: URL?
    @ObservationIgnored private var operationTask: Task<Void, Never>?

    private let bookmarkKey = "Pour.Workspace.Bookmark"
    @ObservationIgnored private var directoryBookmark: Data?
    @ObservationIgnored private var projectBookmark: Data?
    @ObservationIgnored private var access: URL?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var chooser: NSOpenPanel?
    @ObservationIgnored private lazy var review = ReviewWindow()
    @ObservationIgnored private lazy var logReview = ReviewWindow()
    @ObservationIgnored private lazy var settingsWindow = AppSettingsWindow(preferences: preferences)
    @ObservationIgnored private lazy var historyWindow = DeploymentHistoryWindow(workspace: self)
    @ObservationIgnored private let taskChanges = TaskChangeObserver()
    @ObservationIgnored private var folderStatusCheck: Task<[URL: TaskDeploymentState], Never>?

    func showSettings() { settingsWindow.show() }

    func showHistory() {
        guard page?.task != nil else { return }
        historyWindow.show()
    }

    func removeUsedBackups() {
        guard !isBusy, !isLoading, !isLoadingHistory, let directory, let project = page?.project,
              page?.task != nil, let ids = deploymentHistory?.usedBackupIDs, !ids.isEmpty else { return }
        let connection: SSHConnection
        do {
            connection = try ProjectConfiguration.read(in: project.url).connection()
        } catch { self.error = error.localizedDescription; return }
        guard confirm("Очистить использованные копии?",
                      detail: "Проект «\(project.name)».\nЛокальных копий к удалению: \(ids.count). Записи в истории и копии для доступных откатов сохранятся.",
                      button: "Очистить копии") else { return }
        perform("Очистка копий") { log in
            let cleanup = Task.detached(priority: .utility) {
                guard try ProjectConfiguration.read(in: project.url).connection() == connection else {
                    throw FormError("Данные проекта изменились. Открой историю и подтверди очистку ещё раз.")
                }
                return try DeploymentService.removeUsedBackups(taskURL: directory, projectURL: project.url,
                                                               connection: connection, confirmedIDs: ids)
            }
            let count = try await withTaskCancellationHandler {
                try await cleanup.value
            } onCancel: { cleanup.cancel() }
            log("Очищено использованных копий: \(count).")
        }
    }

    func linkLegacyHistory() {
        guard !isBusy, let directory, let project = page?.project else { return }
        do {
            let connection = try ProjectConfiguration.read(in: project.url).connection()
            try prepareHistory(taskURL: directory, projectURL: project.url, connection: connection, forRestore: true)
            refresh()
        } catch { self.error = error.localizedDescription }
    }

    func chooseRoot() {
        guard !isBusy else { return }
        if let chooser { chooser.makeKeyAndOrderFront(nil); return }
        let picker = NSOpenPanel()
        picker.title = "Рабочая папка Pour"
        picker.prompt = "Выбрать"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.directoryURL = directory ?? root
        chooser = picker
        picker.begin { [weak self] response in
            guard let self else { return }
            self.chooser = nil
            if response == .OK, let url = picker.url {
                self.useRoot(url, save: true)
            }
        }
    }

    func restoreRoot() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            useRoot(url, save: stale)
        } catch {
            self.error = "Выбери рабочую папку ещё раз: \(error.localizedDescription)"
        }
    }

    private func useRoot(_ url: URL, save: Bool) {
        let hasScope = url.startAccessingSecurityScopedResource()
        access?.stopAccessingSecurityScopedResource()
        access = hasScope ? url : nil
        let folder = url.resolvingSymlinksInPath().standardizedFileURL
        root = folder
        open(folder)
        if save {
            do {
                let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(data, forKey: bookmarkKey)
            } catch {
                self.error = "Папка открыта на этот запуск. Сохранить доступ не удалось: \(error.localizedDescription)"
            }
        }
    }

    func open(_ folder: URL) {
        guard !isBusy else { return }
        guard let root else { return }
        formKind = nil
        error = nil
        browsingSnapshot = false
        directory = folder
        directoryBookmark = try? folder.bookmarkData(options: .minimalBookmark)
        projectBookmark = nil
        page = nil
        taskStatus = nil
        deployedTaskStates = [:]
        taskChanges.stop()
        load(root, folder)
    }

    func refresh() {
        guard let root, let directory else { return }
        let current = relocatedDirectory() ?? directory
        if current.path != directory.path, editingProject != nil, let projectBookmark,
           let project = resolveLocation(projectBookmark),
           project.pathComponents.starts(with: root.pathComponents),
           current.pathComponents.starts(with: project.pathComponents) {
            editingProject = project
        }
        if current.path != directory.path {
            taskStatus = nil
            deployedTaskStates = [:]
        }
        self.directory = current
        directoryBookmark = try? current.bookmarkData(options: .minimalBookmark)
        error = nil
        load(root, current)
    }

    func refreshOnActivation() {
        guard !isBusy, let current = directory else { return }
        if let relocated = relocatedDirectory(), current.path != relocated.path {
            refresh()
        } else if !taskChanges.isWatching {
            refresh()
        }
    }

    private func relocatedDirectory() -> URL? {
        guard let root, let directoryBookmark, let folder = resolveLocation(directoryBookmark),
              folder.pathComponents.starts(with: root.pathComponents) else { return nil }
        return folder
    }

    private func resolveLocation(_ bookmark: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &stale).standardizedFileURL
    }

    private func load(_ root: URL, _ folder: URL) {
        let id = UUID()
        loadID = id
        folderStatusCheck?.cancel()
        folderStatusCheck = nil
        isLoading = true
        deploymentHistory = nil
        historyError = nil
        isLoadingHistory = false
        Task { [self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ProjectBrowser.load(root: root, directory: folder) }
            }.value
            guard id == loadID else { return }
            isLoading = false
            switch result {
            case .success(let fresh):
                page = fresh
                projectBookmark = try? fresh.project?.url.bookmarkData(options: .minimalBookmark)
                let hasTasks = fresh.folders.contains { $0.kind == .task }
                if fresh.task != nil {
                    deployedTaskStates = [:]
                    loadHistory(page: fresh, directory: folder, id: id)
                } else {
                    taskStatus = nil
                    loadFolderStatuses(page: fresh, hasTasks: hasTasks, id: id)
                }
                if fresh.task != nil || hasTasks {
                    taskChanges.watch(folder) { [weak self] in
                        guard let self, !self.isBusy else { return }
                        self.refresh()
                    }
                } else { taskChanges.stop() }
            case .failure(let failure):
                taskChanges.stop()
                page = nil
                taskStatus = nil
                deployedTaskStates = [:]
                error = failure.localizedDescription
            }
        }
    }

    private func loadFolderStatuses(page: BrowserPage, hasTasks: Bool, id: UUID) {
        guard hasTasks, let project = page.project else {
            deployedTaskStates = [:]
            return
        }
        let check = Task.detached(priority: .utility) {
            (try? DeploymentService.deployedTaskStates(in: page.folders, projectURL: project.url)) ?? [:]
        }
        folderStatusCheck = check
        Task {
            let result = await check.value
            guard id == loadID else { return }
            deployedTaskStates = result
            folderStatusCheck = nil
        }
    }

    private func loadHistory(page: BrowserPage, directory: URL, id: UUID) {
        guard let project = page.project else {
            taskStatus = nil
            return
        }
        isLoadingHistory = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let connection = try ProjectConfiguration.read(in: project.url).connection()
                    let history = try DeploymentService.history(taskURL: directory, projectURL: project.url, connection: connection)
                    let status = try DeploymentService.taskStatus(taskURL: directory, projectURL: project.url, connection: connection)
                    return (history, status)
                }
            }.value
            guard id == loadID else { return }
            isLoadingHistory = false
            switch result {
            case .success(let details):
                deploymentHistory = details.0
                taskStatus = details.1
            case .failure(let failure):
                taskStatus = nil
                historyError = failure.localizedDescription
            }
        }
    }

    var canGoBack: Bool {
        guard let root, let directory else { return false }
        return root.path != directory.path
    }

    func goBack() {
        if formKind != nil { formKind = nil; editingProject = nil; error = nil; return }
        if browsingSnapshot { browsingSnapshot = false; return }
        guard canGoBack, let directory else { return }
        let parent = directory.deletingLastPathComponent()
        if let project = page?.project, parent.path == project.url.appendingPathComponent("tasks").path,
           parent.path != root?.path {
            open(project.url)
        } else { open(parent) }
    }

    func create(_ form: NewFolderForm) {
        guard let directory, let root, !isBusy else { return }
        do {
            var parent = directory
            if form.kind == .task, directory.path == page?.project?.url.path {
                parent = directory.appendingPathComponent("tasks", isDirectory: true)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            let created = try form.create(in: parent, workspace: root)
            editingProject = nil
            if form.kind == .project {
                open(created)
                downloadProject(at: created)
            } else {
                formKind = nil
                refresh()
            }
        } catch { self.error = error.localizedDescription }
    }

    func editProject() {
        guard !isBusy, let project = page?.project else { return }
        editingProject = project.url
        formKind = .project
        error = nil
    }

    func saveProject(_ form: NewFolderForm) {
        guard let project = editingProject, !isBusy else { return }
        do {
            let existing = try ProjectConfiguration.read(in: project)
            let id = form.password.isEmpty ? (existing.credentialID ?? UUID().uuidString) : UUID().uuidString
            var updated = try form.projectConfiguration(credentialID: id)
            updated.exclusions = existing.exclusions ?? ProjectConfiguration.defaultExclusions
            if form.password.isEmpty {
                _ = try CredentialStore.password(for: id)
            } else {
                try CredentialStore.save(password: form.password, for: id)
            }
            do { try updated.write(in: project) }
            catch {
                if id != existing.credentialID { try? CredentialStore.remove(id) }
                throw error
            }
            if let oldID = existing.credentialID, oldID != id { try? CredentialStore.remove(oldID) }
            editingProject = nil
            formKind = nil
            refresh()
        } catch { self.error = error.localizedDescription }
    }

    func downloadProject(at project: URL? = nil) {
        guard let folder = project ?? page?.project?.url, !isBusy else { return }
        let destination = folder.appendingPathComponent("project", isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path),
           !confirm("Обновить базовый снимок?", detail: "Локальная папка project будет заменена свежим снимком сервера. Задачи сохранятся.", button: "Скачать") { return }
        perform("Скачивание проекта") { log in
            let config = try ProjectConfiguration.read(in: folder)
            let connection = try config.connection()
            try await self.verifyHost(connection, log: log)
            let staging = folder.appendingPathComponent(".pour-download-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: staging) }
            try await RemoteTransport.download(connection: connection, remotePath: connection.remoteRoot,
                local: staging, excludes: config.snapshotExclusions, log: log)
            if FileManager.default.fileExists(atPath: destination.path) {
                let previous = folder.appendingPathComponent(".pour-previous-" + UUID().uuidString)
                try FileManager.default.moveItem(at: destination, to: previous)
                do { try FileManager.default.moveItem(at: staging, to: destination) }
                catch { try? FileManager.default.moveItem(at: previous, to: destination); throw error }
                try? FileManager.default.removeItem(at: previous)
            } else {
                try FileManager.default.moveItem(at: staging, to: destination)
            }
            log("Базовый снимок скачан в project/.")
        }
    }

    var canDeploy: Bool {
        guard !isBusy, !isLoading, let task = page?.task, page?.project != nil else { return false }
        guard !isLoadingHistory, let taskStatus, taskStatus.issues.isEmpty,
              taskStatus.state == .ready || taskStatus.state == .changed else { return false }
        return task.issues.isEmpty && !task.files.isEmpty && (task.legacy || task.status == "ready")
    }

    var canRestore: Bool {
        guard !isBusy, let project = page?.project, let directory else { return false }
        return DeploymentService.canRestore(taskURL: directory, projectURL: project.url)
    }

    func deploy() {
        guard canDeploy, let project = page?.project, let task = page?.task, let directory else { return }
        let deletes = task.files.filter { $0.operation == "delete" }.map(\.path)
        var detail = "Проект «" + project.name + "». Файлов в комплекте: " + String(task.files.count) + ". Перед загрузкой будут сохранены актуальные версии сервера."
        if !deletes.isEmpty { detail += "\nБудут удалены:\n" + deletes.joined(separator: "\n") }
        guard confirm("Выполнить деплой?", detail: detail, button: "Деплой") else { return }
        perform("Деплой") { log in
            let connection = try ProjectConfiguration.read(in: project.url).connection()
            try self.prepareHistory(taskURL: directory, projectURL: project.url, connection: connection)
            try await self.verifyHost(connection, log: log, scanKnown: false)
            try await RemoteTransport.withSharedConnection(connection, log: log) {
                _ = try await DeploymentService.deploy(taskURL: directory, projectURL: project.url, connection: connection, confirmedFiles: task.files, log: log)
            }
            log("Деплой завершён. Проверь работу изменённой функции на сайте.")
        }
    }

    enum RestoreDestination { case previous, original, after(String) }

    func restore(_ destination: RestoreDestination = .previous) {
        guard canRestore, let project = page?.project, let directory else { return }
        let connection: SSHConnection
        let ids: [String]
        let description: String
        do {
            connection = try ProjectConfiguration.read(in: project.url).connection()
            try prepareHistory(taskURL: directory, projectURL: project.url, connection: connection, forRestore: true)
            let history = try DeploymentService.history(taskURL: directory, projectURL: project.url, connection: connection)
            guard let next = history.nextRestore else { throw FormError("Нет доступных шагов восстановления.") }
            switch destination {
            case .previous:
                ids = [next.deploymentID]
                description = "Отменить деплой от " + PourDate.full(next.createdAt) + " · " + next.summary
            case .original:
                ids = history.activeIDs
                description = "Вернуть файлы задачи к состоянию до её установок."
            case .after(let id):
                guard let index = history.activeIDs.firstIndex(of: id), index > 0,
                      let entry = history.entries.first(where: { $0.id == id && $0.state == "deployed" }) else {
                    throw FormError("Выбранный шаг больше недоступен.")
                }
                ids = Array(history.activeIDs.prefix(index))
                description = "Оставить деплой от " + PourDate.full(entry.createdAt) + " · " + entry.summary + " и отменить более новые."
            }
        } catch { self.error = error.localizedDescription; return }
        guard confirm("Восстановить файлы задачи?",
                      detail: "Проект «\(project.name)» · \(connection.user)@\(connection.host):\(connection.port)\nКорень: \(connection.remoteRoot)\n\n\(description)\nШагов к отмене: \(ids.count). Файлы, созданные этими установками, будут удалены при их откате.",
                      button: "Восстановить") else { return }
        perform("Восстановление") { log in
            try self.checkConfirmedConnection(connection, project: project.url)
            try await self.verifyHost(connection, log: log, scanKnown: false)
            try self.checkConfirmedConnection(connection, project: project.url)
            try await RemoteTransport.withSharedConnection(connection, log: log) {
                try await self.checkConfirmedConnection(connection, project: project.url)
                try await DeploymentService.restore(taskURL: directory, projectURL: project.url, connection: connection,
                                                        confirmedIDs: ids, log: log)
            }
            log("Предыдущие версии файлов восстановлены.")
        }
    }

    private func checkConfirmedConnection(_ confirmed: SSHConnection, project: URL) throws {
        guard try ProjectConfiguration.read(in: project).connection() == confirmed else {
            throw FormError("Данные подключения изменились. Открой историю и подтверди восстановление ещё раз.")
        }
    }

    private func prepareHistory(taskURL: URL, projectURL: URL, connection: SSHConnection, forRestore: Bool = false) throws {
        do {
            try DeploymentService.prepareHistory(taskURL: taskURL, projectURL: projectURL, connection: connection, forRestore: forRestore)
        } catch let selection as LegacyHistorySelectionRequired {
            let chooser = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 440, height: 26), pullsDown: false)
            chooser.addItems(withTitles: selection.projectPaths)
            for item in chooser.itemArray { item.toolTip = item.title }
            let alert = NSAlert()
            alert.messageText = "Выбери прежнюю папку проекта"
            alert.informativeText = "Найдены записи о прежнем расположении задачи. Выбери, какую историю связать с этим проектом."
            alert.accessoryView = chooser
            alert.addButton(withTitle: "Связать историю")
            alert.addButton(withTitle: "Отмена")
            guard alert.runModal() == .alertFirstButtonReturn, let path = chooser.titleOfSelectedItem else {
                throw FormError("Связывание истории отменено.")
            }
            try DeploymentService.adoptLegacyHistory(fromProjectPath: path, taskURL: taskURL,
                                                     projectURL: projectURL, connection: connection)
        }
    }

    func cancelOperation() { operationTask?.cancel() }

    func showOperationLog() { logReview.showLog(operationLog, title: operationTitle) }

    func dismissOperation() {
        guard !isBusy else { return }
        operationLog = ""
        operationTitle = ""
        operationMessage = ""
        operationState = .idle
    }

    private func perform(_ title: String, body: @escaping (@escaping @Sendable (String) -> Void) async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        operationTitle = title
        operationLog = ""
        operationState = .running
        operationMessage = "Подготавливаю подключение…"
        error = nil
        appendLog(title + " · " + PourDate.full(Date()))
        operationTask = Task {
            let started = ContinuousClock.now
            let (stream, continuation) = AsyncStream<String>.makeStream()
            let reader = Task { @MainActor in
                for await line in stream { self.appendLog(line) }
            }
            var failure: Error?
            do {
                try await body { continuation.yield($0) }
            } catch {
                failure = error
            }
            let elapsed = DeploymentService.elapsed(since: started)
            continuation.finish()
            await reader.value
            if let failure {
                if failure is CancellationError || Task.isCancelled {
                    operationState = .cancelled
                    appendLog("Операция остановлена. Если начался деплой, проверь доступные копии в истории восстановлений.")
                } else {
                    operationState = .failed
                    self.error = failure.localizedDescription
                    appendLog(failure.localizedDescription)
                }
            } else {
                operationState = .succeeded
            }
            appendLog(operationState.title)
            appendLog("Тайминг · Вся операция: " + elapsed)
            isBusy = false
            operationTask = nil
            let operationError = self.error
            refresh()
            self.error = operationError
        }
    }

    private func appendLog(_ text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let combined = operationLog + (operationLog.isEmpty ? "" : "\n") + normalized
        if combined.count > 1_000_000 {
            let tail = combined.suffix(1_000_000)
            operationLog = tail.firstIndex(of: "\n").map { String(tail[tail.index(after: $0)...]) } ?? String(tail)
        } else {
            operationLog = combined
        }
        if let stage = normalized.components(separatedBy: .newlines).last(where: {
            $0.count < 180 && !$0.hasPrefix("Тайминг · ") && !$0.contains("/")
                && $0.range(of: "^[А-ЯЁ]", options: .regularExpression) != nil
        }) { operationMessage = stage }
        logReview.updateLog(operationLog, title: operationTitle)
    }

    private func verifyHost(_ connection: SSHConnection, log: RemoteTransport.Logger? = nil, scanKnown: Bool = true) async throws {
        let identity: HostIdentity
        do {
            log?("Проверяю ключ SSH-сервера.")
            let started = ContinuousClock.now
            defer { log?("Тайминг · Проверка ключа SSH: " + DeploymentService.elapsed(since: started)) }
            identity = try await RemoteTransport.hostKeys(connection, scanKnown: scanKnown)
        }
        guard !identity.known else { return }
        guard confirm("Первое подключение к серверу",
            detail: connection.host + "\nОтпечаток ключа:\n" + identity.fingerprint + "\nСверь его с данными хостинга.",
            button: "Доверять") else { throw FormError("Подключение отменено.") }
        try RemoteTransport.trust(identity, connection: connection)
    }

    private func confirm(_ title: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Отмена")
        return alert.runModal() == .alertFirstButtonReturn
    }

    var canOpenTerminal: Bool {
        !isBusy && !isOpeningTerminal && page?.project?.credentialID != nil
    }

    func openTerminal() {
        guard canOpenTerminal, let project = page?.project else { return }
        isOpeningTerminal = true
        error = nil
        Task {
            defer { isOpeningTerminal = false }
            do {
                let connection = try ProjectConfiguration.read(in: project.url).connection()
                try await verifyHost(connection)
                try await TerminalLauncher.open(connection: connection, title: project.name, preferences: preferences)
            } catch { self.error = error.localizedDescription }
        }
    }

    var terminalApplicationName: String { preferences.terminalName }
    var folderApplicationName: String { preferences.fileManagerName }

    func openDirectory(_ folder: URL? = nil) {
        guard let folder = folder ?? directory else { return }
        Task {
            do { try await FolderOpener.open(folder, preferences: preferences) }
            catch { self.error = error.localizedDescription }
        }
    }

    func openPackageFolder(_ name: String) {
        guard let directory else { return }
        let url = directory.appendingPathComponent(name, isDirectory: true)
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  url.resolvingSymlinksInPath().path == url.path else { throw FormError("Не удалось открыть папку.") }
            openDirectory(url)
        } catch { self.error = error.localizedDescription }
    }

    func showText(_ file: String) {
        guard let directory else { return }
        showReview(title: file, directory: directory, isDiff: file.hasSuffix(".diff")) {
            try LocalReview.textFile(directory, file)
        }
    }

    func serverItems(in folder: String, project: URL) async throws -> [SnapshotItem] {
        let connection = try ProjectConfiguration.read(in: project).connection()
        try await verifyHost(connection, scanKnown: false)
        try Task.checkCancellation()
        let script = try DeploymentService.directoryListingScript(connection: connection, folder: folder)
        let output = try await RemoteTransport.execute(connection: connection, script: script)
        return try SnapshotItem.serverListing(output, folder: folder)
    }

    func editFile(_ path: String, download: Bool = false) {
        guard !isBusy, let directory, let project = page?.project else { return }
        if preferences.editorURL == nil && !preferences.chooseEditor() { return }
        guard let editor = preferences.editorURL else { error = "Редактор недоступен."; return }
        if download {
            perform("Скачивание файла") { log in
                let connection = try ProjectConfiguration.read(in: project.url).connection()
                try await self.verifyHost(connection, log: log, scanKnown: false)
                let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: staging) }
                try await DeploymentService.downloadSelected(path, connection: connection, into: staging, log: log)
                try Task.checkCancellation()
                try self.checkConfirmedConnection(connection, project: project.url)
                let file = try ManualEdit.prepare(path: path, project: project.url, task: directory, downloadedRoot: staging)
                _ = try await NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: .init())
            }
        } else {
            do {
                let file = try ManualEdit.prepare(path: path, project: project.url, task: directory)
                Task {
                    do { _ = try await NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: .init()) }
                    catch { self.error = error.localizedDescription }
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func refreshSources() {
        guard !isBusy, let directory, let project = page?.project, let task = page?.task else { return }
        let paths = task.files.filter { $0.operation == "modify" }.map(\.path) + task.unchanged.sorted()
        guard !paths.isEmpty else { return }
        perform("Обновление исходников задачи") { log in
            let connection = try ProjectConfiguration.read(in: project.url).connection()
            try await self.verifyHost(connection, log: log, scanKnown: false)
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staging) }
            let hashes = try await DeploymentService.snapshot(connection: connection, paths: paths,
                                                              into: staging.appendingPathComponent("server"), log: log)
            let prepare = Task.detached(priority: .userInitiated) {
                try SourceRefresh.prepare(task: directory, package: task, in: staging, paths: paths, hashes: hashes)
            }
            var changes = try await withTaskCancellationHandler { try await prepare.value } onCancel: { prepare.cancel() }
            for index in changes.indices where changes[index].conflict {
                try Task.checkCancellation()
                try self.resolveSourceConflict(changes[index])
                changes[index].conflict = false
            }
            try Task.checkCancellation()
            guard try ProjectConfiguration.read(in: project.url).connection() == connection,
                  let fresh = try ProjectBrowser.load(root: project.url, directory: directory).task,
                  fresh.legacy == task.legacy, fresh.issues.isEmpty,
                  Set(fresh.files.filter { $0.operation == "modify" }.map(\.path)).union(fresh.unchanged) == Set(paths) else {
                throw FormError("Состав задачи или подключение изменились. Повтори обновление исходников.")
            }
            let confirmed = changes
            let apply = Task.detached(priority: .userInitiated) { try SourceRefresh.apply(confirmed, log: log) }
            try await withTaskCancellationHandler { try await apply.value } onCancel: { apply.cancel() }
            log(changes.isEmpty ? "Исходники задачи уже актуальны." : "Обновлено файлов: \(changes.count). Проверь diff перед деплоем.")
        }
    }

    private func resolveSourceConflict(_ change: SourceRefresh.Change) throws {
        let text = NSTextView()
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = try String(contentsOf: change.merged, encoding: .utf8)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.frame = scroll.contentView.bounds
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        let marker = (text.string as NSString).range(of: "<<<<<<< POUR_TASK")
        if marker.location != NSNotFound {
            text.setSelectedRange(marker)
            text.scrollRangeToVisible(marker)
        }
        let alert = NSAlert()
        alert.messageText = "Совпали строки в «" + change.path + "»"
        alert.informativeText = "Оставь итоговый текст и убери метки конфликта. POUR_TASK — твоя правка, POUR_BASE — её исходник, POUR_SERVER — текущий файл сайта."
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Применить решение")
        alert.addButton(withTitle: "Отменить обновление")
        alert.window.initialFirstResponder = text
        while alert.runModal() == .alertFirstButtonReturn {
            let lines = text.string.components(separatedBy: .newlines)
            if !lines.contains(where: { ["<<<<<<< POUR_TASK", "||||||| POUR_BASE", ">>>>>>> POUR_SERVER", "======="].contains($0) }) {
                try Data(text.string.utf8).write(to: change.merged, options: .atomic)
                return
            }
            alert.informativeText = "В тексте остались метки конфликта. Удали их и оставь нужные строки."
        }
        throw CancellationError()
    }

    func markReady(testing: String) {
        guard let directory, !isBusy else { return }
        do { try ManualEdit.markReady(in: directory, testing: testing); refresh() }
        catch { self.error = error.localizedDescription }
    }

    func showDifference(_ path: String, operation: String) {
        guard let directory else { return }
        let legacy = page?.task?.legacy == true
        showReview(title: path, directory: directory, isDiff: true) {
            try LocalReview.difference(directory: directory, relativePath: path, operation: operation, legacy: legacy)
        }
    }

    private func showReview(title: String, directory: URL, isDiff: Bool, body: @escaping @Sendable () throws -> String) {
        let id = loadID
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try body() } }.value
            guard directory == self.directory, id == loadID else { return }
            switch result {
            case .success(let text): review.show(text, title: title, isDiff: isDiff)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}
