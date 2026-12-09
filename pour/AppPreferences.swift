import UniformTypeIdentifiers
import AppKit
import Observation

nonisolated enum TerminalApplication: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case ghostty
    case terminal

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "Автоматически"
        case .ghostty: "Ghostty"
        case .terminal: "Terminal"
        }
    }

    @MainActor var isAvailable: Bool { self == .automatic || applicationURL != nil }

    @MainActor var applicationURL: URL? {
        switch self {
        case .automatic: nil
        case .ghostty: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty")
        case .terminal: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        }
    }
}

nonisolated enum FileManagerApplication: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case forkLift
    case finder

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "Автоматически"
        case .forkLift: "ForkLift"
        case .finder: "Finder"
        }
    }

    @MainActor var isAvailable: Bool { self == .automatic || applicationURL != nil }

    @MainActor var applicationURL: URL? {
        switch self {
        case .automatic: return nil
        case .finder: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
        case .forkLift:
            for identifier in ["com.binarynights.ForkLift", "com.binarynights.forklift-setapp"] {
                if let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                    return application
                }
            }
            return nil
        }
    }
}

enum PanelBackground: String, CaseIterable, Identifiable {
    case translucent
    case black

    var id: String { rawValue }
    var title: String {
        switch self {
        case .translucent: "Полупрозрачный"
        case .black: "Чёрный"
        }
    }
}

@MainActor @Observable
final class AppPreferences {
    static let shared = AppPreferences()
    private static let terminalKey = "Pour.Preferences.Terminal"
    private static let fileManagerKey = "Pour.Preferences.FileManager"
    private static let panelBackgroundKey = "Pour.Preferences.PanelBackground"
    @ObservationIgnored private let defaults: UserDefaults

    var terminal: TerminalApplication {
        didSet { defaults.set(terminal.rawValue, forKey: Self.terminalKey) }
    }
    var fileManager: FileManagerApplication {
        didSet { defaults.set(fileManager.rawValue, forKey: Self.fileManagerKey) }
    }
    var panelBackground: PanelBackground {
        didSet { defaults.set(panelBackground.rawValue, forKey: Self.panelBackgroundKey) }
    }

    var editorID: String {
        didSet { defaults.set(editorID, forKey: "Pour.Preferences.Editor") }
    }

    var editorURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: editorID)
    }

    @discardableResult
    func chooseEditor() -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Выбери редактор кода"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return false }
        editorID = id
        return true
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        editorID = defaults.string(forKey: "Pour.Preferences.Editor") ?? "com.microsoft.VSCode"
        terminal = TerminalApplication(rawValue: defaults.string(forKey: Self.terminalKey) ?? "") ?? .automatic
        fileManager = FileManagerApplication(rawValue: defaults.string(forKey: Self.fileManagerKey) ?? "") ?? .automatic
        panelBackground = PanelBackground(rawValue: defaults.string(forKey: Self.panelBackgroundKey) ?? "") ?? .translucent
    }

    var effectiveTerminal: TerminalApplication {
        if terminal == .terminal { return .terminal }
        return TerminalApplication.ghostty.isAvailable ? .ghostty : .terminal
    }

    var effectiveFileManager: FileManagerApplication {
        if fileManager == .finder { return .finder }
        return FileManagerApplication.forkLift.isAvailable ? .forkLift : .finder
    }

    var terminalName: String { effectiveTerminal.title }
    var fileManagerName: String { effectiveFileManager.title }
}
