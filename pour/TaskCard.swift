import SwiftUI

struct TaskCard: View {
    let task: BrowserTask
    let project: BrowserProject?
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var hoveredPath: String?
    @State private var testing = ""
    @State private var editingTesting = false
    @State private var showsTesting = false

    var body: some View {
        let messages = issues
        let isDeployed = workspace.taskStatus?.state == .deployed
        let showsDeploy = !isDeployed && (workspace.taskStatus != nil || !workspace.isLoadingHistory)
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(task.summary).fontWeight(.semibold).textSelection(.enabled)
                    Text(statusTitle)
                        .font(PourStyle.detail)
                        .foregroundStyle(statusColor)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: statusTitle)
                        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.taskStatus?.state)
                }

                if !messages.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(messages, id: \.self) { message in
                            Label(message, systemImage: "exclamationmark.circle")
                                .foregroundStyle(PourColor.orange.color)
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: messages)
                }

                if task.legacy {
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Button { workspace.showText("README.md") } label: {
                            Label("Инструкция", systemImage: "doc.text")
                        }
                        .buttonStyle(PourButtonStyle(.plain))
                        if let directory = workspace.directory,
                           FileManager.default.fileExists(atPath: directory.appendingPathComponent("changes.diff").path) {
                            Button { workspace.showText("changes.diff") } label: {
                                Label("Посмотреть diff", systemImage: "plus.forwardslash.minus")
                            }
                            .buttonStyle(PourButtonStyle(.plain))
                        }
                        ForEach(["deploy", "rollback"], id: \.self) { folder in
                            Button { workspace.openPackageFolder(folder) } label: {
                                Label(folder == "deploy" ? "Папка deploy" : "Папка rollback", systemImage: "folder")
                            }
                            .buttonStyle(PourButtonStyle(.plain))
                        }
                    }
                    .foregroundStyle(PourStyle.secondary)
                }
                if !task.files.isEmpty {
                    Divider()
                    Text("Изменения · \(task.files.count)").fontWeight(.semibold)
                    HStack(spacing: 12) {
                        changeCount("create", symbol: "plus", color: PourColor.green.color)
                        changeCount("modify", symbol: "pencil", color: PourColor.cyan.color)
                        changeCount("delete", symbol: "minus", color: PourColor.red.color)
                    }
                    ForEach(task.files) { file in
                        HStack(spacing: 2) {
                            Button { workspace.showDifference(file.path, operation: file.operation) } label: {
                                HStack(alignment: .top, spacing: 6) {
                                    if file.operation == "modify" {
                                        Circle().fill(PourStyle.secondary)
                                            .frame(width: 4, height: 4)
                                            .frame(width: 10, height: 16)
                                    } else {
                                        Image(systemName: file.operation == "create" ? "plus" : "minus")
                                            .foregroundStyle(file.operation == "create" ? PourColor.green.color : PourColor.red.color)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text((file.path as NSString).lastPathComponent).lineLimit(2)
                                        let parent = (file.path as NSString).deletingLastPathComponent
                                        if !parent.isEmpty {
                                            Text(parent).font(PourStyle.detail).foregroundStyle(PourStyle.secondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(PourButtonStyle(.row))
                            .accessibilityLabel("Сравнить " + file.path)
                            .background { FilePathHint(path: file.path, hovered: hoveredPath == file.path) }
                            .onHover { inside in
                                if inside { hoveredPath = file.path }
                                else if hoveredPath == file.path { hoveredPath = nil }
                            }
                            if file.operation != "delete" {
                                Button { workspace.editFile(file.path) } label: { Image(systemName: "pencil") }
                                    .buttonStyle(PourButtonStyle(.icon))
                                    .help("Редактировать " + file.path)
                                    .accessibilityLabel("Редактировать " + file.path)
                                    .disabled(workspace.isBusy)
                            }
                        }
                    }
                }

                if project != nil {
                    Button { workspace.browsingSnapshot = true } label: {
                        Label("Ручная правка", systemImage: "pencil")
                    }.disabled(workspace.isBusy)
                    if !task.unchanged.isEmpty || task.files.contains(where: { $0.operation == "modify" }) {
                        Button("Обновить исходники") { workspace.refreshSources() }
                            .disabled(workspace.isBusy || workspace.isLoading || !task.issues.isEmpty)
                    }
                }

                if !task.legacy {
                    HStack {
                        Button { showsTesting.toggle() } label: {
                            Label("Как проверить", systemImage: showsTesting ? "chevron.down" : "chevron.right")
                        }.disabled(task.testing.isEmpty)
                        Spacer()
                        Button {
                            testing = task.testing.joined(separator: "\n")
                            editingTesting = true
                        } label: { Image(systemName: "pencil") }
                            .buttonStyle(PourButtonStyle(.icon))
                            .help("Изменить шаги проверки")
                            .accessibilityLabel("Изменить шаги проверки")
                            .disabled(workspace.isBusy || editingTesting)
                    }.foregroundStyle(PourStyle.secondary)
                    if editingTesting {
                        TextField("Шаги проверки", text: $testing, axis: .vertical)
                            .lineLimit(2...8).textFieldStyle(.roundedBorder)
                        HStack {
                            Button("Сохранить") {
                                if workspace.saveTesting(testing) {
                                    editingTesting = false
                                    showsTesting = !testing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                }
                            }
                            Button("Отмена") { editingTesting = false }
                        }.disabled(workspace.isBusy)
                    } else if showsTesting {
                        ForEach(task.testing.indices, id: \.self) { index in
                            Text("\(index + 1). \(task.testing[index])").textSelection(.enabled)
                        }
                    }
                }
                Divider()
                if showsDeploy {
                    Button { workspace.deploy() } label: { Text("Деплой").frame(maxWidth: .infinity) }
                        .buttonStyle(PourButtonStyle(.filled))
                        .foregroundStyle(.black)
                        .disabled(!workspace.canDeploy)
                }
                if workspace.canRestore {
                    Button("Откатить последний деплой") { workspace.restore() }
                }
                Button { workspace.showHistory() } label: {
                    Label("История", systemImage: "clock.arrow.circlepath")
                }
                if project?.credentialID == nil {
                    Button("Настроить подключение") { workspace.editProject() }
                        .disabled(workspace.isBusy || project == nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .frame(maxHeight: .infinity)
    }

    private func changeCount(_ operation: String, symbol: String, color: Color) -> some View {
        let count = task.files.filter { $0.operation == operation }.count
        return Label(String(count), systemImage: symbol)
            .foregroundStyle(color)
            .accessibilityLabel((operation == "create" ? "Новых: " : operation == "delete" ? "Удалённых: " : "Изменённых: ") + String(count))
    }

    private var statusTitle: String {
        if workspace.isLoadingHistory { return "Проверяю изменения…" }
        if let status = workspace.taskStatus { return status.title }
        if workspace.historyError != nil { return "Не удалось проверить статус" }
        return task.files.isEmpty && task.status == "draft" ? "Черновик" : "Проверяю изменения…"
    }

    private var statusColor: Color {
        guard !workspace.isLoadingHistory, let status = workspace.taskStatus else {
            return workspace.historyError == nil ? PourStyle.secondary : PourColor.orange.color
        }
        switch status.state {
        case .draft: return PourStyle.secondary
        case .ready: return PourColor.cyan.color
        case .deployed: return PourColor.green.color
        case .changed: return PourColor.yellow.color
        case .invalid, .recoveryRequired: return PourColor.orange.color
        }
    }

    private var issues: [String] {
        var seen = Set<String>()
        return (task.issues + (workspace.taskStatus?.issues ?? [])).filter { seen.insert($0).inserted }
    }
}
