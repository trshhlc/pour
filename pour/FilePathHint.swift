import AppKit
import SwiftUI

struct FilePathHint: NSViewRepresentable {
    let path: String
    let hovered: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.update(path: path, hovered: hovered)
    }
    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.hide() }

    final class Anchor: NSView {
        private var pending: Task<Void, Never>?
        private var hint: NSWindow?
        private var path: String?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(path: String, hovered: Bool) {
            guard hovered else { hide(); return }
            guard self.path != path else { return }
            hide()
            self.path = path
            pending = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                self?.show(path)
            }
        }

        private func show(_ path: String) {
            guard let owner = window, let screen = owner.screen, !visibleRect.isEmpty else { return }
            let row = owner.convertToScreen(convert(visibleRect, to: nil))
            guard row.contains(NSEvent.mouseLocation) else { return }
            let available = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            let left = owner.frame.minX - available.minX - 6
            let right = available.maxX - owner.frame.maxX - 6
            let widthLimit = min(460, max(left, right))
            guard widthLimit > 50 else { return }

            let label = NSTextField(wrappingLabelWithString: path)
            label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            label.textColor = .labelColor
            label.lineBreakMode = .byCharWrapping
            let natural = label.intrinsicContentSize.width
            let width = min(widthLimit, ceil(natural) + 20)
            guard let cell = label.cell else { return }
            let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - 20, height: .greatestFiniteMagnitude))
            let height = ceil(size.height) + 14
            let x = left >= right ? owner.frame.minX - width - 6 : owner.frame.maxX + 6
            let y = max(available.minY, min(row.midY - height / 2, available.maxY - height))
            let bubble = NSWindow(contentRect: NSRect(x: x, y: y, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            bubble.isReleasedWhenClosed = false
            bubble.ignoresMouseEvents = true
            bubble.isOpaque = false
            bubble.backgroundColor = .clear
            bubble.hasShadow = true
            bubble.appearance = NSAppearance(named: .darkAqua)
            let background = NSVisualEffectView()
            background.material = .popover
            background.state = .active
            background.wantsLayer = true
            background.layer?.cornerRadius = 7
            background.layer?.masksToBounds = true
            bubble.contentView = background
            label.frame = NSRect(x: 10, y: 7, width: width - 20, height: height - 14)
            background.addSubview(label)
            hint = bubble
            owner.addChildWindow(bubble, ordered: .above)
        }

        func hide() {
            pending?.cancel()
            pending = nil
            if let hint { hint.parent?.removeChildWindow(hint) }
            hint?.orderOut(nil)
            hint = nil
            path = nil
        }
    }
}
