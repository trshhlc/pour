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
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(PourColor.orange.color)
                } else if let history = workspace.deploymentHistory {
                    HStack(spacing: 20) {
                        Label("Копий: \(history.backupCount)", systemImage: "archivebox")
                        Label("Шагов отката: \(history.availableRestoreCount)", systemImage: "arrow.uturn.backward")
                    }
                    if !history.usedBackupIDs.isEmpty {
                        Button("Очистить использованные копии…") { workspace.removeUsedBackups() }
                            .buttonStyle(PourButtonStyle(.plain))
                            .disabled(workspace.isBusy || workspace.isLoading)
                    }
                    if !history.activeIDs.isEmpty {
                        Button("Откатить задачу целиком…") { workspace.restore(.original) }
                            .buttonStyle(PourButtonStyle(.plain))
                            .disabled(workspace.isBusy || workspace.isLoading)
                    }
                    if history.nextRestore == nil && workspace.canRestore {
                        Text("Найдены копии из прежнего расположения проекта. Свяжи их, чтобы увидеть точный шаг восстановления.")
                            .foregroundStyle(PourStyle.secondary)
                        Button("Связать прежние копии") { workspace.linkLegacyHistory() }
                            .buttonStyle(PourButtonStyle(.plain))
                    } else if history.entries.isEmpty {
                        Text("Деплоев пока нет.")
                            .foregroundStyle(PourStyle.secondary)
                    }
                    if !history.entries.isEmpty {
                        Divider()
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
                Text(PourDate.full(entry.createdAt)).fontWeight(.regular)
                Spacer()
                Text(stateTitle(entry.state))
                    .foregroundStyle(PourStyle.secondary)
            }
            if entry.summary != workspace.page?.task?.summary { Text(entry.summary) }
            HStack(spacing: 12) {
                Text("Файлов: \(entry.fileCount)")
                if entry.backupRemovedAt != nil {
                    Text("Копия очищена")
                } else if !entry.hasBackup {
                    Text("Установка не началась")
                }
            }.font(PourStyle.detail).foregroundStyle(PourStyle.secondary)
            if entry.state == "deployed", let ids = workspace.deploymentHistory?.activeIDs,
               ids.first != entry.id, ids.contains(entry.id) {
                Button("Вернуться к этому шагу…") { workspace.restore(.after(entry.id)) }
                    .buttonStyle(PourButtonStyle(.plain))
                    .disabled(workspace.isBusy || workspace.isLoading)
            }
            if entry.isNextRestore {
                Button("Откатить этот деплой…") { workspace.restore() }
                    .disabled(!workspace.canRestore)
            }
            if let error = entry.error {
                Text(error).foregroundStyle(PourColor.orange.color).textSelection(.enabled)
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
