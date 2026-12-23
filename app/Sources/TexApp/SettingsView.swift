import AppKit
import SwiftUI

/// Settings window (⌘,): General (opens first), texd, Appearance, Terminal, Shortcuts. Follows design/tex-v2-0{6,7,8}-settings-*.png.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    convenience init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Settings"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.backgroundColor = Theme.windowBG
        w.appearance = Appearance.shared.nsAppearance
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 760, height: 460)
        let root = NSView()
        root.wantsLayer = true
        let host = NSHostingView(rootView: SettingsView())
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        w.contentView = root
        Appearance.refresh(window: w, content: root)
        w.center()
        w.setFrameAutosaveName("TexSettings")
        self.init(window: w)
        w.delegate = self
        NotificationCenter.default.addObserver(forName: Appearance.changed, object: nil, queue: .main) { [weak w, weak root] _ in
            if let w, let root { Appearance.refresh(window: w, content: root) }
        }
    }

    /// Opening Settings always lands on General unless a caller asks for a page.
    func present(page: SettingsPage = .general) {
        SettingsPage.pending = page // read on first appearance, before the view observes
        NotificationCenter.default.post(name: SettingsPage.show, object: page)
        NSApp.setActivationPolicy(.regular) // "Menu bar only" shows the Dock icon while a window is open
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ n: Notification) {
        KeyRecorder.shared.stop()
        DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.updateActivationPolicy() }
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, texd, appearance, terminal, shortcuts, integrations, notifications
    static let show = Notification.Name("TexSettingsShowPage")
    static var pending: SettingsPage?
    var id: String { rawValue }

    var title: String {
        switch self {
        case .texd: return "texd"
        case .general: return "General"
        case .appearance: return "Appearance"
        case .terminal: return "Terminal"
        case .shortcuts: return "Shortcuts"
        case .integrations: return "Integrations"
        case .notifications: return "Notifications"
        }
    }

    /// Words the sidebar search matches, besides the title.
    var keywords: [String] {
        switch self {
        case .texd: return ["daemon", "server", "socket", "log", "stop", "restart", "pid", "engine", "panes"]
        case .appearance: return ["theme", "colors", "colours", "rex", "glass", "classic", "blend", "tint", "interface style", "light", "dark", "auto", "colour scheme", "color scheme", "translucent", "blur",
                                  "contrast", "selection", "corners", "padding", "dim", "unfocused", "opacity",
                                  "focus follows mouse", "hover", "pointer", "autobalance", "balance", "splits", "even",
                                  "highlight", "active pane", "border", "accent"]
        case .general: return ["menu bar", "status", "dock", "app icon", "menu bar only", "dock only", "login", "open at login",
                                "launch", "startup", "start", "window", "updates", "check for updates", "sparkle", "version", "full disk access", "privacy", "permissions", "files", "folders"]
        case .terminal: return ["font", "size", "weight", "spacing", "line height", "ligatures", "cursor", "blink", "bar",
                                "underline", "block", "thickness", "smooth", "shader", "trail", "glow", "option", "meta", "alt",
                                "keyboard", "text editing", "word", "compose", "left", "right", "selection",
                                "copy on selection", "clipboard", "new sessions", "default folder", "directory",
                                "working directory", "shell", "login shell", "command"]
        case .notifications: return ["program activity", "alerts", "banner", "dock", "badge", "sound", "bell", "done",
                                     "finished", "attention", "error", "exit", "activity", "sidebar", "agents"]
        case .shortcuts: return ["keys", "keyboard", "bindings", "hotkeys"] + ShortcutStore.shared.actions.map(\.title)
        case .integrations: return ["agents", "coding agents", "claude", "claude code", "codex", "opencode", "hooks", "resume", "restart",
                                    "reboot", "conversation", "session"]
        }
    }

    func matches(_ q: String) -> Bool {
        let q = q.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        return ([title] + keywords).contains { $0.lowercased().contains(q) }
    }
}

// MARK: - root

struct SettingsView: View {
    @State private var page: SettingsPage = .general
    @State private var search = ""

    private var visiblePages: [SettingsPage] { SettingsPage.allCases.filter { $0.matches(search) } }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(page: $page, search: $search, pages: visiblePages)
                .frame(width: 212)
            content
                .padding([.top, .bottom, .trailing], 8)
        }
        .background(Color.texWindow)
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 460)
        .onChange(of: search) {
            if let first = visiblePages.first, !visiblePages.contains(page) { page = first }
        }
        .onAppear { if let p = SettingsPage.pending { page = p } }
        .onReceive(NotificationCenter.default.publisher(for: SettingsPage.show)) { n in
            if let p = n.object as? SettingsPage { search = ""; page = p }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack {
                Text(page.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.texPrimary)
                Spacer()
                if page == .shortcuts { RestoreDefaultsButton() }
            }
            .padding(.horizontal, 24)
            .frame(height: 47)
            Rectangle().fill(Color.texDivider).frame(height: 1)
            ScrollView {
                Group {
                    switch page {
                    case .texd: TexdPage()
                    case .general: GeneralPage()
                    case .appearance: AppearancePage()
                    case .terminal: TerminalPage()
                    case .shortcuts: ShortcutsPage()
                    case .integrations: IntegrationsPage()
                    case .notifications: NotificationsPage()
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.texCard)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Color.texBorder))
    }
}

// MARK: - sidebar

private struct SettingsSidebar: View {
    @Binding var page: SettingsPage
    @Binding var search: String
    let pages: [SettingsPage]
    private let model = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 44) // traffic lights
            SearchField(placeholder: "Search settings", text: $search)
                .padding(.bottom, 10)
            if pages.contains(.texd) {
                texdRow
                Rectangle().fill(Color.texDivider).frame(height: 1)
                    .padding(.horizontal, 10).padding(.vertical, 8)
            }
            ForEach(pages.filter { $0 != .texd }) { p in
                SidebarRow(selected: page == p, action: { page = p }) {
                    PageIcon(page: p, size: 18)
                    Text(p.title).font(.system(size: 12.5, weight: page == p ? .semibold : .regular))
                        .foregroundStyle(page == p ? Color.texBright : Color.texRow)
                    Spacer()
                }
                .frame(height: 30)
            }
            if pages.isEmpty {
                Text("No results").font(.system(size: 12)).foregroundStyle(Color.texMuted).padding(.leading, 10)
            }
            Spacer()
            Text("Tex \(appVersion)").font(.system(size: 11)).foregroundStyle(Color.texFaint)
                .padding(.leading, 10).padding(.bottom, 14)
        }
        .padding(.horizontal, 10)
    }

    private var texdRow: some View {
        SidebarRow(selected: page == .texd, action: { page = .texd }) {
            PageIcon(page: .texd, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("texd").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.texPrimary)
                Text(healthText).font(.system(size: 11)).foregroundStyle(Color.texMuted)
            }
            Spacer()
            Circle().fill(healthColor).frame(width: 6, height: 6).padding(.trailing, 6)
        }
        .frame(height: 40)
    }

    private var healthText: String {
        switch model.health {
        case .running: return "Running"
        case .notRunning: return "Stopped"
        case .reconnecting: return "Connecting…"
        }
    }
    private var healthColor: Color {
        switch model.health {
        case .running: return .texGreen
        case .notRunning: return .texRed
        case .reconnecting: return .texAccent
        }
    }
}

