import AppKit
import SwiftUI
import SmartTerminalCore

final class TerminalWindow: NSWindow {
    var windowID: UUID!
    /// Key-codes whose ⌥ key-down we consumed; consume their key-up too (Option may be
    /// released first, so track them rather than re-checking the modifier on release).
    private var swallowedOptionKeys = Set<UInt16>()
    /// ⌥ + these keys → readline word edits, sent to the shell regardless of the
    /// Option-as-Meta setting: Delete kills the previous word, ← / → jump by word.
    private static let optionWordKeys: [UInt16: String] = [
        51: "\u{1b}\u{7f}", // Delete  → ESC+DEL = backward-kill-word
        123: "\u{1b}b",     // ←       → ESC b   = backward-word
        124: "\u{1b}f",     // →       → ESC f   = forward-word
    ]

    /// Locked: the lock lies over the window, and a key aimed at a terminal behind
    /// it is dropped here (SwiftTerm's own key handling can't be overridden).
    /// We also intercept ⌥+Delete / ⌥+← / ⌥+→ here — for the same reason, SwiftTerm's
    /// keyDown can't be overridden — and send the matching readline sequence.
    override func sendEvent(_ event: NSEvent) {
        let isKey = event.type == .keyDown || event.type == .keyUp
        if AppLock.shared.locked, isKey, firstResponder is SmartTerminalView {
            return
        }
        if isKey, let term = firstResponder as? SmartTerminalView,
           let seq = Self.optionWordKeys[event.keyCode] {
            // Drop capsLock and the flags the arrow keys always carry (function + numericPad),
            // so ⌥+← / ⌥+→ compare as exactly ⌥ — without this they never matched and only
            // ⌥+Delete worked. ⌥⇧+arrow still carries shift, so selection passes through.
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .function, .numericPad])
            if event.type == .keyDown, mods == .option { // exactly ⌥ (⌥⇧ selection passes through)
                term.send(txt: seq) // repeats while held: key-down repeats
                swallowedOptionKeys.insert(event.keyCode)
                return
            }
            if event.type == .keyUp, swallowedOptionKeys.remove(event.keyCode) != nil {
                return
            }
        }
        super.sendEvent(event)
    }
}

