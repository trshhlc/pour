import AppKit

@MainActor
enum FolderOpener {
    static var applicationName: String {
        forkLiftURL == nil ? "Finder" : "ForkLift"
    }

    static func open(_ directory: URL) async throws {
        guard directory.isFileURL,
              try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError,
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось найти локальную папку."])
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let application = forkLiftURL {
            do {
                _ = try await NSWorkspace.shared.open(
                    [directory], withApplicationAt: application, configuration: configuration
                )
                return
            } catch {
                // Finder can still open the folder when ForkLift fails to launch.
            }
        }
        guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError,
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось найти Finder для открытия папки."])
        }
        _ = try await NSWorkspace.shared.open(
            [directory], withApplicationAt: finder, configuration: configuration
        )
    }

    private static var forkLiftURL: URL? {
        for identifier in ["com.binarynights.ForkLift", "com.binarynights.forklift-setapp"] {
            if let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                return application
            }
        }
        return nil
    }
}