var appVersion: String {
    (Bundle.main.infoDictionary?["TexVersion"] ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"]) as? String ?? "0.1.0-dev"
}

private struct SidebarRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { content }
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.texRowSelected : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PageIcon: View {
    let page: SettingsPage
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27)
                .fill((page == .texd ? Color.texBorder : Color.texPaletteSelected))
            switch page {
            case .texd:
                Image(nsImage: Logo.mark).resizable().scaledToFit().frame(height: size * 0.75)
            case .appearance:
                Image(systemName: "paintpalette").font(.system(size: size * 0.55)).foregroundStyle(Color.texSecondary)
            case .general:
                Image(systemName: "gearshape").font(.system(size: size * 0.6)).foregroundStyle(Color.texSecondary)
            case .terminal:
                Text(">_").font(.custom("JetBrains Mono", size: size * 0.45).bold()).foregroundStyle(Color.texSecondary)
            case .shortcuts:
                Image(systemName: "command").font(.system(size: size * 0.55)).foregroundStyle(Color.texSecondary)
            case .integrations:
                Image(systemName: "puzzlepiece.extension").font(.system(size: size * 0.5)).foregroundStyle(Color.texSecondary)
            case .notifications:
                Image(systemName: "bell").font(.system(size: size * 0.55)).foregroundStyle(Color.texSecondary)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct SearchField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.texMuted)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Color.texPrimary)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.texMuted)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.texField))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.texControl))
    }
}

// MARK: - building blocks

private struct SectionTitle: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.texRow)
            .padding(.top, 6)
    }
}

/// Rounded group of rows with hairline dividers between them.
private struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { i, v in
                    if i > 0 { Rectangle().fill(Color.texDivider).frame(height: 1) }
                    v
                }
            }
        }
        .background(Color.texGroup)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.texBorder))
    }
}

private struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var height: CGFloat? = nil
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12.5)).foregroundStyle(Color.texRow)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Color.texMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14)
        .frame(minHeight: height ?? (subtitle == nil ? 40 : 58))
    }
}

private struct Footnote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Color.texMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TexToggleStyle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        Button { withAnimation(.easeOut(duration: 0.12)) { c.isOn.toggle() } } label: {
            ZStack(alignment: c.isOn ? .trailing : .leading) {
                Capsule().fill(c.isOn ? Color.texAccent : Color.texStrong)
                Circle().fill(.white).frame(width: 14, height: 14).padding(2)
            }
            .frame(width: 30, height: 18)
        }
        .buttonStyle(.plain)
    }
}

private struct PillButton: View {
    let title: String
    var destructive = false
    var accent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(destructive ? Color.texRed : accent ? Color.texAccent : Color.texPrimary)
                .padding(.horizontal, 12).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(destructive ? Color.texDangerFill : Color.texControl))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LinkButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.texAccent)
        }.buttonStyle(.plain)
    }
}

private struct Segmented<T: Hashable>: View {
    let options: [T]
    let label: (T) -> String
    @Binding var selection: T
    /// Optional small glyph before each label.
    var icon: ((T, Bool) -> AnyView)? = nil

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                Button { selection = o } label: {
                    HStack(spacing: 5) {
                        if let icon { icon(o, o == selection) }
                        Text(label(o))
                    }
                        .font(.system(size: 11.5))
                        .foregroundStyle(o == selection ? Color.texBright : Color.texSecondary)
                        .padding(.horizontal, 10).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(o == selection ? Color.texStrong : .clear))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.texField))
    }
}

/// Slider with step tick marks and a value readout, for a SettingsRow.
private struct ValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let readout: (Double) -> String

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: $value, in: range, step: step)
                .tint(Color.texAccent)
                .controlSize(.small)
                .frame(width: 150)
            Text(readout(value))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Color.texPrimary)
                .frame(width: 42, alignment: .trailing)
        }
    }
}

/// Pop-up menu picker in the settings style.
private struct MenuPicker<T: Hashable & Identifiable>: View {
    let options: [T]
    let label: (T) -> String
    @Binding var selection: T
    var width: CGFloat = 130

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options) { Text(label($0)).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: width)
    }
}

/// Binding to one terminal appearance setting; writes go through `TerminalAppearance.update`.
private func look<V>(_ kp: WritableKeyPath<TerminalAppearanceSettings, V>) -> Binding<V> {
    Binding(get: { TerminalAppearance.shared.settings[keyPath: kp] },
            set: { v in TerminalAppearance.shared.update { $0[keyPath: kp] = v } })
}

private func px(_ v: Double) -> String {
    v == v.rounded() ? "\(Int(v))px" : String(format: "%.1fpx", v)
}

// MARK: - texd

