import SwiftUI

/// First run: no sessions in texd yet.
struct FirstRunView: View {
    let newSession: () -> Void
    let openFolder: () -> Void

    var body: some View {
        ZStack {
            CardBackground()
            VStack(spacing: 0) {
                Image(nsImage: Logo.appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 104, height: 104)
                    .shadow(color: Color.texAccent.opacity(0.08), radius: 20)
                    .padding(.bottom, 26)
                Text("Your shells outlive the window")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.texBright)
                    .padding(.bottom, 10)
                Text("Quit tex whenever you like. texd keeps every pane running in the background until you log out, and tex picks up exactly where you left off.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color(nsColor: NSColor(hex: "#9A9FAD")!))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .frame(maxWidth: 500)
                    .padding(.bottom, 28)
                HStack(spacing: 8) {
                    Button(action: newSession) {
                        Text("New session  ⌘N").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(nsColor: NSColor(hex: "#1A0E05")!))
                            .padding(.horizontal, 16).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.texAccent))
                    }
                    .buttonStyle(.plain)
                    Button(action: openFolder) {
                        Text("Open folder…  ⌘O").font(.system(size: 13))
                            .foregroundStyle(Color.texPrimary)
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(Theme.paletteBG)))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(Theme.rowSelected), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 34)
                Text("or from any terminal:   tex new -s work")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color.texFaint)
                    .textSelection(.enabled)
            }
            .padding(.bottom, 40)
        }
    }
}

/// The empty card shared by state views (same inset/radius/border as pane cards).
struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Theme.cardRadius)
            .fill(Color.texCard)
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Color.texBorder, lineWidth: 1))
            .padding(Theme.cardMargin)
    }
}

/// Before the first session list (starting/connecting to texd) or while it's away with nothing to show.
struct ConnectingView: View {
    let model: AppModel
    var body: some View {
        ZStack {
            CardBackground()
            VStack(spacing: 12) {
                if model.health == .notRunning {
                    Text("texd is not running").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.texRow)
                    if model.userStopped {
                        Button("Start texd") { model.startDaemon() }
                    }
                } else {
                    ProgressView().controlSize(.small)
                    Text(model.state == .reconnecting ? "Reconnecting to texd…" : "Connecting to texd…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.texRow)
                }
                if !model.userStopped, let e = model.lastError {
                    Text(e).font(.system(size: 11)).foregroundStyle(Color.texMuted)
                        .multilineTextAlignment(.center).frame(maxWidth: 420)
                }
            }
        }
    }
}

/// Shown over the panes when the daemon connection drops; panes keep their last screen.
struct ReconnectingBanner: View {
    var body: some View {
        VStack {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Reconnecting to texd…").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.texPrimary)
            }
            .padding(.horizontal, 14).frame(height: 30)
            .background(Capsule().fill(Color(Theme.paletteBG)))
            .overlay(Capsule().stroke(Color.texAccent.opacity(0.35), lineWidth: 1))
            .padding(.top, 48)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

struct EmptySessionView: View {
    let name: String
    let newPane: () -> Void
    var body: some View {
        ZStack {
            CardBackground()
            VStack(spacing: 14) {
                Text("No panes in \(name)").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.texRow)
                Button(action: newPane) {
                    Text("New pane  ⌘T").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(nsColor: NSColor(hex: "#1A0E05")!))
                        .padding(.horizontal, 14).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.texAccent))
                }.buttonStyle(.plain)
            }
        }
    }
}
