import AppKit

final class MergeTextView: NSTextView {
    override func didChangeText() {
        super.didChangeText()
        highlightConflicts()
    }

    func highlightConflicts() {
        guard let layoutManager else { return }
        let content = string as NSString
        let all = NSRange(location: 0, length: content.length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)

        var tint: NSColor?
        var start = 0
        var cursor = 0

        func paint(until end: Int) {
            guard let tint, end > start else { return }
            let range = NSRange(location: start, length: end - start)
            layoutManager.addTemporaryAttributes([.foregroundColor: tint,
                                                  .backgroundColor: tint.withAlphaComponent(0.12)],
                                                 forCharacterRange: range)
        }

        while cursor < content.length {
            var next = 0
            var lineEnd = 0
            content.getLineStart(nil, end: &next, contentsEnd: &lineEnd,
                                 for: NSRange(location: cursor, length: 0))
            // All diff3 delimiters fit in 19 UTF-16 units. Skip allocating ordinary long lines.
            if lineEnd - cursor <= 19 {
                let line = content.substring(with: NSRange(location: cursor, length: lineEnd - cursor))
                switch line {
                case "<<<<<<< POUR_TASK":
                    paint(until: cursor)
                    start = cursor
                    tint = PourColor.green.nsColor
                case "||||||| POUR_BASE" where tint != nil:
                    paint(until: cursor)
                    start = cursor
                    tint = PourColor.orange.nsColor
                case "=======" where tint != nil:
                    paint(until: cursor)
                    start = cursor
                    tint = PourColor.cyan.nsColor
                case ">>>>>>> POUR_SERVER" where tint != nil:
                    paint(until: next)
                    tint = nil
                default: break
                }
            }
            cursor = next
        }
        paint(until: cursor)
    }
}