private struct TexdPage: View {
    private let model = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusCard
            SectionTitle("Details")
            SettingsGroup {
                SettingsRow(title: "Socket", height: 38) {
                    Text(Fmt.tildePath(texSocketPath())).font(.custom("JetBrains Mono", size: 11)).foregroundStyle(Color.texSecondary)
                        .lineLimit(1).truncationMode(.middle)
                    LinkButton(title: "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("unix://" + texSocketPath(), forType: .string)
                    }
                }
                SettingsRow(title: "Log", height: 38) {
                    Text(Fmt.tildePath(StatusMenuController.logPath)).font(.custom("JetBrains Mono", size: 11)).foregroundStyle(Color.texSecondary)
                        .lineLimit(1).truncationMode(.middle)
                    LinkButton(title: "Open") { DaemonActions.openLog() }
                }
                SettingsRow(title: "Engine", height: 38) { value(model.status?.engine ?? model.hello?.engine ?? "—") }
                SettingsRow(title: "Sessions", height: 38) { value(model.isConnected ? "\(model.sessions.count)" : "—") }
                SettingsRow(title: "Panes", height: 38) { value(panesText) }
            }
            Footnote("Shells keep running when you quit Tex or restart texd. Stopping texd ends them; they come back with their output when it starts again.")
        }
    }

    private func value(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(Color.texSecondary)
    }

    private var panesText: String {
        guard model.isConnected else { return "—" }
        let running = model.runningPanes
        let exited = model.status?.panesExited ?? model.allPanes.filter { !$0.isRunning }.count
        return exited > 0 ? "\(running) running · \(exited) exited" : "\(running) running"
    }

    private var statusCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.texBorder)
                Image(nsImage: Logo.mark).resizable().scaledToFit().frame(height: 30)
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("texd").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.texBright)
                    if let v = model.hello?.daemonVersion ?? model.status?.version {
                        Text(v).font(.custom("JetBrains Mono", size: 11)).foregroundStyle(Color.texMuted)
                    }
                }
                HStack(spacing: 6) {
                    Circle().fill(model.isConnected ? Color.texGreen : Color.texRed).frame(width: 7, height: 7)
                    Text(statusLine).font(.system(size: 12)).foregroundStyle(Color.texSecondary)
                }
            }
            Spacer()
            if model.isConnected {
                PillButton(title: "Restart…") { DaemonActions.confirmRestart() }
                PillButton(title: "Stop…", destructive: true) { DaemonActions.confirmStop() }
            } else {
                PillButton(title: "Start texd", accent: true) { model.startDaemon() }
                    .disabled(!model.userStopped && !model.daemonMissing)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 76)
        .background(Color.texGroup)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.texBorder))
    }

    private var statusLine: String {
        switch model.health {
        case .running:
            var parts = ["Running"]
            if let pid = model.status?.pid ?? model.hello?.pid { parts.append("pid \(pid)") }
            if let d = Fmt.date(model.status?.startedAt ?? model.hello?.startedAt) {
                parts.append("up " + Fmt.duration(model.now.timeIntervalSince(d)))
            }
            return parts.joined(separator: " · ")
        case .notRunning: return model.userStopped ? "Stopped" : "Not running"
        case .reconnecting: return "Connecting…"
        }
    }
}

/// Daemon actions shared by the menu bar extra and Settings.
enum DaemonActions {
    static func openLog() {
        let p = StatusMenuController.logPath
        let url = URL(fileURLWithPath: p)
        if FileManager.default.fileExists(atPath: p) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private static func confirm(_ title: String, _ button: String, _ info: String) -> Bool {
        NSApp.activate()
        let a = NSAlert()
        a.icon = Logo.appIcon
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button).hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    private static var panesPhrase: String {
        let n = AppModel.shared.totalPanes
        return "All \(n) pane\(n == 1 ? "" : "s")"
    }

    static func confirmStop() {
        guard confirm("Stop texd?", "Stop texd",
                      "\(panesPhrase) will be stopped. Tex will not restart texd until you start it again.") else { return }
        AppModel.shared.shutdownDaemon {}
    }

    /// Restarts texd in place from this version of Tex: every pane keeps running
    /// (PROTOCOL.md "Restarting texd"). Shared by Settings and the menu bar extra.
    static func confirmRestart() {
        NSApp.activate()
        let a = NSAlert()
        a.icon = Logo.appIcon
        a.messageText = "Restart texd?"
        a.informativeText = "Every shell and program keeps running, with its output. "
            + "texd reloads from this version of Tex."
        a.addButton(withTitle: "Restart texd")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let model = AppModel.shared
        model.restartDaemon { reason in
            guard let reason else { return }
            // Nothing changed. Offer the old way, which ends the panes' programs.
            guard confirm("texd can’t restart in place", "Stop and Start texd",
                          "\(reason)\n\nStop and start it instead? The programs running in "
                          + "\(panesPhrase.lowercased()) end.") else { return }
            model.shutdownDaemon {
                // Give the old daemon a moment to remove its socket before reconnecting.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.startDaemon() }
            }
        }
    }
}

// MARK: - general

// MARK: - appearance

private struct AppearancePage: View {
    private let appearance = Appearance.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Theme")
            HStack(spacing: 14) {
                ForEach(TexTheme.all) { t in
                    ThemeCard(theme: t.resolved(scheme: appearance.scheme, systemIsDark: Appearance.systemIsDark),
                              selected: appearance.theme == t) { appearance.theme = t }
                }
            }
            Footnote("Colours the window, the sidebar and every terminal, including panes in other windows and the tex CLI.")
            SettingsGroup {
                SettingsRow(title: "Colour scheme",
                            subtitle: "Auto follows macOS. Rex has a light version; Tex stays dark.") {
                    MenuPicker(options: ColourScheme.allCases, label: \.label,
                               selection: Binding(get: { appearance.scheme }, set: { appearance.scheme = $0 }))
                }
            }
            .padding(.top, 6)
            SectionTitle("Interface style").padding(.top, 10)
            HStack(spacing: 14) {
                ForEach(InterfaceStyle.allCases) { st in
                    StyleTile(style: st, theme: appearance.active, selected: appearance.style == st) { appearance.style = st }
                }
            }
            Footnote("Glass lets the desktop show through, blurred, behind translucent panes. Blend tints the blurred desktop behind the window and sidebar with the theme, and keeps panes solid.")
            TerminalLookSections().padding(.top, 10)
        }
    }
}

/// Appearance › Text, Layout and Panes: how terminals are drawn (all app-side).
private struct TerminalLookSections: View {
    var body: some View {
        let s = TerminalAppearance.shared.settings
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Text")
            SettingsGroup {
                SettingsRow(title: "Improve text contrast",
                            subtitle: "Lightens or darkens text that is hard to read on its background.") {
                    Toggle("", isOn: look(\.improveContrast)).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Minimum contrast") {
                    ValueSlider(value: look(\.minimumContrast), range: TerminalAppearanceSettings.minimumContrastRange,
                                step: 0.5) { String(format: "%.1f", $0) }
                        .disabled(!s.improveContrast).opacity(s.improveContrast ? 1 : 0.5)
                }
                SettingsRow(title: "Rounded selection corners") {
                    Toggle("", isOn: look(\.selectionRounded)).toggleStyle(TexToggleStyle())
                }
            }
            SectionTitle("Padding").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "Horizontal") {
                    ValueSlider(value: look(\.paddingX), range: TerminalAppearanceSettings.paddingXRange, step: 1, readout: px)
                }
                SettingsRow(title: "Vertical") {
                    ValueSlider(value: look(\.paddingY), range: TerminalAppearanceSettings.paddingYRange, step: 1, readout: px)
                }
            }
            SectionTitle("Panes").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "Dim unfocused panes",
                            subtitle: "Fades every pane but the focused one when a session shows more than one.") {
                    Toggle("", isOn: look(\.dimUnfocused)).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Unfocused opacity") {
                    ValueSlider(value: look(\.fadedPaneOpacity), range: TerminalAppearanceSettings.fadedOpacityRange,
                                step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                        .disabled(!s.dimUnfocused).opacity(s.dimUnfocused ? 1 : 0.5)
                }
            }
            PaneBehaviorSections()
        }
    }
}

