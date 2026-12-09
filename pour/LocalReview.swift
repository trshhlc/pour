import AppKit
import Foundation

// Compare local files only. Diff receives temporary copies so it doesn't need access to the selected workspace.
nonisolated enum LocalReview {
    static func difference(directory: URL, relativePath: String, operation: String, legacy: Bool = false) throws -> String {
        let before = operation == "create" ? Data() : try read(directory, (legacy ? "rollback/" : "source/") + relativePath)
        let after = operation == "delete" ? Data() : try read(directory, (legacy ? "deploy/" : "patch/") + relativePath)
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
        process.arguments = ["-u", "-L", (legacy ? "rollback/" : "source/") + relativePath, "-L", (legacy ? "deploy/" : "patch/") + relativePath, old.path, new.path]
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

private enum ReviewMode {
    case text, diff, log

    var font: NSFont {
        self == .text ? .systemFont(ofSize: 13) : .monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.labelColor]
    }
}

private extension NSAttributedString.Key {
    static let reviewStripe = NSAttributedString.Key("PourReviewStripe")
}

// Extend the diff tint to the full row, including the space beyond the end of a short line.
private final class ReviewTextView: NSTextView {
    var drawsDiffRows = false

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard drawsDiffRows, let layout = layoutManager, let container = textContainer,
              let storage = textStorage else { return }
        let origin = textContainerOrigin
        let visible = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, range, _ in
            let index = layout.characterIndexForGlyph(at: range.location)
            guard index < storage.length,
                  let tint = storage.attribute(.reviewStripe, at: index, effectiveRange: nil) as? NSColor else { return }
            tint.withAlphaComponent(0.12).setFill()
            NSRect(x: rect.minX, y: origin.y + line.minY, width: rect.width, height: line.height).fill()
        }
    }
}

