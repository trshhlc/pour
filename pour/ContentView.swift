import AppKit
import SwiftUI

struct ContentView: View {
    @Bindable var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = workspace.error {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(PourColor.orange.color)
                    Text(error).frame(maxWidth: .infinity, alignment: .leading)
                    Button { workspace.error = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(PourButtonStyle(.icon))
                        .accessibilityLabel("Закрыть сообщение")
                }
                .padding(10).background(PourColor.orange.color.opacity(0.08))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if workspace.root == nil {
                welcome
                    .transition(.opacity)
            } else {
                if showsBack {
                    HStack {
                        Button { workspace.goBack() } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "chevron.backward").foregroundStyle(PourStyle.secondary)
                                Text("Назад")
                            }
                        }
                        .buttonStyle(PourButtonStyle(.plain)).disabled(workspace.isBusy)
                        Spacer()
                    }
                    .foregroundStyle(PourStyle.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .transition(.opacity)
                }
                if let project = workspace.page?.project {
                    Text(project.name)
                        .fontWeight(.regular)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.top, showsBack ? 0 : 12)
                        .padding(.bottom, 9)
                        .contentTransition(.opacity)
                        .transition(.opacity)
                }
                ZStack(alignment: .topLeading) {
                    pageContent
                        .id(contentIdentity)
                        .allowsWindowActivationEvents()
                        .transition(.opacity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(!workspace.isLoading)
                .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: contentIdentity)
                if workspace.isBusy || !workspace.operationLog.isEmpty {
                    operationStatus
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                Divider()
                footer
            }
        }
        .buttonStyle(PourButtonStyle(.plain))
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.root)
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.error)
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: showsBack)
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.page?.project?.url)
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.isBusy || !workspace.operationLog.isEmpty)
        .font(PourStyle.font)
        .foregroundStyle(PourStyle.primary)
        .tint(PourStyle.primary)
        .preferredColorScheme(.dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(workspace.preferences.panelBackground == .black ? Color.black : Color.clear)
    }

    private var showsBack: Bool {
        workspace.canGoBack || workspace.formKind != nil || workspace.browsingSnapshot
    }

    private var contentIdentity: String {
        if let kind = workspace.formKind {
            return kind.rawValue + (workspace.editingProject == nil ? "new" : "edit")
        }
        guard workspace.page != nil else { return workspace.isLoading ? "loading" : "retry" }
        return workspace.directory?.path ?? ""
    }

    @ViewBuilder
    private var pageContent: some View {
        if let kind = workspace.formKind {
            FolderFormView(kind: kind, workspace: workspace)
        } else if let page = workspace.page {
            if let task = page.task {
                if workspace.browsingSnapshot, let project = page.project {
                    SnapshotBrowser(root: project.url.appendingPathComponent("project"),
                                    changed: Set(task.files.map(\.path)),
                                    prepared: task.unchanged.union(task.files.map(\.path)),
                                    loadServer: { try await workspace.serverItems(in: $0, project: project.url) }) { path, download in
                        workspace.browsingSnapshot = false
                        workspace.editFile(path, download: download)
                    }
                } else {
                    TaskCard(task: task, project: page.project, workspace: workspace)
                }
            } else {
                folders(page)
            }
        } else {
            VStack {
                Spacer()
                if workspace.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Повторить") { workspace.refresh() }
                }
                Spacer()
            }.frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Text("@pour 🪽").fontWeight(.semibold).foregroundStyle(PourStyle.primary)
            Spacer(minLength: 0)
            Button { workspace.openTerminal() } label: { Image(systemName: "terminal") }
                .accessibilityLabel("Открыть SSH в " + workspace.terminalApplicationName)
                .help("SSH текущего проекта в " + workspace.terminalApplicationName)
                .disabled(!workspace.canOpenTerminal)
            Button { workspace.openDirectory() } label: { Image(systemName: "folder") }
                .accessibilityLabel("Открыть папку в " + workspace.folderApplicationName)
                .help("Открыть текущую папку в " + workspace.folderApplicationName)
                .disabled(workspace.directory == nil)
            Button { workspace.showSettings() } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Настройки приложения")
                .help("Терминал и проводник (⌘,)")
        }
        .buttonStyle(PourButtonStyle(.icon))
        .foregroundStyle(PourStyle.secondary)
        .padding(.horizontal, 14).frame(height: 49)
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Spacer()
            Text("Выбери папку с проектами.")
                .multilineTextAlignment(.center)
                .foregroundStyle(PourStyle.secondary)
            Button("Выбрать папку…") { workspace.chooseRoot() }
                .buttonStyle(PourButtonStyle(.filled)).foregroundStyle(.black)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 14)
    }

    private func folders(_ page: BrowserPage) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !page.issues.isEmpty {
                    Text(page.issues.joined(separator: "\n"))
                        .foregroundStyle(PourColor.orange.color).padding(7)
                }
                if page.folders.isEmpty {
                    Text("Здесь пока нет подпапок.")
                        .foregroundStyle(PourStyle.secondary).padding(7)
                }
                ForEach(page.folders, id: \.url) { item in
                    let state = workspace.deployedTaskStates[item.url]
                    Button { workspace.open(item.url) } label: {
                        HStack(spacing: 9) {
                            folderIcon(item.kind, state: state)
                            Text(item.name).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.forward").foregroundStyle(PourStyle.secondary.opacity(0.65))
                        }
                    }
                    .buttonStyle(PourButtonStyle(.row)).help(item.name).disabled(workspace.isBusy)
                    .accessibilityValue(state == .changed ? "Залита предыдущая версия, есть незалитые изменения" :
                        state == .deployed ? "Все правки залиты" : "")
                    .contextMenu {
                        Button("Открыть в " + workspace.folderApplicationName) { workspace.openDirectory(item.url) }
                    }
                }
            }
            .padding(.horizontal, 7).padding(.top, 5).padding(.bottom, 10)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folderIcon(_ kind: BrowserFolder.Kind, state: TaskDeploymentState?) -> some View {
        HStack(spacing: 2) {
            ZStack {
                if state == .deployed || state == .changed {
                    Image(systemName: "checkmark.circle").foregroundStyle(PourColor.green.color)
                        .transition(.opacity)
                } else {
                    Image(systemName: kind == .task ? "shippingbox" : kind == .project ? "square.stack.3d.up" : "folder")
                        .foregroundStyle(kind == .project ? PourColor.cyan.color : PourStyle.secondary)
                        .transition(.opacity)
                }
            }
            .frame(width: 18)
            ZStack {
                Color.clear
                if state == .changed {
                    Image(systemName: "exclamationmark")
                        .font(PourStyle.detail)
                        .foregroundStyle(PourColor.yellow.color)
                        .transition(.opacity)
                }
            }
            .frame(width: 5, height: 14)
        }
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: state)
    }

    private var operationStatus: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            HStack {
                if workspace.isBusy {
                    ProgressView().controlSize(.mini).transition(.opacity)
                } else {
                    Image(systemName: workspace.operationState.symbol)
                        .foregroundStyle(workspace.operationState.color)
                }
                Text(workspace.operationTitle).lineLimit(1)
                Spacer(minLength: 1)
                Button { workspace.showOperationLog() } label: { Image(systemName: "list.bullet.rectangle") }
                    .buttonStyle(PourButtonStyle(.icon))
                    .help("Открыть журнал").foregroundStyle(PourStyle.secondary)
                if !workspace.isBusy {
                    Button { workspace.dismissOperation() } label: { Image(systemName: "xmark") }
                        .buttonStyle(PourButtonStyle(.icon))
                        .help("Скрыть результат").foregroundStyle(PourStyle.secondary)
                }
            }
            Text(workspace.isBusy ? workspace.operationMessage : workspace.operationState.title)
                .foregroundStyle(PourStyle.secondary).lineLimit(2)
            if workspace.isBusy {
                Button("Остановить") { workspace.cancelOperation() }
                    .foregroundStyle(PourStyle.primary).transition(.opacity)
            }
        }
        .padding(10)
        .buttonStyle(PourButtonStyle(.plain))
        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.isBusy)
    }

    private var footer: some View {
        HStack(spacing: 15) {
            Button { workspace.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .help("Обновить информацию (⌘R)").accessibilityLabel("Обновить информацию")
            Spacer(minLength: 0)
            Button { workspace.downloadProject() } label: { Image(systemName: "arrow.down.to.line") }
                .help(workspace.page?.project.map { "Обновить снимок проекта «" + $0.name + "»" } ?? "Обновить снимок проекта")
                .accessibilityLabel("Обновить снимок проекта")
                .disabled(workspace.page?.project == nil)
            Button { workspace.editProject() } label: { Image(systemName: "slider.horizontal.3") }
                .help(workspace.page?.project.map { "Изменить данные проекта «" + $0.name + "»" } ?? "Изменить данные проекта")
                .accessibilityLabel("Данные проекта")
                .disabled(workspace.page?.project == nil)
            Menu {
                Button("Новый проект…") {
                    workspace.editingProject = nil
                    workspace.formKind = .project
                    workspace.error = nil
                }.disabled(workspace.page == nil || workspace.page?.task != nil)
                Button("Новая задача…") {
                    workspace.formKind = .task
                    workspace.error = nil
                }.disabled(workspace.page == nil || workspace.page?.task != nil)
                Divider()
                Button("Выбрать рабочую папку…") { workspace.chooseRoot() }
            } label: { Image(systemName: "plus") }
                .menuStyle(.button)
                .buttonStyle(PourButtonStyle(.icon))
                .menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Создать")
        }
        .padding(.horizontal, 14).frame(height: 43)
        .buttonStyle(PourButtonStyle(.icon)).foregroundStyle(PourStyle.secondary).disabled(workspace.isBusy)
    }
}

