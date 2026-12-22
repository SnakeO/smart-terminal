import SwiftUI
import SwiftTerm
import GameController

/// The terminal column: a header band like the Mac's, then the session's terminal,
/// or the setup card while the host isn't reachable.
struct DetailColumn: View {
    @Bindable var model: PadModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if let name = model.selected, model.sessions.contains(where: { $0.name == name }) {
                    TerminalHost(model: model, session: name).id(name)
                } else if case .connected = model.host.state {
                    ContentUnavailableView("No Session", systemImage: "terminal",
                                           description: Text("Pick a session, or press ⌘T for a new one."))
                } else {
                    ConnectCard(host: model.host)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: Theme.background))
            // Also on top of the on-screen keyboard (SwiftTerm's own key row is off).
            if let name = model.selected,
               model.sessions.contains(where: { $0.name == name }) {
                KeyBar(model: model, session: name)
            }
        }
        .background(Theme.head.ignoresSafeArea())
        // Down to the screen edge: the key bar uses the home indicator's band instead
        // of leaving it empty under the buttons. (The keyboard's area still applies.)
        .ignoresSafeArea(.container, edges: .bottom)
        .alert("Rename", isPresented: renamingBinding) {
            RenameField(model: model)
        }
    }

    private var header: some View {
        let s = model.sessions.first { $0.name == model.selected }
        return HStack(alignment: .center, spacing: 10) {
            // Portrait, or landscape with the lists hidden: this brings them back
            // over the terminal (so does a swipe from the left edge).
            if model.compact {
                // iPhone: back to the sessions.
                // .plain buttons only take taps on what the label draws (here the chevron):
                // contentShape makes the whole capsule tappable, as on every plain button.
                Button { model.compactColumn = .content } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityLabel("Sessions")
            } else if model.overlaid, model.columns == .detailOnly {
                Button { withAnimation(.snappy) { model.columns = .doubleColumn } } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .glassEffect(.regular.interactive(), in: .capsule)
                .keyboardShortcut("f", modifiers: [.shift, .command])
                .accessibilityLabel("Show Sessions")
            }
            VStack(alignment: .leading, spacing: 1) {
                if let s {
                    let h = model.host(of: s.name)
                    Text(model.title(of: s)).font(.title3.weight(.bold)).lineLimit(1).truncationMode(.middle)
                    Text((h.sleeps ? h.displayName + "  " : "") + h.pretty(s.path))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                } else {
                    Text(model.host.displayName).font(.title3.weight(.bold))
                }
            }
            Spacer(minLength: 8)
            if AppLock.isRequired {
                Button { AppLock.shared.lock() } label: {
                    Image(systemName: "lock")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .glassEffect(.regular.interactive(), in: .capsule)
                .keyboardShortcut("l", modifiers: [.shift, .command])
                .accessibilityLabel("Lock Smart Terminal")
            }
            // No close button here: closing kills the tmux session on the host (and the
            // Claude in it), too much for a single tap. The session row's context menu
            // has Close Session. The mic moved to the key bar under the terminal.

        }
        .padding(.leading, 20).padding(.trailing, 12)
        .frame(height: 64)
        .overlay(alignment: .bottom) { Divider().overlay(Theme.line) }
    }

    private var renamingBinding: Binding<Bool> {
        Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } })
    }
}

private struct RenameField: View {
    let model: PadModel
    @State private var text = ""

    var body: some View {
        TextField("Name", text: $text)
            .onAppear { text = current }
        Button("Save") { commit() }
        Button("Cancel", role: .cancel) { model.renaming = nil }
    }

    private var groupID: UUID? {
        guard let r = model.renaming, r.hasPrefix("group:") else { return nil }
        return UUID(uuidString: String(r.dropFirst(6)))
    }

    private var current: String {
        if let g = groupID { return model.groups.first { $0.id == g }?.name ?? "" }
        guard let r = model.renaming, let s = model.sessions.first(where: { $0.name == r }) else { return "" }
        return model.title(of: s)
    }

    private func commit() {
        if let g = groupID { model.updateGroup(g, name: text) }
        else if let r = model.renaming { model.rename(r, to: text) }
        model.renaming = nil
    }
}

/// The SwiftTerm view for one session, attached when shown.
private struct TerminalHost: UIViewRepresentable {
    let model: PadModel
    let session: String

    func makeUIView(context: Context) -> PaneContainer {
        let container = PaneContainer()
        container.backgroundColor = Theme.background
        return container
    }

    func updateUIView(_ container: PaneContainer, context: Context) {
        let pane = model.pane(for: session)
        container.pane = pane
        container.claim()
        if pane.state == .idle || pane.state == .ended, let client = model.host(of: session).client {
            if pane.state == .ended { pane.detach() }
            pane.attach(using: client)
        }
        // Picking a session doesn't raise the on-screen keyboard; only the key bar's
        // keyboard button does (see PadTerminalView). With a hardware keyboard nothing pops up,
        // so focus straight away and typing goes to the session just picked.
        if GCKeyboard.coalesced != nil {
            DispatchQueue.main.async { pane.focus() }
        }
    }
}

/// Holds a session's terminal view, but only while it is on screen. Rotating
/// switches the split view's style, and SwiftUI builds the column anew: for a
/// moment the old container and the new one both exist and both get updated. If
/// the old one took the view back last, it left with it and the terminal went
/// blank. A container off screen never takes it; one coming on screen does.
final class PaneContainer: UIView {
    var pane: TerminalPane?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        claim()
    }

    func claim() {
        guard window != nil, let pane, pane.view.superview !== self else { return }
        subviews.forEach { $0.removeFromSuperview() }
        let v = pane.view
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            v.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            v.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
        ])
        v.setNeedsDisplay()
    }
}

/// Shown until the host accepts this iPad: its public key to add, and the error.
private struct ConnectCard: View {
    let host: Host
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(statusText, systemImage: "server.rack").font(.headline)
            if case .failed(let message) = host.state {
                Text(message).foregroundStyle(.secondary)
            }
            Text("This \(UIDevice.current.model)'s key. Add it to ~/.ssh/authorized_keys on \(host.displayName):")
                .font(.subheadline).foregroundStyle(.secondary)
            Text(DeviceKey.publicKeyLine)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            HStack {
                Button(copied ? "Copied" : "Copy Key") {
                    UIPasteboard.general.string = DeviceKey.publicKeyLine
                    copied = true
                }
                Button("Connect") { host.connect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(host.state == .connecting)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(28)
    }

    private var statusText: String {
        switch host.state {
        case .idle: "Not connected to \(host.displayName)"
        case .connecting: "Connecting to \(host.displayName)…"
        case .connected: "Connected"
        case .failed: "Couldn't connect to \(host.displayName)"
        }
    }
}