@MainActor
final class ReviewWindow: NSObject, NSToolbarDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let scroll = NSScrollView()
    private let reader = ReviewTextView(usingTextLayoutManager: false)
    private var mode = ReviewMode.text

    override init() {
        super.init()
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 450, height: 250)
        window.contentView = scroll

        let toolbar = NSToolbar(identifier: "PourReview")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.findBarPosition = .aboveContent
        reader.isEditable = false
        reader.isSelectable = true
        reader.isRichText = false
        reader.usesFindBar = true
        reader.isIncrementalSearchingEnabled = true
        reader.drawsBackground = true
        reader.backgroundColor = .textBackgroundColor
        reader.textContainerInset = NSSize(width: 16, height: 14)
        reader.minSize = .zero
        reader.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        reader.isVerticallyResizable = true
        scroll.documentView = reader
        window.initialFirstResponder = reader
        window.center()
    }

    func show(_ text: String, title: String, isDiff: Bool) {
        open(text, title: title, mode: isDiff ? .diff : .text)
    }

    func showLog(_ text: String, title: String) {
        if mode == .log && window.isVisible && window.title == title {
            updateLog(text, title: title)
            window.makeKeyAndOrderFront(nil)
        } else {
            open(text, title: title, mode: .log)
        }
    }

    // A log update never opens the window or changes its first responder.
    func updateLog(_ text: String, title: String) {
        guard mode == .log, window.isVisible || window.isMiniaturized, let storage = reader.textStorage else { return }
        if window.title != title {
            window.title = title
        }
        let old = storage.string as NSString
        let new = text as NSString
        guard !old.isEqual(to: text) else { return }
        let visible = scroll.documentVisibleRect
        let followingTail = reader.bounds.maxY + scroll.contentView.contentInsets.bottom - visible.maxY < 4
        let selection = reader.selectedRange()
        let dropped = Self.droppedPrefix(old: old, new: new)
        let removedHeight: CGFloat
        if dropped > 0, dropped < old.length, let layout = reader.layoutManager {
            let glyph = layout.glyphIndexForCharacter(at: dropped)
            removedHeight = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        } else {
            removedHeight = 0
        }
        let suffix = new.substring(from: old.length - dropped)

        storage.beginEditing()
        if dropped > 0 { storage.deleteCharacters(in: NSRange(location: 0, length: dropped)) }
        storage.append(NSAttributedString(string: suffix, attributes: mode.attributes))
        storage.endEditing()
        let start = max(0, min(selection.location - dropped, storage.length))
        let end = max(start, min(NSMaxRange(selection) - dropped, storage.length))
        reader.setSelectedRange(NSRange(location: start, length: end - start))
        sizeDocument()
        scrollTo(x: visible.minX, y: followingTail ? reader.bounds.maxY : visible.minY - removedHeight)
    }

    // Workspace can discard old lines while the journal is open. Find the surviving
    // suffix in UTF-16 coordinates so text selections also survive that rotation.
    private static func droppedPrefix(old: NSString, new: NSString) -> Int {
        guard old.length > 0, new.length > 0 else { return old.length }
        if new.range(of: old as String, options: [.anchored, .literal]).location == 0 { return 0 }
        let head = new.substring(with: new.lineRange(for: NSRange(location: 0, length: 0)))
        var cursor = 0
        while cursor < old.length {
            let range = old.range(of: head, options: .literal, range: NSRange(location: cursor, length: old.length - cursor))
            guard range.location != NSNotFound else { break }
            if (range.location == 0 || old.character(at: range.location - 1) == 10),
               new.range(of: old.substring(from: range.location), options: [.anchored, .literal]).location == 0 {
                return range.location
            }
            cursor = NSMaxRange(range)
        }
        return old.length
    }

    private func open(_ text: String, title: String, mode: ReviewMode) {
        self.mode = mode
        window.title = title
        scroll.isFindBarVisible = false
        scroll.hasHorizontalScroller = mode != .text
        reader.drawsDiffRows = mode == .diff
        reader.isHorizontallyResizable = mode != .text
        reader.autoresizingMask = [.width]
        reader.setFrameSize(scroll.contentSize)
        reader.textContainer?.containerSize = NSSize(
            width: mode == .text ? scroll.contentSize.width - 2 * reader.textContainerInset.width : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude)
        reader.textContainer?.widthTracksTextView = mode == .text
        reader.setAccessibilityLabel(mode == .log ? "Журнал операции" : title)

        let rendered = NSMutableAttributedString(string: text, attributes: mode.attributes)
        if mode == .diff {
            Self.highlightDiff(rendered)
        }
        reader.textStorage?.setAttributedString(rendered)
        reader.setSelectedRange(NSRange(location: 0, length: 0))
        sizeDocument()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(reader)
        scrollTo(x: 0, y: mode == .log ? reader.bounds.maxY : 0)
    }

    private func sizeDocument() {
        guard let layout = reader.layoutManager, let container = reader.textContainer else { return }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let inset = reader.textContainerInset
        let viewport = scroll.contentSize
        let width = mode == .text ? viewport.width : max(viewport.width, ceil(used.maxX) + 2 * inset.width)
        let height = max(viewport.height, ceil(max(used.maxY, layout.extraLineFragmentRect.maxY)) + 2 * inset.height)
        reader.setFrameSize(NSSize(width: width, height: height))
    }

    private func scrollTo(x: CGFloat, y: CGFloat) {
        let clip = scroll.contentView
        let requested = NSRect(origin: NSPoint(x: x, y: y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(requested).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private static func highlightDiff(_ result: NSMutableAttributedString) {
        let text = result.string as NSString
        let bold = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        var offset = 0
        var inHunk = false
        while offset < text.length {
            let range = text.lineRange(for: NSRange(location: offset, length: 0))
            let line = text.substring(with: range)
            var foreground: NSColor?
            var stripe: NSColor?
            var isHeader = false
            if line.hasPrefix("diff ") || line.hasPrefix("Index: ") {
                inHunk = false
                foreground = PourColor.cyan.nsColor
                isHeader = true
            } else if line.hasPrefix("@@") {
                inHunk = true
                foreground = .lightGray
                stripe = .lightGray
                isHeader = true
            } else if !inHunk && (line.hasPrefix("--- ") || line.hasPrefix("+++ ")) {
                foreground = PourColor.cyan.nsColor
                stripe = PourColor.cyan.nsColor
                isHeader = true
            } else if line.hasPrefix("+") {
                stripe = PourColor.green.nsColor
                foreground = PourColor.green.nsColor
            } else if line.hasPrefix("-") {
                stripe = PourColor.red.nsColor
                foreground = PourColor.red.nsColor
            } else if line.hasPrefix("\\") {
                foreground = .secondaryLabelColor
            }

            if let foreground { result.addAttribute(.foregroundColor, value: foreground, range: range) }
            if let stripe { result.addAttribute(.reviewStripe, value: stripe, range: range) }
            if isHeader {
                result.addAttribute(.font, value: bold, range: range)
            }
            offset = NSMaxRange(range)
        }
    }

    private static let findItem = NSToolbarItem.Identifier("pour.review.find")
    private static let copyItem = NSToolbarItem.Identifier("pour.review.copy")
    private static let saveItem = NSToolbarItem.Identifier("pour.review.save")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.findItem, Self.copyItem, Self.saveItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let title: String, icon: String, key: String, action: Selector
        switch id {
        case Self.findItem:
            (title, icon, key, action) = ("Найти", "magnifyingglass", "f", #selector(findText(_:)))
        case Self.copyItem:
            (title, icon, key, action) = ("Скопировать всё", "doc.on.doc", "", #selector(copyAll))
        case Self.saveItem:
            (title, icon, key, action) = ("Сохранить как…", "square.and.arrow.down", "s", #selector(save))
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        let image = NSImage(systemSymbolName: icon, accessibilityDescription: title) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = [.command]
        button.setAccessibilityLabel(title)
        item.view = button
        item.label = title
        item.toolTip = title
        return item
    }

    @objc private func findText(_ sender: NSButton) {
        sender.tag = NSTextFinder.Action.showFindInterface.rawValue
        reader.performTextFinderAction(sender)
    }

    @objc private func copyAll() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(reader.string, forType: .string)
    }

    @objc private func save() {
        guard window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let name = (window.title as NSString).lastPathComponent
        switch mode {
        case .log: panel.nameFieldStringValue = name + ".log"
        case .diff: panel.nameFieldStringValue = name.hasSuffix(".diff") ? name : name + ".diff"
        case .text: panel.nameFieldStringValue = name
        }
        let contents = reader.string
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try contents.write(to: url, atomically: true, encoding: .utf8) }
            catch { _ = self?.window.presentError(error) }
        }
    }
}