/// Binding to one pane behaviour setting; writes go through `PaneBehavior.update`.
private func behavior<V>(_ kp: WritableKeyPath<PaneBehaviorSettings, V>) -> Binding<V> {
    Binding(get: { PaneBehavior.shared.settings[keyPath: kp] },
            set: { v in PaneBehavior.shared.update { $0[keyPath: kp] = v } })
}

/// Appearance › Active Pane and Splits & Focus (Rex's Interface pane behaviour; app-side).
private struct PaneBehaviorSections: View {
    var body: some View {
        let b = PaneBehavior.shared.settings
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Active pane").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "Highlight active pane",
                            subtitle: "Draws an accent edge around the focused pane when a window shows more than one.") {
                    Toggle("", isOn: behavior(\.highlightActivePane)).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Highlight opacity") {
                    ValueSlider(value: behavior(\.highlightOpacity), range: PaneBehaviorSettings.highlightOpacityRange,
                                step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                        .disabled(!b.highlightActivePane).opacity(b.highlightActivePane ? 1 : 0.5)
                }
            }
            SectionTitle("Splits & Focus").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "Focus follows mouse", subtitle: "Focus a pane when the pointer moves over it.") {
                    Toggle("", isOn: behavior(\.focusFollowsMouse)).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Autobalance splits",
                            subtitle: "Evens out a window's panes when one opens or closes. Dragged dividers stay put.") {
                    Toggle("", isOn: behavior(\.autobalanceSplits)).toggleStyle(TexToggleStyle())
                }
            }
        }
    }
}

/// A small picture of the main window in a theme's colours.
private struct ThemeCard: View {
    let theme: TexTheme
    let selected: Bool
    let action: () -> Void

    private func c(_ h: String) -> Color { Color(NSColor(hex: h) ?? .gray) }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<4, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(i == 1 ? c(theme.textRow) : c(theme.textMuted))
                                .frame(width: i == 0 ? 22 : 30, height: 3)
                                .padding(.vertical, 2).padding(.horizontal, 3)
                                .background(RoundedRectangle(cornerRadius: 3).fill(i == 1 ? c(theme.rowSelected) : .clear))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 10).padding(.leading, 3)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 3) {
                            Text(">").foregroundStyle(c(theme.ansi[2]))
                            Text("ls").foregroundStyle(c(theme.termFg))
                        }
                        HStack(spacing: 5) {
                            Text("src").foregroundStyle(c(theme.ansi[4]))
                            Text("run").foregroundStyle(c(theme.ansi[1]))
                            Text("go").foregroundStyle(c(theme.ansi[3]))
                        }
                        RoundedRectangle(cornerRadius: 1).fill(c(theme.termCursor)).frame(width: 5, height: 8)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 7.5, design: .monospaced))
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 4).fill(c(theme.termBg)))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(c(theme.cardBorder)))
                    .padding([.vertical, .trailing], 4)
                }
                .frame(width: 150, height: 86)
                .background(RoundedRectangle(cornerRadius: 8).fill(c(theme.windowBG)))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.texAccent : Color.texBorder, lineWidth: selected ? 2 : 1))
                Text(theme.name)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.texBright : Color.texSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Classic / Glass / Blend tile: a pane over a wallpaper, solid, see-through, or solid on a tinted blur.
private struct StyleTile: View {
    let style: InterfaceStyle
    let theme: TexTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.11, green: 0.36, blue: 0.75), Color(red: 0.05, green: 0.15, blue: 0.42),
                                            Color(red: 0.16, green: 0.45, blue: 0.85)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(Color.black.opacity(0.55)).frame(width: 46, height: 46).offset(x: 14, y: 8)
                    if style == .blend {
                        // The theme's tint over the blurred desktop, behind a solid pane.
                        Rectangle().fill(.ultraThinMaterial)
                        Rectangle().fill(Color(NSColor(hex: theme.windowBG) ?? .black).opacity(0.7))
                    }
                    let card = Color(NSColor(hex: theme.cardBG) ?? .black)
                    RoundedRectangle(cornerRadius: 7)
                        .fill(style == .glass ? card.opacity(0.5) : card)
                        .background(style == .glass ? AnyView(RoundedRectangle(cornerRadius: 7).fill(.ultraThinMaterial)) : AnyView(EmptyView()))
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(style == .glass ? Color.white.opacity(0.28) : Color(NSColor(hex: theme.cardBorder) ?? .gray)))
                        .padding(12)
                }
                .frame(width: 96, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? Color.texAccent : Color.texBorder, lineWidth: selected ? 2 : 1))
                Text(style.label)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.texBright : Color.texSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct GeneralPage: View {
    @AppStorage(GeneralPrefs.appIconKey) private var appIcon: AppIconVisibility = .dockAndMenuBar
    @AppStorage(GeneralPrefs.showWindowAtLaunchKey) private var showWindowAtLaunch = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            UpdatesGroup()
            SectionTitle("Startup").padding(.top, 6)
            SettingsGroup {
                LoginItemRow()
                SettingsRow(title: "Show a window when Tex opens",
                            subtitle: "Automatically open a window when Tex launches.") {
                    Toggle("", isOn: $showWindowAtLaunch).toggleStyle(TexToggleStyle())
                }
            }
            if !LoginItem.isSupported() {
                Footnote("Open at login is not available in development builds.")
            }
            SectionTitle("Dock and Menu Bar").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "Show app icon",
                            subtitle: "With Menu bar only, the Dock icon is hidden only while all Tex windows are closed.") {
                    MenuPicker(options: AppIconVisibility.allCases, label: \.title, selection: $appIcon, width: 170)
                }
            }
            .onChange(of: appIcon) { (NSApp.delegate as? AppDelegate)?.updateStatusItem() }
            SectionTitle("Privacy").padding(.top, 6)
            SettingsGroup { FullDiskAccessRow() }
            Footnote("Commands in your shells ask macOS for access as Tex. Tex never reads your files itself.")
        }
    }
}

/// "Open Tex at login" (SMAppService). Disabled outside a real Tex.app bundle.
private struct LoginItemRow: View {
    @State private var state = LoginItem.state

