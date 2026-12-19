import SwiftUI

/// ⌘. — every pane across sessions, most recently active first. Clicking a row shows it.
struct ActivitySidebar: View {
    let model: AppModel
    let ui: WindowState
    let select: (String) -> Void
    let close: () -> Void

    static let width: CGFloat = 260

    var body: some View {
        let entries = ActivityOrder.entries(model.sessions)
        HStack(spacing: 0) {
            Rectangle().fill(Color.texBorder).frame(width: 1)
            VStack(spacing: 0) {
                HStack {
                    Text("Activity")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.texMuted)
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.texMuted)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Hide activity " + (ShortcutStore.shared.combo("activity-sidebar")?.display ?? ""))
                }
                .padding(.leading, 18).padding(.trailing, 8)
                .frame(height: 40)
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if entries.isEmpty {
                            Text("No panes")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.texFaint)
                                .padding(.leading, 18).padding(.top, 8)
                        }
                        ForEach(entries) { e in
                            ActivityRow(model: model, entry: e, selected: e.pane.id == ui.focusedPaneID)
                                .contentShape(Rectangle())
                                .onTapGesture { select(e.pane.id) }
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(width: Self.width)
        .background(Color.texWindow)
        .ignoresSafeArea()
    }
}

private struct ActivityRow: View {
    let model: AppModel
    let entry: ActivityOrder.Entry
    let selected: Bool

    var body: some View {
        let p = entry.pane
        HStack(spacing: 9) {
            Circle().fill(dot).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.label)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.texBright : Color.texRow)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.texMuted)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 4)
            let bells = NotificationSettings.shared.prefs.showActivityInSidebar ? model.unseenBells(p) : 0
            if bells > 0 {
                Text(verbatim: "\(bells)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.texAccent)
                    .padding(.horizontal, 7).frame(height: 16)
                    .background(Capsule().fill(Color.texAccent.opacity(0.2)))
            }
            Text(ActivityOrder.relative(entry.last, now: model.now))
                .font(.system(size: 11))
                .foregroundStyle(Color.texMuted)
        }
        .padding(.leading, 10).padding(.trailing, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.texRowSelected : Color.clear))
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
    }

    private var subtitle: String {
        var s = entry.session.name
        if !entry.pane.isRunning { s += " · exited \(entry.pane.exitCode ?? 0)" }
        return s
    }

    private var dot: Color {
        if entry.pane.isRunning { return .texGreen }
        return (entry.pane.exitCode ?? 0) == 0 ? .texFaint : .texRed
    }
}

/// A session's ⌘<n> pill, shown while ⌘ is held.
struct SlotBadge: View {
    let text: String
    /// On a selected row, whose fill is the badge's usual fill.
    var onSelected = false
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Color.texRow)
            .padding(.horizontal, 6).frame(height: 17)
            .background(RoundedRectangle(cornerRadius: 5).fill(onSelected ? Color.texWindow : Color.texRowSelected))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }
}

/// ⌘ held with the sidebar hidden: a compact list of the current session's tabs ⌘1…⌘9 select.
struct CommandHoldOverlay: View {
    let model: AppModel
    let ui: WindowState

    var body: some View {
        let s = ui.sessionID.flatMap { model.session($0) }
        let tabs = s.map { PaneGroups.rows($0.panes, groups: ui.paneGroups[$0.id] ?? []) } ?? []
        let rows = tabs.indices.compactMap { i in
            CommandHoldTracker.badge(index: i, count: tabs.count).map { (tabs[i], $0) } }
        VStack(alignment: .leading, spacing: 2) {
            if let s {
                Text(s.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.texMuted)
                    .lineLimit(1)
                    .frame(height: 20)
            }
            ForEach(rows, id: \.0.id) { t, badge in
                let selected = t.panes.contains { $0.id == ui.focusedPaneID }
                let title = PaneGroups.representative(t, focused: ui.focusedPaneID)?.agentLabel ?? ""
                HStack(spacing: 10) {
                    Text(title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.texBright : Color.texRow)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    SlotBadge(text: badge)
                }
                .frame(height: 26)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(width: 220)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.texPalette))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.07), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        .fixedSize()
    }
}

/// A hosting view that never takes clicks (overlays that only show information).
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
