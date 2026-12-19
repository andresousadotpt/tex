import AppKit
import SwiftUI

extension View {
    /// Runs `action` on a middle-button (mouse 3) click. Other clicks, scrolls and context
    /// menus pass through to the view underneath.
    func onMiddleClick(_ action: @escaping () -> Void) -> some View {
        overlay(MiddleClickCatcher(action: action))
    }
}

private struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ v: CatcherView, context: Context) { v.action = action }

    final class CatcherView: NSView {
        var action: (() -> Void)?
        private var pressed = false

        /// Takes part in hit testing only for middle-button events, so everything else
        /// reaches the SwiftUI view below.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent, e.buttonNumber == 2,
                  e.type == .otherMouseDown || e.type == .otherMouseUp else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 { pressed = true } else { super.otherMouseDown(with: event) }
        }

        /// Fires on release inside the view, like a normal click.
        override func otherMouseUp(with event: NSEvent) {
            guard event.buttonNumber == 2 else { super.otherMouseUp(with: event); return }
            defer { pressed = false }
            if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
        }
    }
}