    var body: some View {
        SettingsRow(title: "Open Tex at login", subtitle: "Open Tex when you log in to this Mac.") {
            HStack(spacing: 10) {
                if state == .requiresApproval {
                    LinkButton(title: "Open Login Items") { LoginItem.openSystemSettings() }
                }
                Toggle("", isOn: isOn).toggleStyle(TexToggleStyle())
                    .disabled(state == .unavailable).opacity(state == .unavailable ? 0.5 : 1)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state = LoginItem.state
        }
    }

    private var isOn: Binding<Bool> {
        Binding(get: { state == .enabled || state == .requiresApproval },
                set: { on in
                    do { try LoginItem.setEnabled(on) } catch { NSLog("tex: login item: \(error.localizedDescription)") }
                    state = LoginItem.state
                })
    }
}

/// Version card (Rex-style) with "Check Now" ("Update Now" once an update is found), plus automatic update checks (Sparkle).
private struct UpdatesGroup: View {
    @State private var autoCheck = Updater.shared.automaticallyChecks
    @State private var lastCheck = Updater.shared.lastCheckDate
    @State private var checking = false
    @State private var result: Updater.CheckResult?
    @State private var pendingUpdate = Updater.shared.pendingUpdate
    private let available = Updater.shared.isAvailable

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            versionCard
            SettingsGroup {
                SettingsRow(title: "Check for updates automatically",
                            subtitle: "Looks for a new version of Tex once a day. Updating replaces Tex.app only; your shells keep running.") {
                    Toggle("", isOn: $autoCheck).toggleStyle(TexToggleStyle())
                        .disabled(!available).opacity(available ? 1 : 0.5)
                }
            }
            .onChange(of: autoCheck) { Updater.shared.automaticallyChecks = autoCheck }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                lastCheck = Updater.shared.lastCheckDate
            }
            .onReceive(NotificationCenter.default.publisher(for: Updater.pendingChanged)) { _ in
                pendingUpdate = Updater.shared.pendingUpdate
            }
            if !available {
                Footnote("Updates are off in this build (development or unbundled run).")
            }
        }
    }

    private var versionCard: some View {
        HStack(spacing: 14) {
            Image(nsImage: Logo.appIcon).resizable().scaledToFit().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Tex \(appVersion)").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.texBright)
                Text(lastCheckText).font(.system(size: 12)).foregroundStyle(Color.texSecondary)
            }
            Spacer()
            if let status = statusText {
                Text(status.text).font(.system(size: 12)).foregroundStyle(status.color)
            }
            if foundVersion != nil {
                PillButton(title: "Update Now", accent: true) { Updater.shared.showPendingUpdate() }
                    .help("Shows what's new. Installing relaunches Tex; your shells keep running.")
            } else {
                PillButton(title: "Check Now") { checkNow() }
                    .disabled(!available || checking).opacity(available && !checking ? 1 : 0.5)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 76)
        .background(Color.texGroup)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.texBorder))
    }

    private func checkNow() {
        checking = true
        result = nil
        Updater.shared.checkQuietly { r in
            checking = false
            result = r
            lastCheck = Updater.shared.lastCheckDate
        }
    }

    /// Version of an update found by "Check Now" or by a scheduled check (the window pill).
    private var foundVersion: String? {
        if checking { return nil }
        if case .available(let v) = result { return v }
        return pendingUpdate
    }

    private var statusText: (text: String, color: Color)? {
        if checking { return ("Checking…", .texMuted) }
        if let v = foundVersion { return ("Version \(v) available", .texAccent) }
        switch result {
        case .upToDate: return ("No updates", .texGreen)
        case .failed: return ("Check failed", .texRed)
        case .available, nil: return nil
        }
    }

    private var lastCheckText: String {
        guard available else { return "Updates unavailable" }
        guard let d = lastCheck else { return "Never checked" }
        return "Last checked " + d.formatted(.relative(presentation: .named))
    }
}

/// Live Full Disk Access status, with the guided flow to grant it again.
private struct FullDiskAccessRow: View {
    @State private var status = FullDiskAccess.status

    var body: some View {
        SettingsRow(title: "Full Disk Access",
                    subtitle: "Lets commands reach Documents, Desktop, iCloud, other volumes and app data without a prompt for each.") {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle().fill(dotColor).frame(width: 7, height: 7)
                    Text(statusText).font(.system(size: 12)).foregroundStyle(Color.texSecondary)
                }
                if status == .granted {
                    PillButton(title: "Check again") { refresh() }
                } else {
                    LinkButton(title: "Check again") { refresh() }
                    PillButton(title: "Grant…", accent: true) { FDAGuide.shared.start() }
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: FullDiskAccess.changed)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() { status = FullDiskAccess.status }

    private var statusText: String {
        switch status {
        case .granted: return "Granted"
        case .notGranted: return "Not granted"
        case .unknown: return "Unknown"
        }
    }

    private var dotColor: Color {
        switch status {
        case .granted: return .texGreen
        case .notGranted: return .texAccent
        case .unknown: return .texMuted
        }
    }
}

// MARK: - integrations

/// Settings › Integrations, laid out like Rex's: the agents tex integrates with, and one
/// switch that installs their session hooks (`AgentIntegrations`). On by default.
private struct IntegrationsPage: View {
    @State private var enabled = AgentIntegrations.isEnabled()
    @State private var busy = false
    @State private var error: String?
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Coding Agents")
            SettingsGroup {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(AgentIntegrations.supported, id: \.displayName) { agent in
                            AgentBadge(agent: agent).help(agent.displayName)
                        }
                    }
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, -4)
                    SettingsRow(title: "Integrate with available agents",
                                subtitle: "Installs session hooks for supported agents.") {
                        Toggle("", isOn: toggle).toggleStyle(TexToggleStyle())
                            .disabled(busy).opacity(busy ? 0.5 : 1)
                    }
                }
            }
            if let error {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.texAccent)
                    Text("Couldn’t update coding agents: \(error)").foregroundStyle(Color.texSecondary)
                }
                .font(.system(size: 11.5))
            }
            Footnote("Lets Claude Code, Codex and opencode come back in their tabs, in the same conversation, after texd restarts or the Mac reboots. Changes apply to new agent sessions. Codex asks you to trust the hook once: run /hooks in Codex.")
            SectionTitle("Status").padding(.top, 6)
            SettingsGroup {
                ForEach(AgentIntegrations.supported, id: \.displayName) { agent in
                    SettingsRow(title: agent.displayName, subtitle: statusText(agent)) {
                        Circle().fill(statusColor(agent)).frame(width: 7, height: 7)
                    }
                }
            }
            .id(refresh)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh += 1
        }
    }

    private var toggle: Binding<Bool> {
        Binding(get: { enabled },
                set: { on in
                    enabled = on
                    busy = true
                    error = nil
                    AgentIntegrations.setEnabled(on) { failure in
                        busy = false
                        error = failure
                        refresh += 1
                    }
                })
    }

    private func statusText(_ agent: Agent) -> String {
        if AgentIntegrations.isInstalled(agent) {
            return agent == .codex ? "Installed. Trust it once with /hooks in Codex." : "Installed. Sessions started from now on come back after a restart."
        }
        if !AgentIntegrations.isAvailable(agent) { return "Not found on this Mac." }
        return enabled ? "Not installed yet." : "Off."
    }

    private func statusColor(_ agent: Agent) -> Color {
        if AgentIntegrations.isInstalled(agent) { return .texGreen }
        return AgentIntegrations.isAvailable(agent) && enabled ? .texAccent : .texMuted
    }
}