private struct FolderFormView: View {
    private enum Field: Hashable {
        case name, host, port, username, password, remoteRoot, summary
    }

    @FocusState private var focusedField: Field?
    let kind: NewFolderKind
    let workspace: Workspace
    @State private var form: NewFolderForm
    init(kind: NewFolderKind, workspace: Workspace) {
        self.kind = kind
        self.workspace = workspace
        var initial = NewFolderForm(kind: kind)
        if let project = workspace.editingProject, let settings = try? ProjectConfiguration.read(in: project) {
            initial.name = project.lastPathComponent
            initial.host = settings.host ?? ""
            initial.username = settings.username ?? ""
            initial.port = String(settings.port ?? 22)
            initial.remoteRoot = settings.remoteRoot ?? ""
        }
        _form = State(initialValue: initial)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(workspace.editingProject != nil ? "Данные проекта" : kind == .project ? "Новый проект" : "Новая задача")
                    .fontWeight(.semibold)
                if workspace.editingProject == nil {
                    field("Название папки", prompt: "Имя папки", value: $form.name, focus: .name)
                }
                if kind == .project {
                    field("Хост", prompt: "Адрес сервера или IP", value: $form.host, focus: .host)
                    field("SSH-порт", prompt: "22", value: $form.port, focus: .port)
                    field("Логин", prompt: "Пользователь SSH", value: $form.username, focus: .username)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Пароль").foregroundStyle(PourStyle.secondary)
                        SecureField(workspace.editingProject == nil ? "Пароль SSH" : "Пусто — оставить сохранённый", text: $form.password)
                            .focused($focusedField, equals: .password)
                            .modifier(PourFieldStyle(isFocused: focusedField == .password))
                    }
                    field("Корень сайта", prompt: "public_html/ или /var/www/site/", value: $form.remoteRoot, focus: .remoteRoot)
                    Text(workspace.editingProject == nil ? "После создания скачается базовый снимок сайта. Пароль сохранится в Связке ключей macOS." : "Пароль хранится в Связке ключей macOS.")
                        .foregroundStyle(PourStyle.secondary)
                } else {
                    TextField("Описание правки", text: $form.summary, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($focusedField, equals: .summary)
                        .modifier(PourFieldStyle(isFocused: focusedField == .summary))
                }
                Button(workspace.editingProject == nil ? (kind == .project ? "Создать и скачать" : "Создать") : "Сохранить") {
                    if workspace.editingProject == nil { workspace.create(form) }
                    else { workspace.saveProject(form) }
                }
                .buttonStyle(PourButtonStyle(.filled)).foregroundStyle(.black)
                .disabled(workspace.isBusy || form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 4)
        }.frame(maxHeight: .infinity)
    }

    private func field(_ title: String, prompt: String, value: Binding<String>, focus: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(PourStyle.secondary)
            TextField(prompt, text: value)
                .focused($focusedField, equals: focus)
                .modifier(PourFieldStyle(isFocused: focusedField == focus))
                .accessibilityLabel(title)
        }
    }
}
