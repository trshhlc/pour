import AppKit

@MainActor
final class MergeWindow: NSObject, NSWindowDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 440),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let editor = MergeTextView(usingTextLayoutManager: false)
    private let instructions = NSTextField(wrappingLabelWithString:
        "Оставь итоговый текст и убери метки конфликта. Зелёный — твоя правка, оранжевый — исходник, голубой — файл на сервере.")
    private var pending: CheckedContinuation<String, Error>?

    init(path: String, content: String) {
        super.init()
        window.title = "Слияние · " + path
        window.contentMinSize = NSSize(width: 440, height: 280)
        window.isReleasedWhenClosed = false
        window.delegate = self

        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.string = MergeTextView.separateConflictMarkers(in: content)
        editor.highlightConflicts()

        let scroll = MergeScrollView()
        scroll.wantsLayer = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollsDynamically = true
        scroll.borderType = .bezelBorder
        scroll.documentView = editor
        let cancel = NSButton(title: "Отменить обновление", target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        let apply = NSButton(title: "Применить решение", target: self, action: #selector(applyResolution))
        let buttons = NSStackView(views: [cancel, apply])
        let container = NSView()
        window.contentView = container
        for view in [instructions, scroll, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            instructions.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            instructions.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            instructions.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: instructions.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: instructions.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: instructions.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        ])
        window.initialFirstResponder = editor
        window.center()
    }

    func resolve() async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { result in
                pending = result
                window.makeKeyAndOrderFront(nil)
                window.contentView?.layoutSubtreeIfNeeded()
                let marker = (editor.string as NSString).range(of: "<<<<<<< POUR_TASK")
                if marker.location != NSNotFound {
                    editor.setSelectedRange(NSRange(location: marker.location, length: 0))
                    editor.scrollRangeToVisible(marker)
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelEditing() }
        }
    }

    @objc private func applyResolution() {
        let markers = ["<<<<<<< POUR_TASK", "||||||| POUR_BASE", ">>>>>>> POUR_SERVER", "======="]
        if editor.string.components(separatedBy: .newlines).contains(where: markers.contains) {
            instructions.stringValue = "В тексте остались метки конфликта. Удали их и оставь нужные строки."
            window.makeFirstResponder(editor)
            return
        }
        pending?.resume(returning: editor.string)
        pending = nil
        window.close()
    }

    @objc private func cancelEditing() { window.close() }

    func windowWillClose(_ notification: Notification) {
        pending?.resume(throwing: CancellationError())
        pending = nil
    }
}

private final class MergeScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { super.scrollWheel(with: event); return }
        // AppKit supplies pixel deltas for both the fingers and the subsequent momentum phase.
        let clip = contentView
        var bounds = clip.bounds
        bounds.origin.y += clip.isFlipped ? -event.scrollingDeltaY : event.scrollingDeltaY
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(clip)
    }
}