/// One per layout window. Keeps the NSWindow title and frame in sync with the model.
@MainActor
final class WindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let windowID: UUID
    private let model: AppModel
    /// Set when the model closes the window (moved-out last tab); skips cleanup.
    var closingProgrammatically = false

    init(windowID: UUID, model: AppModel) {
        self.windowID = windowID
        self.model = model
        let frame = model.window(windowID)?.frame.map {
            NSRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        } ?? NSRect(x: 0, y: 0, width: 820, height: 520)

        let window = TerminalWindow(contentRect: frame,
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                    backing: .buffered, defer: false)
        window.windowID = windowID
        window.tabbingMode = .disallowed // we draw our own tabs
        window.isReleasedWhenClosed = false
        if model.sessions.profile.isTranslucent {
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        let host = NSHostingView(rootView: LockGate(windowID: windowID, model: model))
        // No SwiftUI-made toolbar: it can't place items per split-view column, so the
        // columns layout draws its own header under a transparent title bar instead.
        host.sceneBridgingOptions = []
        window.contentView = host
        window.setFrame(frame, display: false)
        if model.window(windowID)?.frame == nil {
            // Cascade from the current key window instead of stacking exactly on top.
            if let key = NSApp.keyWindow {
                window.setFrameTopLeftPoint(key.cascadeTopLeft(from: NSPoint(x: key.frame.minX, y: key.frame.maxY)))
            } else {
                window.center()
            }
        }
        super.init(window: window)
        window.delegate = self
        applyLayoutChrome()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLayoutChrome() }
        }
        observeTitle()
        storeFrame()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Re-registers on every change (withObservationTracking fires once).
    private func observeTitle() {
        withObservationTracking {
            updateTitle()
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.observeTitle() }
        }
    }

    private func updateTitle() {
        // Locked: the title would give away folders and what runs in them.
        window?.toolbar?.isVisible = !AppLock.shared.locked
        if AppLock.shared.locked {
            window?.title = "Smart Terminal — Locked"
            window?.makeFirstResponder(nil)
            return
        }
        guard let w = model.window(windowID), let tab = w.activeTab else { return }
        let group = tab.groupID.flatMap { w.group($0) }
        // Terminal.app's layout: folder — program title (verbatim, so Claude Code's ✳ / ◐◓◑◒
        // animation plays here) — process ◂ command — cols×rows. Group and tab name go in front.
        let info = model.titleBars[tab.id]
        let folder = tab.cwd.map(TerminalSession.prettyFolder)
        let program = info?.programTitle?.trimmingCharacters(in: .whitespaces)
        // In columns mode the group is already on screen twice (sidebar and list header).
        let columns = TabLayout.current == .sidebar
        var parts: [String?] = [columns ? nil : group?.name, tab.customTitle]
        parts.append(folder)
        if let program, !program.isEmpty { parts.append(program) }
        else if tab.customTitle == nil, tab.autoTitle != folder { parts.append(tab.autoTitle) }
        parts.append(info?.command)
        if let info, info.cols > 0 { parts.append("\(info.cols)×\(info.rows)") }
        var seen = Set<String>()
        let title = parts.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " — ")
        if window?.title != title { window?.title = title }
        if let cwd = tab.cwd, window?.representedURL?.path != cwd {
            window?.representedURL = URL(fileURLWithPath: cwd)
        }
    }

    /// Columns mode runs the content up under the title bar, as Mail does, so the
    /// sidebar starts at the traffic lights and the column headers sit level with them.
    private func applyLayoutChrome() {
        guard let window else { return }
        let columns = TabLayout.current == .sidebar
        guard window.styleMask.contains(.fullSizeContentView) != columns else { return }
        if columns { window.styleMask.insert(.fullSizeContentView) } else { window.styleMask.remove(.fullSizeContentView) }
        // The title stays set (Window menu, Mission Control) but isn't drawn: the headers show it.
        window.titlebarAppearsTransparent = columns
        window.titleVisibility = columns ? .hidden : .visible
        // A toolbar: with one, macOS runs the sidebar's glass up to the window's top so
        // the traffic lights sit inside it, as in Mail. Its only item is the sidebar
        // toggle; the column headers draw their own buttons.
        if columns {
            let toolbar = NSToolbar(identifier: "columns")
            toolbar.displayMode = .iconOnly
            toolbar.delegate = self
            window.toolbar = toolbar
            window.toolbarStyle = .unified
        } else {
            window.toolbar = nil
        }
        updateTitle()
    }

    // MARK: - NSToolbarDelegate

    /// The toggle sits at the sidebar's right edge, before the divider it tracks;
    /// with the sidebar collapsed, macOS keeps it next to the traffic lights.
    private static let toolbarItems: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.toolbarItems }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.toolbarItems }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { NSToolbarItem(itemIdentifier: id) }

    private func storeFrame() {
        guard let f = window?.frame else { return }
        model.setFrame(WindowFrame(x: f.origin.x, y: f.origin.y, width: f.width, height: f.height), for: windowID)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) { storeFrame() }
    func windowDidBecomeKey(_ notification: Notification) {
        if let t = model.window(windowID)?.activeTabID { model.clearIndicators(t, reason: "window key") }
    }
    func windowDidEndLiveResize(_ notification: Notification) { storeFrame() }
    func windowDidResize(_ notification: Notification) {
        if window?.inLiveResize == false { storeFrame() } // zoom, tiling, full screen
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let busy = (model.window(windowID)?.tabs ?? []).compactMap { model.sessions.runningCommand(of: $0.id) }
        return Confirm.close(what: "this window", runningCommands: busy, in: sender)
    }

    func windowWillClose(_ notification: Notification) {
        if !closingProgrammatically, !(NSApp.delegate as? AppDelegate)!.isTerminating {
            model.windowClosedByUser(windowID)
        }
        (NSApp.delegate as? AppDelegate)?.controllerDidClose(self)
    }
}

enum Confirm {
    /// Asks before closing something that runs non-shell processes. Returns true to proceed.
    @MainActor
    static func close(what: String, runningCommands: [String], in window: NSWindow?) -> Bool {
        guard !runningCommands.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to close \(what)?"
        let list = Array(Set(runningCommands)).sorted().joined(separator: ", ")
        alert.informativeText = "Closing will terminate the running processes: \(list)."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks before ending a tmux session on supermaschine.
    @MainActor
    static func killSession(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Close the tmux session “\(name)”?"
        alert.informativeText = "Whatever runs in it on \(HostSessions.host) stops, also for other devices attached to it."
        alert.addButton(withTitle: "Close Session").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    static func killFailed(_ name: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t close “\(name)”"
        alert.informativeText = "\(HostSessions.host) didn’t answer, or the session is still running there."
        alert.alertStyle = .warning
        alert.runModal()
    }
}
