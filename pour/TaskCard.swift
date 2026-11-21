import SwiftUI

struct TaskCard: View {
    let task: BrowserTask
    let project: BrowserProject?
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(task.summary).fontWeight(.semibold).textSelection(.enabled)
                    if !task.legacy {
                        Text(task.issues.isEmpty && task.status == "ready" ? "Комплект подготовлен" : task.status == "draft" ? "Черновик" : "Проверь комплект")
                            .foregroundStyle(task.issues.isEmpty && task.status == "ready" ? PourStyle.deploy : PourStyle.secondary)
                            .contentTransition(.opacity)
                            .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: task.status)
                            .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: task.issues.count)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button { workspace.deploy() } label: {
                        Text("Деплой").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PourButtonStyle(.filled(PourStyle.deploy)))
                    .foregroundStyle(.black)
                    .disabled(!workspace.canDeploy)

                    Button { workspace.restore() } label: {
                        Text("Восстановление").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                    .disabled(!workspace.canRestore)

                    if project?.credentialID == nil {
                        Button("Настроить подключение") { workspace.editProject() }
                            .buttonStyle(PourButtonStyle(.plain))
                            .foregroundStyle(PourStyle.secondary)
                            .disabled(workspace.isBusy || project == nil)
                    }
                }

                if !task.issues.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(task.issues.indices, id: \.self) { index in
                            Label(task.issues[index], systemImage: "exclamationmark.circle")
                                .foregroundStyle(.orange)
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : PourStyle.contentAnimation, value: task.issues.count)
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
                } else if !task.files.isEmpty {
                    Divider()
                    Text("Изменения · \(task.files.count)").fontWeight(.semibold)
                    ForEach(Array(task.files.enumerated()), id: \.offset) { _, file in
                        Button { workspace.showDifference(file.path, operation: file.operation) } label: {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: file.operation == "create" ? "plus" : file.operation == "delete" ? "minus" : "pencil")
                                    .foregroundStyle(PourStyle.secondary)
                                Text(file.path)
                                    .font(.system(size: 13, design: .monospaced))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .buttonStyle(PourButtonStyle(.row))
                        .help("Сравнить исходную и подготовленную версии")
                    }
                } else if task.status == "draft" {
                    Text("Добавь файлы в patch и опиши изменения в manifest.json.")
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
}
