import AppKit
import SwiftUI

// A borderless window needs to opt in to keyboard focus for SwiftUI controls.
@MainActor
private final class SidebarWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class PanelWindowController: NSObject {
    private let window: NSWindow
    private let width: CGFloat = 200

    init(rootView: ContentView) {
        window = SidebarWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "@pour 🪽"
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.autorecalculatesKeyViewLoop = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.hasShadow = true

        // The compositor samples the desktop and windows behind this one.
        let backdrop = NSVisualEffectView()
        backdrop.material = .fullScreenUI
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.maskImage = Self.roundedMask(radius: 20)
        window.contentView = backdrop

        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.sceneBridgingOptions = []
        host.frame = backdrop.bounds
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.3).cgColor
        host.layer?.cornerRadius = 20
        host.layer?.masksToBounds = true
        backdrop.addSubview(host)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenConfigurationChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    func show() {
        align(to: window.isVisible ? window.screen : NSScreen.main)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func screenConfigurationChanged() {
        align(to: window.screen)
    }

    private func align(to target: NSScreen?) {
        guard let screen = target ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let panelWidth = min(width, visible.width)
        let frame = NSRect(
            x: visible.maxX - panelWidth, y: visible.minY,
            width: panelWidth, height: visible.height
        )
        if window.frame != frame {
            window.setFrame(frame, display: true)
        }
    }

    // AppKit uses the mask's alpha for both the effect and its window shadow.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = 2 * radius + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }
}