// MARK: - terminal

private struct TerminalPage: View {
    @State private var fontSize = Double(TerminalFonts.shared.size)
    @State private var family = TerminalFonts.shared.family
    @State private var textEditing = ShortcutStore.textEditingEnabled
    @State private var optionKey = TerminalPrefs.optionKey
    @State private var copyOnSelection = TerminalPrefs.copyOnSelection
    @State private var families: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Font")
            SettingsGroup {
                SettingsRow(title: "Family") {
                    Picker("", selection: $family) {
                        Text("Default (JetBrains Mono)").tag("")
                        Divider()
                        ForEach(families, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200)
                }
                SettingsRow(title: "Size") {
                    Text("\(Int(fontSize)) pt").font(.system(size: 12)).foregroundStyle(Color.texPrimary)
                    HStack(spacing: 0) {
                        stepButton("minus") { fontSize = max(8, fontSize - 1) }
                        stepButton("plus") { fontSize = min(32, fontSize + 1) }
                    }
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.texControl))
                }
                TypographyRows()
            }
            SectionTitle("Cursor").padding(.top, 6)
            CursorGroup()
            SectionTitle("Keyboard").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "macOS text editing",
                            subtitle: "⌥← ⌥→ move by word · ⌘← ⌘→ start / end of line · ⌥⌫ ⌘⌫ delete word / line") {
                    Toggle("", isOn: $textEditing).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Option key",
                            subtitle: "As Alt, ⌥B ⌥F ⌥D reach the shell instead of typing ∫ ƒ ∂.") {
                    MenuPicker(options: TerminalPrefs.OptionKey.allCases, label: { $0.label },
                               selection: $optionKey, width: 180)
                }
            }
            Footnote("Change or clear any of these keys in Shortcuts → Text editing.")
            SectionTitle("Selection").padding(.top, 6)
            SettingsGroup {
                SettingsRow(title: "Copy on selection", subtitle: "Copy text to the clipboard as soon as you select it.") {
                    Toggle("", isOn: $copyOnSelection).toggleStyle(TexToggleStyle())
                }
            }
            SectionTitle("Links").padding(.top, 6)
            LinksGroup()
            SectionTitle("New sessions").padding(.top, 6)
            NewSessionsGroup()
        }
        .onAppear { if families.isEmpty { families = TerminalFonts.monospacedFamilies() } }
        .onChange(of: fontSize) { TerminalFonts.shared.setSize(CGFloat(fontSize)) }
        .onChange(of: family) { TerminalFonts.shared.setFamily(family) }
        .onChange(of: textEditing) { ShortcutStore.textEditingEnabled = textEditing }
        .onChange(of: optionKey) { TerminalPrefs.optionKey = optionKey }
        .onChange(of: copyOnSelection) { TerminalPrefs.copyOnSelection = copyOnSelection }
        .onReceive(NotificationCenter.default.publisher(for: TerminalFonts.changed)) { _ in
            fontSize = Double(TerminalFonts.shared.size)
        }
    }

    private func stepButton(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.texRow)
                .frame(width: 23, height: 22).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// Terminal › Links: Rex's "Links that open apps" and the schemes trusted with Always Open.
private struct LinksGroup: View {
    @State private var policy = LinkOpener.policy()
    @State private var trusted = LinkOpener.alwaysOpenSchemes()

    var body: some View {
        SettingsGroup {
            SettingsRow(title: "Links that open apps",
                        subtitle: "Web, mail and file links open directly. Ask before, always, or never open links such as ssh:// and files that run a program.") {
                MenuPicker(options: LinkOpener.Policy.allCases, label: \.label, selection: $policy, width: 150)
            }
            if !trusted.isEmpty {
                SettingsRow(title: "Always open",
                            subtitle: trusted.map { "\($0):" }.joined(separator: " · ")) {
                    Button("Forget") { LinkOpener.setAlwaysOpenSchemes([]); trusted = [] }
                }
            }
        }
        Footnote("Hold ⌘ to underline links and file paths, and ⌘-click one to open it.")
            .onChange(of: policy) { LinkOpener.setPolicy(policy) }
            .onAppear { trusted = LinkOpener.alwaysOpenSchemes() }
    }
}

/// Terminal › New sessions: default folder (empty = home) and shell (empty = default login shell).
private struct NewSessionsGroup: View {
    @State private var folder = TerminalPrefs.defaultDirectory
    @State private var shell = TerminalPrefs.shell

    var body: some View {
        SettingsGroup {
            SettingsRow(title: "Default folder for new sessions", subtitle: folderSubtitle) {
                if !folder.isEmpty { LinkButton(title: "Use Home") { folder = "" } }
                PillButton(title: "Choose…") { choose() }
            }
            SettingsRow(title: "Shell", subtitle: "Choose the command run when a new terminal opens.") {
                TextField("", text: $shell, prompt: Text("Default login shell").foregroundStyle(Color.texMuted))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.texPrimary)
                    .padding(.horizontal, 8).frame(width: 200, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.texField))
            }
        }
        .onChange(of: folder) { TerminalPrefs.defaultDirectory = folder }
        .onChange(of: shell) { TerminalPrefs.shell = shell.trimmingCharacters(in: .whitespaces) }
    }

    private var folderSubtitle: String {
        if folder.isEmpty { return "~ (home)" }
        let path = (folder as NSString).expandingTildeInPath
        let shown = (path as NSString).abbreviatingWithTildeInPath
        return TerminalPrefs.isDirectory(path) ? shown : "\(shown) (not found, using ~)"
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Choose"
        p.directoryURL = URL(fileURLWithPath: folder.isEmpty ? NSHomeDirectory() : (folder as NSString).expandingTildeInPath)
        if p.runModal() == .OK, let url = p.url { folder = (url.path as NSString).abbreviatingWithTildeInPath }
    }
}

