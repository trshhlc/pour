import AppKit
import SwiftUI

@MainActor
final class AppSettingsWindow {
    private let window: NSWindow

    init(preferences: AppPreferences) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 475),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Настройки Pour"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: AppSettingsView(preferences: preferences))
        window.center()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

private struct AppSettingsView: View {
    @Bindable var preferences: AppPreferences

    var body: some View {
        Form {
            Section {
                Picker("Фон панели", selection: $preferences.panelBackground) {
                    ForEach(PanelBackground.allCases) { background in
                        Text(background.title).tag(background)
                    }
                }
            }
            Section {
                Picker("Терминал", selection: $preferences.terminal) {
                    ForEach(TerminalApplication.allCases) { application in
                        Text(application.title + (application.isAvailable ? "" : " — не установлен"))
                            .tag(application).disabled(!application.isAvailable)
                    }
                }
                Text("Сейчас: \(preferences.terminalName). Автоматически — Ghostty, если установлен, иначе Terminal.")
                    .foregroundStyle(PourStyle.secondary)
            }
            Section {
                Picker("Проводник", selection: $preferences.fileManager) {
                    ForEach(FileManagerApplication.allCases) { application in
                        Text(application.title + (application.isAvailable ? "" : " — не установлен"))
                            .tag(application).disabled(!application.isAvailable)
                    }
                }
                Text("Сейчас: \(preferences.fileManagerName). Автоматически — ForkLift, если установлен, иначе Finder.")
                    .foregroundStyle(PourStyle.secondary)
            }
            Section {
                LabeledContent("Редактор кода") {
                    Button(preferences.editorURL?.deletingPathExtension().lastPathComponent ?? "Выбрать…") {
                        preferences.chooseEditor()
                    }
                }
            }
            Text("Выбор сохраняется сразу и действует для всех проектов. Данные SSH меняются в настройках самого проекта.")
                .foregroundStyle(PourStyle.secondary)
        }
        .formStyle(.grouped)
        .font(PourStyle.font)
        .tint(PourStyle.secondary)
        .preferredColorScheme(.dark)
        .frame(width: 440, height: 475)
    }
}
