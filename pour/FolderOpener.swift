import AppKit

@MainActor
enum FolderOpener {
    static var applicationName: String { AppPreferences.shared.fileManagerName }

    static func open(_ directory: URL, preferences: AppPreferences? = nil) async throws {
        guard directory.isFileURL,
              try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError,
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось найти локальную папку."])
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if (preferences ?? .shared).effectiveFileManager == .forkLift,
           let application = FileManagerApplication.forkLift.applicationURL {
            do {
                _ = try await NSWorkspace.shared.open(
                    [directory], withApplicationAt: application, configuration: configuration
                )
                return
            } catch {
                // Finder can still open the folder when ForkLift fails to launch.
            }
        }
        guard let finder = FileManagerApplication.finder.applicationURL else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError,
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось найти Finder для открытия папки."])
        }
        _ = try await NSWorkspace.shared.open(
            [directory], withApplicationAt: finder, configuration: configuration
        )
    }
}