/// Terminal › Font: weight, character spacing, line height, ligatures.
private struct TypographyRows: View {
    var body: some View {
        SettingsRow(title: "Weight") {
            MenuPicker(options: TerminalFontWeight.allCases, label: { $0.label }, selection: look(\.fontWeight))
        }
        SettingsRow(title: "Character spacing") {
            ValueSlider(value: look(\.characterSpacing), range: TerminalAppearanceSettings.characterSpacingRange,
                        step: 0.5, readout: px)
        }
        SettingsRow(title: "Line height") {
            ValueSlider(value: look(\.lineHeight), range: TerminalAppearanceSettings.lineHeightRange,
                        step: 0.05) { String(format: "%.2f×", $0) }
        }
        SettingsRow(title: "Ligatures", subtitle: "Joins sequences such as -> and != into one glyph when the font has them.") {
            Toggle("", isOn: look(\.ligatures)).toggleStyle(TexToggleStyle())
        }
    }
}

/// Terminal › Cursor, following Rex's cursor settings.
private struct CursorGroup: View {
    var body: some View {
        let s = TerminalAppearance.shared.settings
        let barLike = s.cursorStyle != .block || !s.cursorStyleForced
        SettingsGroup {
            SettingsRow(title: "Cursor") { CursorPreview(settings: s) }
            SettingsRow(title: "Cursor style") {
                Segmented(options: CursorShape.allCases, label: { $0.label }, selection: look(\.cursorStyle),
                          icon: { shape, on in AnyView(CursorGlyph(shape: shape, selected: on)) })
            }
            SettingsRow(title: "Blink speed") {
                MenuPicker(options: CursorBlinkSpeed.allCases, label: { $0.label }, selection: look(\.blinkSpeed))
            }
            SettingsRow(title: "Adjust thickness", subtitle: "For the Bar and Underline styles.") {
                ValueSlider(value: look(\.cursorThickness), range: TerminalAppearanceSettings.thicknessRange,
                            step: 0.5, readout: px)
                    .disabled(!barLike).opacity(barLike ? 1 : 0.5)
            }
            SettingsRow(title: "Rounded corners") {
                Toggle("", isOn: look(\.cursorRounded)).toggleStyle(TexToggleStyle())
            }
            SettingsRow(title: "Smooth movement", subtitle: "The cursor glides between cells instead of jumping.") {
                Toggle("", isOn: look(\.cursorGlides)).toggleStyle(TexToggleStyle())
            }
            SettingsRow(title: "Force style", subtitle: "Ignore program requests to change cursor shape.") {
                Toggle("", isOn: look(\.cursorStyleForced)).toggleStyle(TexToggleStyle())
            }
            SettingsRow(title: "Cursor shader", subtitle: "A short effect each time the cursor moves.") {
                MenuPicker(options: CursorShader.allCases, label: { $0.label }, selection: look(\.cursorShader))
            }
        }
    }
}

/// Small picture of a cursor shape for the style control.
private struct CursorGlyph: View {
    let shape: CursorShape
    let selected: Bool
    var body: some View {
        Canvas { ctx, size in
            let cell = CGRect(origin: .zero, size: size)
            let r = CursorGeometry.rect(shape: shape, cell: cell, thickness: 1.5)
            ctx.fill(Path(r), with: .color(selected ? Color.texAccent : Color.texSecondary))
        }
        .frame(width: 7, height: 11)
    }
}

/// `~/tex $ ▏` in the terminal font and theme colours, with the cursor as configured (blinking too).
private struct CursorPreview: View {
    let settings: TerminalAppearanceSettings

    var body: some View {
        if let iv = settings.blinkSpeed.interval {
            TimelineView(.periodic(from: .now, by: iv)) { t in
                line(cursorOn: Int(t.date.timeIntervalSinceReferenceDate / iv) % 2 == 0)
            }
        } else {
            line(cursorOn: true)
        }
    }

    private func line(cursorOn: Bool) -> some View {
        let theme = Appearance.shared.active
        let fonts = TerminalFonts.shared
        let fg = Color(NSColor(hex: theme.termFg) ?? Theme.textRow)
        let cursor = Color(NSColor(hex: theme.termCursor) ?? Theme.accent)
        let s = settings
        return HStack(spacing: 0) {
            Text("~/tex $ ").font(Font(fonts.regular as CTFont)).foregroundStyle(fg)
            Canvas { ctx, size in
                guard cursorOn else { return }
                let r = CursorGeometry.rect(shape: s.cursorStyle, cell: CGRect(origin: .zero, size: size), thickness: s.thickness)
                let radius = CursorGeometry.cornerRadius(shape: s.cursorStyle, rect: r, rounded: s.cursorRounded)
                ctx.fill(Path(roundedRect: r, cornerRadius: radius), with: .color(cursor))
            }
            .frame(width: fonts.cellWidth, height: fonts.cellHeight)
        }
        .padding(.horizontal, 10)
        .frame(width: 200, height: 30, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(NSColor(hex: theme.termBg) ?? Theme.cardBG)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.texBorder))
    }
}

// MARK: - shortcuts

/// Captures the next key press for the shortcut being recorded. A local monitor runs
/// before menu key equivalents, so recording ⌘W doesn't close anything.
final class KeyRecorder: ObservableObject {
    static let shared = KeyRecorder()
    @Published private(set) var recording: String?
    @Published var notice: String?
    private var monitor: Any?

    func start(_ id: String) {
        stop()
        recording = id
        notice = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.handle(e)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    private func handle(_ e: NSEvent) {
        guard let id = recording else { return }
        let mods = e.modifierFlags.intersection(KeyCombo.relevant)
        if mods.isEmpty && e.keyCode == 53 { stop(); return } // Esc cancels
        if mods.isEmpty && (e.keyCode == 51 || e.keyCode == 117) { // ⌫ / ⌦ clears
            ShortcutStore.shared.set(id, nil); stop(); return
        }
        guard let c = KeyCombo(event: e), c.isAcceptable else {
            NSSound.beep()
            notice = "Shortcuts need ⌘, ⌃ or ⌥ (or a function key). Esc cancels, ⌫ clears."
            return
        }
        let store = ShortcutStore.shared
        if let other = store.owner(of: c, except: id) {
            notice = "\(c.display) was used by \(other.title). It has no shortcut now."
        }
        store.set(id, c)
        stop()
    }
}

private struct RestoreDefaultsButton: View {
    @State private var tick = 0
    var body: some View {
        let _ = tick
        Button {
            KeyRecorder.shared.stop()
            ShortcutStore.shared.resetAll()
        } label: {
            Text("Restore Defaults").font(.system(size: 11.5)).foregroundStyle(Color.texSecondary)
                .padding(.horizontal, 10).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.texField))
        }
        .buttonStyle(.plain)
        .disabled(!ShortcutStore.shared.hasCustomizations)
        .opacity(ShortcutStore.shared.hasCustomizations ? 1 : 0.5)
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.changed)) { _ in tick += 1 }
    }
}

