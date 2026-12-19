import AppKit
import SwiftUI

/// Minimal Settings window (⌘,): General options.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    convenience init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 230),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Settings"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SettingsView())
        w.center()
        self.init(window: w)
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

struct SettingsView: View {
    @AppStorage("showMenuBar") private var showMenuBar = true
    @State private var fontSize = Double(TerminalFonts.shared.size)

    var body: some View {
        Form {
            Section("General") {
                Toggle("Show in menu bar", isOn: $showMenuBar)
                    .onChange(of: showMenuBar) { (NSApp.delegate as? AppDelegate)?.updateStatusItem() }
                Stepper(value: $fontSize, in: 8...32, step: 1) {
                    Text(verbatim: "Terminal font size: \(Int(fontSize)) pt")
                }
                .onChange(of: fontSize) { TerminalFonts.shared.setSize(CGFloat(fontSize)) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .onReceive(NotificationCenter.default.publisher(for: TerminalFonts.changed)) { _ in
            fontSize = Double(TerminalFonts.shared.size)
        }
    }
}
