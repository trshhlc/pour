import AppKit
import Observation

@MainActor @Observable
final class Workspace {
    private(set) var root: URL?
    private(set) var directory: URL?
    private(set) var page: BrowserPage?
    private(set) var isLoading = false
    var formKind: NewFolderKind?
    var error: String?
    private(set) var isBusy = false
    private(set) var isOpeningTerminal = false
    private(set) var operationTitle = ""
    private(set) var operationLog = ""
    var editingProject: URL?
    @ObservationIgnored private var operationTask: Task<Void, Never>?

    private let bookmarkKey = "Pour.Workspace.Bookmark"
    @ObservationIgnored private var directoryBookmark: Data?
    @ObservationIgnored private var projectBookmark: Data?
    @ObservationIgnored private var access: URL?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var chooser: NSOpenPanel?
    @ObservationIgnored private lazy var review = ReviewWindow()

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
        directory = folder
        directoryBookmark = try? folder.bookmarkData(options: .minimalBookmark)
        projectBookmark = nil
        page = nil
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
        self.directory = current
        directoryBookmark = try? current.bookmarkData(options: .minimalBookmark)
        error = nil
        load(root, current)
    }

    func refreshLocationIfMoved() {
        guard let current = directory, let relocated = relocatedDirectory(),
              current.path != relocated.path else { return }
        refresh()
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
        isLoading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ProjectBrowser.load(root: root, directory: folder) }
            }.value
            guard id == loadID else { return }
            isLoading = false
            switch result {
            case .success(let fresh):
                page = fresh
                projectBookmark = try? fresh.project?.url.bookmarkData(options: .minimalBookmark)
            case .failure(let failure): page = nil; error = failure.localizedDescription
            }
        }
    }

    var canGoBack: Bool {
        guard let root, let directory else { return false }
        return root.path != directory.path
    }

    func goBack() {
        if formKind != nil { formKind = nil; editingProject = nil; error = nil; return }
        guard canGoBack, let directory else { return }
        open(directory.deletingLastPathComponent())
    }

    func create(_ form: NewFolderForm) {
        guard let directory, let root, !isBusy else { return }
        do {
            let created = try form.create(in: directory, workspace: root)
            editingProject = nil
            open(created)
            if form.kind == .project { downloadProject(at: created) }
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
            try await self.verifyHost(connection)
            let staging = folder.appendingPathComponent(".pour-download-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: staging) }
            try await RemoteTransport.download(connection: connection, remotePath: connection.remoteRoot,
                local: staging, excludes: config.exclusions ?? ProjectConfiguration.defaultExclusions, log: log)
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
        guard !isBusy, let task = page?.task, page?.project != nil else { return false }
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
            try await self.verifyHost(connection)
            _ = try await DeploymentService.deploy(taskURL: directory, projectURL: project.url, connection: connection, log: log)
            log("Деплой завершён. Проверь работу изменённой функции на сайте.")
        }
    }

    func restore() {
        guard canRestore, let project = page?.project, let directory else { return }
        guard confirm("Восстановить предыдущую версию?",
            detail: "Будет отменён последний незавершённый или установленный деплой этой задачи. Добавленные им файлы будут удалены. Восстановление затрагивает файлы сайта.",
            button: "Восстановить") else { return }
        perform("Восстановление") { log in
            let connection = try ProjectConfiguration.read(in: project.url).connection()
            try self.prepareHistory(taskURL: directory, projectURL: project.url, connection: connection, forRestore: true)
            try await self.verifyHost(connection)
            _ = try await DeploymentService.restore(taskURL: directory, projectURL: project.url, connection: connection, log: log)
            log("Предыдущие версии файлов восстановлены.")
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

    func showOperationLog() { review.show(operationLog, title: operationTitle, isDiff: false) }

    private func perform(_ title: String, body: @escaping (@escaping @Sendable (String) -> Void) async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        operationTitle = title
        operationLog = ""
        error = nil
        operationTask = Task {
            do {
                try await body { [self] line in
                    Task { @MainActor in self.appendLog(line) }
                }
            } catch {
                self.error = error.localizedDescription
                appendLog(error.localizedDescription)
            }
            isBusy = false
            operationTask = nil
            let operationError = self.error
            refresh()
            self.error = operationError
        }
    }

    private func appendLog(_ text: String) {
        let lines = (operationLog + "\n" + text).components(separatedBy: .newlines)
        operationLog = lines.suffix(160).joined(separator: "\n")
    }

    private func verifyHost(_ connection: SSHConnection) async throws {
        let identity = try await RemoteTransport.hostKeys(connection)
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
                try await GhosttyTerminal.open(connection: connection, title: project.name)
            } catch { self.error = error.localizedDescription }
        }
    }

    var folderApplicationName: String { FolderOpener.applicationName }

    func openDirectory(_ folder: URL? = nil) {
        guard let folder = folder ?? directory else { return }
        Task {
            do { try await FolderOpener.open(folder) }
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

    func showDifference(_ path: String, operation: String) {
        guard let directory else { return }
        showReview(title: path, directory: directory, isDiff: true) {
            try LocalReview.difference(directory: directory, relativePath: path, operation: operation)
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
