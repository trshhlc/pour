import AppKit
import Foundation

// Compare local files only. Diff receives temporary copies so it doesn't need access to the selected workspace.
nonisolated enum LocalReview {
    static func difference(directory: URL, relativePath: String, operation: String) throws -> String {
        let before = operation == "create" ? Data() : try read(directory, "source/" + relativePath)
        let after = operation == "delete" ? Data() : try read(directory, "patch/" + relativePath)
        guard before != after else { return "Исходная и подготовленная версии совпадают." }
        guard !before.contains(0), !after.contains(0),
              String(data: before, encoding: .utf8) != nil, String(data: after, encoding: .utf8) != nil else {
            return "Содержимое двоичных файлов отличается.\nДо: \(before.count) байт\nПосле: \(after.count) байт"
        }

        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let old = temp.appendingPathComponent("before"), new = temp.appendingPathComponent("after")
        try before.write(to: old)
        try after.write(to: new)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        process.arguments = ["-u", "-L", "source/" + relativePath, "-L", "patch/" + relativePath, old.path, new.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: output, as: UTF8.self)
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw ReviewError(text.isEmpty ? "Не удалось сравнить файлы." : text)
        }
        return text
    }

    static func textFile(_ directory: URL, _ name: String) throws -> String {
        let data = try read(directory, name)
        guard let text = String(data: data, encoding: .utf8) else { throw ReviewError("Файл сохранён в другой кодировке.") }
        return text
    }

    private static func read(_ directory: URL, _ relative: String) throws -> Data {
        let parts = relative.components(separatedBy: "/")
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw ReviewError("Путь выходит за пределы папки задачи.")
        }
        var file = directory
        for part in parts {
            file.appendPathComponent(part)
            if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw ReviewError("В пути встречается символическая ссылка.")
            }
        }
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ReviewError("Ожидался обычный файл.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let limit = 512 * 1024
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ReviewError("Для просмотра файла больше 512 КБ открой его в редакторе.") }
        return data
    }
}

private nonisolated struct ReviewError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

@MainActor
final class ReviewWindow {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    private let textView = NSTextView()

    init() {
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 16, height: 14)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        scroll.documentView = textView
        window.contentView = scroll
        window.center()
    }

    func show(_ text: String, title: String, isDiff: Bool) {
        window.title = title
        let font = isDiff ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : NSFont.systemFont(ofSize: 13)
        let result = NSMutableAttributedString()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            var color = NSColor.labelColor
            if isDiff {
                if line.hasPrefix("+") { color = .systemGreen }
                if line.hasPrefix("-") { color = .systemRed }
                if line.hasPrefix("@@") { color = .secondaryLabelColor }
            }
            result.append(NSAttributedString(string: (index == 0 ? "" : "\n") + line,
                                             attributes: [.font: font, .foregroundColor: color]))
        }
        textView.textStorage?.setAttributedString(result)
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        window.makeKeyAndOrderFront(nil)
    }
}
