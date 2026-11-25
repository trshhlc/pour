import AppKit
import SwiftUI

@main
@MainActor
enum PourApp {
    static func main() {
        if RemoteTransport.runKnownHostsIfRequested() { return }
        if CredentialStore.runAskpassIfRequested() { return }
        let app = NSApplication.shared
        let delegate = PourAppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class PourAppDelegate: NSObject, NSApplicationDelegate {
    private let workspace = Workspace()
    private var controller: PanelWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        let controller = PanelWindowController(rootView: ContentView(workspace: workspace))
        self.controller = controller
        controller.show()
        workspace.restoreRoot()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        workspace.refreshOnActivation()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard workspace.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Остановить операцию и завершить Pour?"
        alert.informativeText = "Передача файлов будет прервана. Если шёл деплой, резервная копия останется доступна для восстановления."
        alert.addButton(withTitle: "Продолжить работу")
        alert.addButton(withTitle: "Завершить")
        if alert.runModal() == .alertSecondButtonReturn {
            workspace.cancelOperation()
            return .terminateNow
        }
        return .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        controller?.show()
        return true
    }

    @objc private func showPanel() { controller?.show() }
    @objc private func chooseRoot() { controller?.show(); workspace.chooseRoot() }
    @objc private func refresh() { workspace.refresh() }
    @objc private func showSettings() { workspace.showSettings() }

    private func installMenu() {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let sub = NSMenu(title: title)
            item.submenu = sub
            menu.addItem(item)
            return sub
        }

        let app = submenu("Pour")
        app.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Скрыть Pour", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Завершить Pour", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("Файл")
        file.addItem(withTitle: "Выбрать рабочую папку…", action: #selector(chooseRoot), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Обновить", action: #selector(refresh), keyEquivalent: "r").target = self

        let edit = submenu("Правка")
        for (title, action, key) in [
            ("Вырезать", "cut:", "x"), ("Копировать", "copy:", "c"),
            ("Вставить", "paste:", "v"), ("Выделить всё", "selectAll:", "a")
        ] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        let window = submenu("Окно")
        window.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(.separator())
        window.addItem(withTitle: "Показать панель", action: #selector(showPanel), keyEquivalent: "1").target = self
        NSApp.mainMenu = menu
    }
}
