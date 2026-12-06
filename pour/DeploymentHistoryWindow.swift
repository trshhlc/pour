import AppKit
import SwiftUI

@MainActor
final class DeploymentHistoryWindow {
    private let window: NSWindow

    init(workspace: Workspace) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Восстановления"
        window.minSize = NSSize(width: 460, height: 400)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: DeploymentHistoryView(workspace: workspace))
        window.center()
    }

    func show() { window.makeKeyAndOrderFront(nil) }
}

private struct DeploymentHistoryView: View {
    @Bindable var workspace: Workspace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(workspace.page?.project?.name ?? "Проект").fontWeight(.semibold)
                    Text(workspace.page?.task?.summary ?? "Открой задачу, чтобы посмотреть её копии.")
                        .foregroundStyle(PourStyle.secondary)
                }
                if workspace.isLoadingHistory {
                    ProgressView().controlSize(.small)
                } else if let error = workspace.historyError {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                } else if let history = workspace.deploymentHistory {
                    HStack(spacing: 20) {
                        Label("Копий: \(history.backupCount)", systemImage: "archivebox")
                        Label("Шагов отката: \(history.availableRestoreCount)", systemImage: "arrow.uturn.backward")
                    }
                    if !history.usedBackupIDs.isEmpty {
                        Button("Очистить использованные копии…") { workspace.removeUsedBackups() }
                            .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                            .disabled(workspace.isBusy || workspace.isLoading)
                    }
                    Text("Копии создаются перед каждым деплоем. Можно отменить один деплой, несколько последних или все установки задачи.")
                        .foregroundStyle(PourStyle.secondary)
                    if !history.activeIDs.isEmpty {
                        Button("Откатить задачу целиком…") { workspace.restore(.original) }
                            .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                            .disabled(workspace.isBusy || workspace.isLoading)
                    }
                    if let next = history.nextRestore {
                        VStack(alignment: .leading, spacing: 9) {
                            Label("Следующий откат", systemImage: "arrow.uturn.backward")
                                .foregroundStyle(PourStyle.task).fontWeight(.semibold)
                            Text("Отмена деплоя от " + PourDate.full(next.createdAt))
                            Text(next.summary).foregroundStyle(PourStyle.secondary)
                            if let previous = next.previousDeployment {
                                Text("Вернёт эти файлы к состоянию после деплоя «" + previous.summary + "» от " + PourDate.full(previous.createdAt) + ".")
                            } else {
                                Text(next.beforeDescription)
                            }
                            Text("Файлов: \(next.fileCount) · Один шаг назад")
                                .foregroundStyle(PourStyle.secondary)
                            Button("Восстановить этот шаг") { workspace.restore() }
                                .buttonStyle(PourButtonStyle(.outlined(PourStyle.task)))
                                .disabled(!workspace.canRestore)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(PourStyle.task.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
                    }
                    if history.nextRestore == nil && workspace.canRestore {
                        Text("Найдены копии из прежнего расположения проекта. Свяжи их, чтобы увидеть точный шаг восстановления.")
                            .foregroundStyle(PourStyle.secondary)
                        Button("Связать прежние копии") { workspace.linkLegacyHistory() }
                            .buttonStyle(PourButtonStyle(.outlined(PourStyle.secondary)))
                    } else if history.entries.isEmpty {
                        Text("Деплоев пока нет. Первая копия появится перед установкой готовой задачи.")
                            .foregroundStyle(PourStyle.secondary)
                    }
                    if !history.entries.isEmpty {
                        Text("Деплои · сначала новые").fontWeight(.semibold)
                        ForEach(history.entries) { entry in
                            historyRow(entry)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .font(PourStyle.font)
        .foregroundStyle(PourStyle.primary)
        .preferredColorScheme(.dark)
    }

    private func historyRow(_ entry: DeploymentHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top) {
                Text(PourDate.full(entry.createdAt)).fontWeight(.medium)
                Spacer()
                Text(stateTitle(entry.state))
                    .foregroundStyle(entry.isNextRestore ? PourStyle.task : PourStyle.secondary)
            }
            Text(entry.summary)
            HStack(spacing: 12) {
                Text("Файлов: \(entry.fileCount)")
                if entry.backupRemovedAt != nil {
                    Text("Копия очищена")
                } else {
                    Text(entry.hasBackup ? "Копия сохранена" : "Установка не началась")
                }
            }.foregroundStyle(PourStyle.secondary)
            if entry.state == "deployed", let ids = workspace.deploymentHistory?.activeIDs,
               ids.first != entry.id, ids.contains(entry.id) {
                Button("Вернуться к этому шагу…") { workspace.restore(.after(entry.id)) }
                    .buttonStyle(PourButtonStyle(.outlined(PourStyle.task)))
                    .disabled(workspace.isBusy || workspace.isLoading)
            }
            if entry.isNextRestore {
                Text("Этот деплой отменит ближайшее восстановление.").foregroundStyle(PourStyle.task)
            }
            if let error = entry.error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled)
            }
            Divider().padding(.top, 5)
        }
    }

    private func stateTitle(_ state: String) -> String {
        switch state {
        case "deployed": return "Установлено"
        case "restored": return "Отменено"
        case "preparing": return "Подготовка"
        case "deploying": return "Установка не завершена"
        case "restoring": return "Восстановление не завершено"
        case "restoreFailed": return "Не восстановлено"
        case "failed": return "Не завершено"
        default: return state
        }
    }
}
