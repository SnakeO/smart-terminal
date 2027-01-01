import AppKit
import SwiftUI
import SmartTerminalCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, WindowManaging {
    let model = AppModel()
    private var controllers: [UUID: WindowController] = [:]
    private var settingsWindow: NSWindow?
    private let pushToTalk = PushToTalkMonitor()
    private(set) var isTerminating = false
    #if DEBUG
    private var debug: DebugChannel?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.windows = self
        model.notifier = Notifier(model: model)
        NSApp.mainMenu = MainMenu.build(target: self)
        // Rebuild the menu when a tab-navigation shortcut is rebound, so key equivalents follow.
        NotificationCenter.default.addObserver(forName: ShortcutStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { NSApp.mainMenu = MainMenu.build(target: self) } }
        }
        model.restoreOrCreate()
        // Optionally bring every saved session back up front, not just as tabs are opened — a
        // few at a time so a big restore doesn't start every shell and agent in one burst.
        if AppModel.resumesAllOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.model.resumeAllBatched() }
        }
        // smart-terminal-mcp finds it through SMART_TERMINAL_GATE.
        AgentGate.shared.model = model
        AgentGate.shared.start()
        // Feed the MonitorRoom iPad app our tabs and agents, if it's running.
        MonitorRoomPlugin.shared.model = model
        MonitorRoomPlugin.shared.start()
        #if DEBUG
        debug = DebugChannel(model: model, app: self)
        #endif
        NSApp.activate()
        // Register agy's real-time status hand-off on launch (idempotent, non-destructive), so its
        // per-tab status helper runs without anyone opening the setup menu.
        Task.detached(priority: .utility) { HandoffSetup.autoInstallAgy() }
        // Push-to-talk voice dictation: hold double-Control to dictate a message to an agent.
        pushToTalk.isEnabled = { VoiceSettingsStore.shared.settings.enabled }
        pushToTalk.activeModifier = { VoiceSettingsStore.shared.settings.pushToTalkModifier }
        pushToTalk.onStart = { [weak self] in self?.model.voice.beginListening() }
        pushToTalk.onStop = { [weak self] in self?.model.voice.finishListening() }
        pushToTalk.onCancel = { [weak self] in self?.model.voice.cancel() }
        pushToTalk.start()
        // After the restored front tabs have started their shells.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.offerToEndLeftovers(quietIfNone: true) }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.unloadIdleTabs() }
        }
    }

    private var idleTimer: Timer?
    @objc func toggleUnloadIdleTabs(_ sender: Any?) { AppModel.unloadsIdleTabs.toggle() }

    @objc func endLeftoverProcesses(_ sender: Any?) { offerToEndLeftovers(quietIfNone: false) }

    /// Lists processes from tabs that no longer exist and offers to end them (SIGHUP,
    /// then SIGKILL). At launch it only speaks up when it finds some.
    func offerToEndLeftovers(quietIfNone: Bool) {
        let found = model.sessions.leftoverProcesses()
        let alert = NSAlert()
        guard !found.isEmpty else {
            if quietIfNone { return }
            alert.messageText = "No leftover processes"
            alert.informativeText = "Everything running belongs to an open tab."
            alert.runModal()
            return
        }
        let names = Dictionary(grouping: found) { ProcessReaper.name(of: $0.pid) ?? "?" }
            .map { "\($0.value.count) × \($0.key)" }.sorted().joined(separator: ", ")
        alert.messageText = "\(found.count) processes from closed tabs are still running"
        alert.informativeText = "\(names). They belong to no tab and can't be reached from here. Saved Claude sessions can still be resumed later."
        alert.addButton(withTitle: "End Them")
        alert.addButton(withTitle: "Keep")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ProcessReaper.hangUp(found, grace: 2, wait: false)
    }

    /// Coming back to the app counts as seeing the front tab of the key window.
    func applicationDidBecomeActive(_ notification: Notification) {
        if let t = activeTabID { model.clearIndicators(t, reason: "app activated") }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Minimized windows are still in the layout; AppKit brings one back.
        guard !flag, model.layout.windows.isEmpty else { return true }
        if model.canReopenClosedWindow { model.reopenClosedWindow() } else { model.newWindow() }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = model.layout.windows.flatMap(\.tabs).compactMap { model.sessions.runningCommand(of: $0.id) }
        guard Confirm.close(what: "all windows", runningCommands: busy, in: nil) else { return .terminateCancel }
        isTerminating = true
        model.saveNow()
        model.sessions.terminateAll()
        AgentGate.shared.stop()
        MonitorRoomPlugin.shared.stop()
        return .terminateNow
    }

    // MARK: - WindowManaging

    func openWindow(for windowID: UUID) {
        if let c = controllers[windowID] { c.showWindow(nil); return }
        let c = WindowController(windowID: windowID, model: model)
        controllers[windowID] = c
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
    }

    func closeWindow(for windowID: UUID) {
        guard let c = controllers[windowID] else { return }
        c.closingProgrammatically = true
        c.close()
    }

    func focusWindow(for windowID: UUID) {
        controllers[windowID]?.window?.makeKeyAndOrderFront(nil)
    }

    func moveWindow(for windowID: UUID, to frame: WindowFrame) {
        controllers[windowID]?.window?.setFrame(
            NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), display: true, animate: true)
    }

    func controllerDidClose(_ controller: WindowController) {
        controllers[controller.windowID] = nil
    }

    // MARK: - Menu actions (target the key window's layout)

    private var keyWindowID: UUID? {
        (NSApp.keyWindow as? TerminalWindow)?.windowID
            ?? (NSApp.mainWindow as? TerminalWindow)?.windowID
            ?? NSApp.orderedWindows.lazy.compactMap { $0 as? TerminalWindow }.first?.windowID
    }

    private var activeTabID: UUID? { keyWindowID.flatMap { model.window($0)?.activeTabID } }

    @objc func newTab(_ sender: Any?) {
        if let id = keyWindowID { model.newTab(in: id) } else { model.newWindow() }
    }

    @objc func newWindow(_ sender: Any?) {
        let cwd = activeTabID.flatMap { model.sessions.currentDirectory(of: $0) }
        model.newWindow(cwd: cwd)
    }

    @objc func reopenClosedWindow(_ sender: Any?) { model.reopenClosedWindow() }

    /// Resuming starts every saved Claude (and tmux/ssh reattach) at once, each with
    /// its own MCP servers; more than a few asks first. Tabs resume one by one when
    /// opened anyway.
    @objc func resumeAllSessions(_ sender: Any?) {
        let count = model.recoverableTabs.count
        if count > Self.resumeAllAskAbove {
            let alert = NSAlert()
            alert.messageText = "Resume \(count) sessions now?"
            alert.informativeText = "Each one starts right away, with its own Claude and MCP servers. Without this, a tab resumes when you open it."
            alert.addButton(withTitle: "Resume \(count)")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        model.resumeAll()
    }

    static let resumeAllAskAbove = 3
    @objc func toggleResumeOnOpen(_ sender: Any?) { AppModel.resumesOnOpen.toggle() }

    static let repoURL = URL(string: "https://github.com/pluginslab/smart-terminal")!

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Smart Terminal Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.minSize = NSSize(width: 480, height: 420)
            window.setFrameAutosaveName("SettingsWindow") // remember size + position
            if !window.setFrameUsingName("SettingsWindow") { window.center() }
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showAbout(_ sender: Any?) {
        let info = Bundle.main.infoDictionary ?? [:]
        let credits = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        credits.append(NSAttributedString(string: "Terminal.app, plus Chrome-style tab groups and Claude Code awareness.\n\n", attributes: body))
        credits.append(NSAttributedString(string: "github.com/pluginslab/smart-terminal", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: Self.repoURL,
        ]))
        credits.append(NSAttributedString(string: "\n\nTerminal emulation by SwiftTerm (MIT), © Miguel de Icaza.\nReleased under the MIT License.", attributes: body))
        credits.addAttribute(.paragraphStyle, value: center, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Smart Terminal",
            .applicationVersion: info["CFBundleShortVersionString"] as? String ?? "dev",
            .version: "Build " + (info["CFBundleVersion"] as? String ?? "dev"),
            .credits: credits,
        ])
        NSApp.activate()
    }

    @objc func setupAgentHandoff(_ sender: Any?) {
        let results = HandoffSetup.installAll()
        let alert = NSAlert()
        alert.messageText = "Agent Command Hand-Off"
        alert.informativeText = "Registered Smart Terminal's command hand-off with your coding agents. "
            + "Restart an agent for it to pick up the new tool.\n\n"
            + results.map { "• \($0.result)" }.joined(separator: "\n")
        alert.runModal()
    }

    @objc func importFromTerminal(_ sender: Any?) {
        let candidates: [ImportCandidate]
        do { candidates = try TerminalAppImport.scan() } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            return
        }
        guard !candidates.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No tabs found in Terminal.app."
            alert.runModal()
            return
        }
        let targetWindowID = keyWindowID ?? model.newWindow()
        guard let host = controllersWindow(targetWindowID) else { return }
        var sheetWindow: NSWindow?
        let view = ImportSheet(candidates: candidates, onImport: { [weak self] chosen in
            guard let self, let sheet = sheetWindow else { return }
            host.endSheet(sheet)
            TerminalAppImport.perform(chosen, into: targetWindowID, model: self.model) { report in
                guard !report.failed.isEmpty else { return }
                let alert = NSAlert()
                alert.messageText = "Imported \(report.tabs) tabs, with some problems"
                alert.informativeText = report.failed.joined(separator: "\n")
                alert.beginSheetModal(for: host)
            }
        }, onCancel: {
            if let sheet = sheetWindow { host.endSheet(sheet) }
        })
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: view))
        sheetWindow = sheet
        host.beginSheet(sheet)
    }

    private func controllersWindow(_ id: UUID) -> NSWindow? {
        if controllers[id] == nil { openWindow(for: id) }
        return controllers[id]?.window
    }

    @objc func closeTab(_ sender: Any?) {
        if let t = activeTabID { model.requestCloseTab(t) } else { NSApp.keyWindow?.performClose(nil) }
    }

    @objc func closeWindow(_ sender: Any?) { NSApp.keyWindow?.performClose(nil) }

    @objc func renameTab(_ sender: Any?) { model.renamingTabID = activeTabID }

    @objc func groupActiveTab(_ sender: Any?) {
        guard let t = activeTabID, let wid = keyWindowID else { return }
        if let g = model.window(wid)?.tab(t)?.groupID {
            model.editingGroupID = g
        } else {
            model.createGroup(with: t)
        }
    }

    @objc func removeActiveTabFromGroup(_ sender: Any?) {
        if let t = activeTabID { model.removeFromGroup(t) }
    }

    @objc func toggleActiveGroup(_ sender: Any?) {
        guard let t = activeTabID, let wid = keyWindowID,
              let g = model.window(wid)?.tab(t)?.groupID else { return }
        model.toggleCollapsed(g)
    }

    @objc func shiftTabLeft(_ sender: Any?) { shiftActive(-1) }
    @objc func shiftTabRight(_ sender: Any?) { shiftActive(1) }

    private func shiftActive(_ direction: Int) {
        guard let wid = keyWindowID, let t = activeTabID else { return }
        var moved = false
        model.update(wid) { moved = $0.shift(tab: t, by: direction) }
        if !moved { NSSound.beep() } // at the group's edge
    }

    @objc func moveTabToNewWindow(_ sender: Any?) {
        if let t = activeTabID { model.moveTabToNewWindow(t) }
    }

    @objc func tabHistoryBack(_ sender: Any?) {
        if let id = keyWindowID { model.goInHistory(-1, in: id) }
    }

    @objc func tabHistoryForward(_ sender: Any?) {
        if let id = keyWindowID { model.goInHistory(1, in: id) }
    }

    @objc func selectNextTab(_ sender: Any?) {
        if let id = keyWindowID { model.update(id) { $0.selectRelative(1) }; clearActive() }
    }

    @objc func selectPreviousTab(_ sender: Any?) {
        if let id = keyWindowID { model.update(id) { $0.selectRelative(-1) }; clearActive() }
    }

    @objc func selectGroupByNumber(_ sender: NSMenuItem) {
        guard let id = keyWindowID else { return }
        let recent = Array((model.tabHistory[id]?.entries ?? []).reversed())
        if TabLayout.current == .sidebar {
            // By the list's order, which also has groups without a tab here.
            let groups = model.displayedGroups(in: id)
            let i = sender.tag == 9 ? groups.count - 1 : sender.tag - 1
            guard groups.indices.contains(i) else { NSSound.beep(); return }
            let members = model.window(id)?.tabs(in: groups[i].id) ?? []
            if let tab = recent.lazy.compactMap({ r in members.first { $0.id == r } }).first ?? members.first {
                model.select(tab.id)
            }
            model.shownGroupRequest[id] = groups[i].id
            return
        }
        var ok = false
        model.update(id) { ok = $0.selectGroup(number: sender.tag, recent: recent) }
        guard ok else { NSSound.beep(); return }
        if let g = model.window(id)?.activeTab?.groupID { model.shownGroupRequest[id] = g }
        clearActive()
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        guard let id = keyWindowID else { return }
        var ok = false
        model.update(id) { ok = $0.selectAbsolute(sender.tag) }
        if ok { clearActive() } else { NSSound.beep() }
    }

    private func clearActive() {
        if let t = activeTabID { model.clearIndicators(t) }
    }

    @objc func biggerFont(_ sender: Any?) { model.sessions.setFontSize(model.sessions.fontSize + 1) }
    @objc func smallerFont(_ sender: Any?) { model.sessions.setFontSize(model.sessions.fontSize - 1) }
    @objc func resetFont(_ sender: Any?) { model.sessions.setFontSize(nil) }

    @objc func toggleSidebar(_ sender: Any?) {
        if let id = keyWindowID { model.toggleSidebar(id) }
    }

    @objc func toggleTabLayout(_ sender: Any?) {
        UserDefaults.standard.set((TabLayout.current == .strip ? TabLayout.sidebar : .strip).rawValue, forKey: TabLayout.defaultsKey)
    }

    @objc func clearScrollback(_ sender: Any?) {
        guard let t = activeTabID, let s = model.sessions.existing(t) else { return }
        s.view.getTerminal().resetToInitialState()
        s.view.send(txt: "\u{0C}") // ^L: let the shell redraw its prompt
    }

    /// Lock now, before walking away (the lock also comes on its own with the screen's).
    @objc func lockApp(_ sender: Any?) { AppLock.shared.lock() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // Locked: nothing that opens, closes or shows a tab.
        if AppLock.shared.locked { return item.action == #selector(showAbout(_:)) }
        if item.action == #selector(lockApp(_:)) { return AppLock.shared.enabled }
        let wid = keyWindowID
        let tab = activeTabID.flatMap { t in wid.flatMap { model.window($0)?.tab(t) } }
        switch item.action {
        case #selector(toggleSidebar(_:)):
            item.title = wid.map(model.isSidebarOpen) == true ? "Hide Sidebar" : "Show Sidebar"
            return wid != nil
        case #selector(toggleTabLayout(_:)):
            item.state = TabLayout.current == .sidebar ? .on : .off
            return true
        case #selector(closeTab(_:)), #selector(closeWindow(_:)):
            return NSApp.keyWindow != nil
        case #selector(reopenClosedWindow(_:)):
            return model.canReopenClosedWindow
        case #selector(toggleResumeOnOpen(_:)):
            item.state = AppModel.resumesOnOpen ? .on : .off
            return true
        case #selector(toggleUnloadIdleTabs(_:)):
            item.state = AppModel.unloadsIdleTabs ? .on : .off
            return true
        case #selector(resumeAllSessions(_:)):
            return !model.recoverableTabs.isEmpty
        case #selector(renameTab(_:)), #selector(groupActiveTab(_:)), #selector(clearScrollback(_:)):
            return tab != nil
        case #selector(removeActiveTabFromGroup(_:)), #selector(toggleActiveGroup(_:)):
            return tab?.groupID != nil
        case #selector(shiftTabLeft(_:)), #selector(shiftTabRight(_:)):
            return tab != nil
        case #selector(moveTabToNewWindow(_:)):
            return (wid.flatMap { model.window($0)?.tabs.count } ?? 0) > 1
        case #selector(tabHistoryBack(_:)):
            return wid.map { model.canGoInHistory(-1, in: $0) } ?? false
        case #selector(tabHistoryForward(_:)):
            return wid.map { model.canGoInHistory(1, in: $0) } ?? false
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)), #selector(selectTabByNumber(_:)), #selector(selectGroupByNumber(_:)):
            return wid != nil
        default:
            return true
        }
    }
}
