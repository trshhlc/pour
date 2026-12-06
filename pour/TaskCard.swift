import SwiftUI

struct TaskCard: View {
    let task: BrowserTask
    let project: BrowserProject?
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var testing = ""

    var body: some View {
        let messages = issues
        let isDeployed = workspace.taskStatus?.state == .deployed
        let showsDeploy = !isDeployed && (workspace.taskStatus != nil || !workspace.isLoadingHistory)
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(task.summary).fontWeight(.semibold).textSelection(.enabled)
                    Text(statusTitle)
                        .foregroundStyle(statusColor)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: statusTitle)
                        .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: workspace.taskStatus?.state)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if project != nil {
                        Button("Ручная правка") { workspace.browsingSnapshot = true }
                            .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                            .disabled(workspace.isBusy)
                    }
                    if project != nil && (!task.unchanged.isEmpty || task.files.contains(where: { $0.operation == "modify" })) {
                        Button("Обновить исходники") { workspace.refreshSources() }
                            .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                            .help("Перенести правку задачи на текущую версию файлов сервера")
                            .disabled(workspace.isBusy || workspace.isLoading || !task.issues.isEmpty)
                    }
                    if task.status == "draft" && !task.files.isEmpty {
                        TextField("Как проверить на сайте?", text: $testing)
                            .textFieldStyle(.roundedBorder)
                            .onAppear { testing = task.testing.joined(separator: "\n") }
                        Button("Готово к деплою") { workspace.markReady(testing: testing) }
                            .disabled(workspace.isBusy || !task.issues.isEmpty || testing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if showsDeploy {
                        Button { workspace.deploy() } label: {
                            Text("Деплой").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PourButtonStyle(.filled(PourStyle.deploy)))
                        .foregroundStyle(.black)
                        .disabled(!workspace.canDeploy)
                        .transition(.opacity)
                    }

                    Button { workspace.restore() } label: {
                        Text("Восстановление").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                    .disabled(!workspace.canRestore)

                    VStack(alignment: .leading, spacing: 6) {
                        if workspace.isLoadingHistory {
                            Text("Читаю историю…").foregroundStyle(PourStyle.secondary)
                        } else if let history = workspace.deploymentHistory {
                            Text(history.availableRestoreCount == 1
                                 ? "Доступен 1 откат" : "Доступно откатов: \(history.availableRestoreCount)")
                                .foregroundStyle(PourStyle.secondary)
                            if let next = history.nextRestore {
                                Text("Откат на один шаг: до деплоя " + PourDate.compact(next.createdAt))
                                    .foregroundStyle(PourStyle.secondary)
                            } else if history.entries.isEmpty {
                                Text(workspace.canRestore ? "Найдены прежние копии — открой историю." : "Копия появится перед первым деплоем.")
                                    .foregroundStyle(PourStyle.secondary)
                            }
                        }
                        Button { workspace.showHistory() } label: {
                            Label("История восстановлений", systemImage: "clock.arrow.circlepath")
                        }
                        .buttonStyle(PourButtonStyle(.plain))
                        .foregroundStyle(PourStyle.secondary)
                    }

                    if project?.credentialID == nil {
                        Button("Настроить подключение") { workspace.editProject() }
                            .buttonStyle(PourButtonStyle(.plain))
                            .foregroundStyle(PourStyle.secondary)
                            .disabled(workspace.isBusy || project == nil)
                    }
                }
                .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: showsDeploy)

                if !messages.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(messages, id: \.self) { message in
                            Label(message, systemImage: "exclamationmark.circle")
                                .foregroundStyle(.orange)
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
                        changeCount("create", symbol: "plus", color: PourStyle.deploy)
                        changeCount("modify", symbol: "pencil", color: PourStyle.task)
                        changeCount("delete", symbol: "minus", color: .orange)
                    }
                    ForEach(task.files) { file in
                        HStack(spacing: 2) {
                            Button { workspace.showDifference(file.path, operation: file.operation) } label: {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: file.operation == "create" ? "plus" : file.operation == "delete" ? "minus" : "pencil")
                                        .foregroundStyle(file.operation == "create" ? PourStyle.deploy : file.operation == "delete" ? .orange : PourStyle.task)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text((file.path as NSString).lastPathComponent).lineLimit(2)
                                        let parent = (file.path as NSString).deletingLastPathComponent
                                        if !parent.isEmpty {
                                            Text(parent).foregroundStyle(PourStyle.secondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(PourButtonStyle(.row))
                            .help("Сравнить исходную и подготовленную версии")
                            if file.operation != "delete" {
                                Button { workspace.editFile(file.path) } label: { Image(systemName: "pencil") }
                                    .buttonStyle(PourButtonStyle(.icon))
                                    .help("Редактировать рабочую копию")
                                    .accessibilityLabel("Редактировать " + file.path)
                                    .disabled(workspace.isBusy)
                            }
                        }
                    }
                } else if task.status == "draft" {
                    Text("Выбери файл через «Ручная правка».")
                        .foregroundStyle(PourStyle.secondary)
                }

                if !task.testing.isEmpty {
                    Divider()
                    Text("Как проверить").fontWeight(.semibold)
                    ForEach(task.testing.indices, id: \.self) { index in
                        Text("\(index + 1). \(task.testing[index])").textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .frame(maxHeight: .infinity)
    }

    private func changeCount(_ operation: String, symbol: String, color: Color) -> some View {
        Label(String(task.files.filter { $0.operation == operation }.count), systemImage: symbol)
            .foregroundStyle(color)
            .accessibilityLabel((operation == "create" ? "Новых: " : operation == "delete" ? "Удалённых: " : "Изменённых: ") + String(task.files.filter { $0.operation == operation }.count))
    }

    private var statusTitle: String {
        if workspace.isLoadingHistory { return "Проверяю изменения…" }
        if let status = workspace.taskStatus { return status.title }
        if workspace.historyError != nil { return "Не удалось проверить статус" }
        return task.files.isEmpty && task.status == "draft" ? "Черновик" : "Проверяю изменения…"
    }

    private var statusColor: Color {
        guard !workspace.isLoadingHistory, let status = workspace.taskStatus else {
            return workspace.historyError == nil ? PourStyle.secondary : .orange
        }
        switch status.state {
        case .draft: return PourStyle.secondary
        case .ready: return PourStyle.task
        case .deployed: return PourStyle.deploy
        case .changed: return PourStyle.pending
        case .invalid, .recoveryRequired: return .orange
        }
    }

    private var issues: [String] {
        var seen = Set<String>()
        return (task.issues + (workspace.taskStatus?.issues ?? [])).filter { seen.insert($0).inserted }
    }
}