private struct ShortcutsPage: View {
    @ObservedObject private var recorder = KeyRecorder.shared
    @State private var filter = ""
    @State private var tick = 0
    private let store = ShortcutStore.shared

    private func rows(_ g: ShortcutGroup) -> [ShortcutAction] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return store.actions.filter { a in
            a.group == g && (q.isEmpty || a.title.lowercased().contains(q) || g.rawValue.lowercased().contains(q)
                             || (store.combo(a.id)?.display.lowercased().contains(q) ?? false))
        }
    }

    var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 8) {
            SearchField(placeholder: "Filter shortcuts", text: $filter).frame(height: 30)
            if let n = recorder.notice {
                Text(n).font(.system(size: 11.5)).foregroundStyle(Color.texAccent)
            }
            ForEach(ShortcutGroup.allCases, id: \.self) { g in
                let list = rows(g)
                if !list.isEmpty {
                    SectionTitle(g.rawValue)
                    if g == .textEditing && !ShortcutStore.textEditingEnabled {
                        Footnote("Off. Turn on “macOS text editing” in Settings → Terminal.")
                    }
                    SettingsGroup {
                        ForEach(list) { a in row(a) }
                    }
                    .opacity(g == .textEditing && !ShortcutStore.textEditingEnabled ? 0.5 : 1)
                }
            }
            if ShortcutGroup.allCases.allSatisfy({ rows($0).isEmpty }) {
                Footnote("No shortcuts match “\(filter)”.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.changed)) { _ in tick += 1 }
        .onDisappear { recorder.stop(); recorder.notice = nil }
    }

    private func row(_ a: ShortcutAction) -> some View {
        SettingsRow(title: a.title, height: 34) {
            if store.isCustomized(a.id) {
                Button { recorder.stop(); store.reset(a.id) } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.texSecondary).frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Restore \(a.defaultCombo?.display ?? "no shortcut")")
            }
            KeyChip(combo: store.combo(a.id), recording: recorder.recording == a.id) {
                if recorder.recording == a.id { recorder.stop() } else { recorder.start(a.id) }
            }
        }
        .padding(.trailing, -6)
    }
}

private struct KeyChip: View {
    let combo: KeyCombo?
    let recording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if recording {
                    Text("Type shortcut…").foregroundStyle(Color.texAccent)
                } else if let combo {
                    Text(combo.display).fontWeight(.semibold).foregroundStyle(Color.texPrimary)
                } else {
                    Text("Record Shortcut").foregroundStyle(Color.texMuted)
                }
            }
            .font(.system(size: 11.5))
            .frame(width: 120, height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(
                recording ? Color.texAccent.opacity(0.15) : combo == nil ? Color.texField : Color.texControl))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(recording ? Color.texAccent : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(recording ? "Press keys · Esc cancels · ⌫ clears" : "Click to record a new shortcut")
    }
}

// MARK: - notifications

/// Binding to one notification preference.
private func notif<V>(_ kp: WritableKeyPath<NotificationPrefs, V>) -> Binding<V> {
    Binding(get: { NotificationSettings.shared.prefs[keyPath: kp] },
            set: { NotificationSettings.shared.prefs[keyPath: kp] = $0 })
}

/// Rex's "Program Activity": what Tex does when something happens in a pane.
private struct NotificationsPage: View {
    @State private var auth: ActivityNotifier.Authorization = .notDetermined
    private let settings = NotificationSettings.shared
    private let available = ActivityNotifier.shared.available

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Program Activity")
            SettingsGroup {
                SettingsRow(title: "Show activity in sidebar",
                            subtitle: "Bell counts and the dot for panes with recent output.") {
                    Toggle("", isOn: notif(\.showActivityInSidebar)).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Show system notifications",
                            subtitle: "Only while Tex is in the background. Clicking one opens the pane.") {
                    Toggle("", isOn: systemBinding).toggleStyle(TexToggleStyle())
                        .disabled(!available).opacity(available ? 1 : 0.5)
                }
                SettingsRow(title: "Badge Dock icon",
                            subtitle: "Counts panes with a bell or an event you haven't seen yet.") {
                    Toggle("", isOn: notif(\.badgeDock)).toggleStyle(TexToggleStyle())
                }
                SettingsRow(title: "Play sound") {
                    Toggle("", isOn: notif(\.playSound)).toggleStyle(TexToggleStyle())
                }
            }
            if let note = footnote { Footnote(note) }
            SectionTitle("Events").padding(.top, 6)
            SettingsGroup {
                ForEach(ActivityEvent.allCases) { e in
                    SettingsRow(title: e.title, subtitle: e.detail) {
                        Toggle("", isOn: eventBinding(e)).toggleStyle(TexToggleStyle())
                    }
                }
            }
            Footnote("Notifications show the pane's name and session only, never what's on screen. "
                     + "Agent states come from the agent's window title (Claude Code, Gemini CLI).")
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private var footnote: String? {
        if !available { return "Notifications need the Tex.app bundle." }
        if settings.prefs.systemNotifications && auth == .denied {
            return "Notifications for Tex are off in System Settings › Notifications."
        }
        return nil
    }

    /// Turning it on asks macOS for permission the first time (never at launch).
    private var systemBinding: Binding<Bool> {
        Binding(get: { available && settings.prefs.systemNotifications },
                set: { on in
                    guard available else { return }
                    settings.prefs.systemNotifications = on
                    guard on, auth == .notDetermined else { return }
                    ActivityNotifier.shared.requestAuthorization { _ in refresh() }
                })
    }

    private func eventBinding(_ e: ActivityEvent) -> Binding<Bool> {
        Binding(get: { settings.prefs.events.contains(e) },
                set: { on in
                    if on { settings.prefs.events.insert(e) } else { settings.prefs.events.remove(e) }
                })
    }

    private func refresh() { ActivityNotifier.shared.authorization { auth = $0 } }
}
