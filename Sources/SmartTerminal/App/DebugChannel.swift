#if DEBUG
import AppKit
import SwiftUI
import UserNotifications
import SmartTerminalCore

/// Dev-only remote control, enabled with SMART_TERMINAL_DEBUG=1. Lets scripts
/// drive the app and snapshot windows without Screen Recording permission:
///
///   scripts/debug.sh snapshot /tmp/out.png
///   scripts/debug.sh newTab [end] | newTabInGroup | sidebar | restoreClip N | pasteClip N | group Name color | rename Title | collapse | select N
///   scripts/debug.sh type 'ls -la\n' | dump /tmp/layout.json | moveTabToNewWindow
/// UI state only the debug channel drives (a script can't hover).
@MainActor
@Observable
final class DebugUI {
    static let shared = DebugUI()
    var subagentPopover: String?
    /// A category for the sidebar layout to pick, as a click on its row would.
    var category: TabCategory?
}

@MainActor
final class DebugChannel {
    /// One channel per instance, so a test instance never receives commands meant for another.
    static var name: Notification.Name {
        let id = ProcessInfo.processInfo.environment["SMART_TERMINAL_DEBUG_ID"] ?? "dev"
        return Notification.Name("com.pluginslab.smartterminal.debug.\(id)")
    }
    private let model: AppModel
    private var debugWindows: [NSWindow] = []
    private weak var app: AppDelegate?

    init?(model: AppModel, app: AppDelegate) {
        guard ProcessInfo.processInfo.environment["SMART_TERMINAL_DEBUG"] == "1" else { return nil }
        self.model = model
        self.app = app
        DistributedNotificationCenter.default().addObserver(
            forName: Self.name, object: nil, queue: .main
        ) { [weak self] note in
            let args = (note.object as? String ?? "").components(separatedBy: "\u{1F}")
            MainActor.assumeIsolated { self?.run(args) }
        }
        NSLog("SmartTerminal: debug channel enabled")
    }

    private var keyWindowID: UUID? {
        (NSApp.keyWindow as? TerminalWindow)?.windowID ?? model.layout.windows.last?.id
    }

    private var activeTab: TerminalTab? { keyWindowID.flatMap { model.window($0)?.activeTab } }

    private func run(_ args: [String]) {
        guard let cmd = args.first else { return }
        let a1 = args.count > 1 ? args[1] : ""
        let a2 = args.count > 2 ? args[2] : ""
        switch cmd {
        case "snapshot":
            snapshot(to: a1)
        case "lock":
            AppLock.shared.lock()
        case "newTab":
            if let w = keyWindowID { model.newTab(in: w, nextToActive: a1 != "end") }
        case "closeTab":
            if let t = activeTab { model.closeTab(t.id) }
        case "closeWindow":
            // As the red button does; asks first when something runs in it.
            NSApp.windows.first { ($0 as? TerminalWindow)?.windowID == keyWindowID }?.performClose(nil)
        case "minimize":
            NSApp.windows.first { ($0 as? TerminalWindow)?.windowID == keyWindowID }?.miniaturize(nil)
        case "unloadIdle":
            // Pretends `a1` seconds have passed (default 3 h) and runs the idle unload.
            model.unloadIdleTabs(now: Date().addingTimeInterval(Double(a1) ?? 3 * 3600))
        case "newTabInGroup":
            if let g = activeTab?.groupID { model.newTab(inGroup: g) }
        case "sidebar":
            if let w = keyWindowID { model.toggleSidebar(w) }
        case "toggleGroups":
            // The toolbar's sidebar toggle, without a click.
            // Up the dev window's own responder chain, whichever app has focus.
            let win = NSApp.windows.first { $0 is TerminalWindow }
            _ = win?.firstResponder?.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil)
        case "layout":
            // strip | sidebar: the tab layout (View ▸ Tabs in Columns).
            UserDefaults.standard.set(a1, forKey: TabLayout.defaultsKey)
        case "restoreClip":
            // Puts history entry N back on the clipboard, as clicking the row does.
            if let i = Int(a1), model.clipboard.entries.indices.contains(i) {
                model.clipboard.restore(model.clipboard.entries[i])
            }
        case "pasteClip":
            // Pastes history entry N (0 = newest) into the active tab, as the row's context menu does.
            if let w = keyWindowID, let i = Int(a1), model.clipboard.entries.indices.contains(i),
               let text = model.clipboard.pasteText(for: model.clipboard.entries[i]) {
                model.paste(text, inWindow: w)
            }
        case "snapshotClaude":
            // Renders the Claude cards for a transcript (read only), in each status:
            // snapshotClaude <transcript.jsonl> <out-prefix>
            let url = URL(fileURLWithPath: a1), out = a2
            Task {
                let usage = await TranscriptScanner.shared.usage(of: url, upTo: .max, processStart: Date().addingTimeInterval(-7_900))
                for status in [AgentStatus.busy, .waiting, .idle] {
                    var agent = AgentSnapshot(status: status, title: "Claude panel for the sidebar")
                    agent.usage = usage
                    agent.startedAt = Date().addingTimeInterval(-7_900)
                    if status == .waiting { agent.waitingFor = "permission prompt" }
                    let r = ImageRenderer(content: VStack(spacing: 0) {
                        ClaudeSessionCards(agent: agent, title: "Claude panel for the sidebar", needsYou: false)
                            .padding(10).frame(width: 300)
                        ClaudeStatusBar(agent: agent, needsYou: false)
                            .frame(width: 760)
                    }.background(.background).environment(\.colorScheme, .dark))
                    r.scale = 2
                    if let img = r.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: "\(out)-\(status.rawValue).png"))
                    }
                }
            }
        case "showSubagent":
            // Opens a subagent's popover content in a window, to capture it:
            // showSubagent <session transcript.jsonl> <Agent tool_use id>
            let agent = ClaudeSubagent(id: a2, description: "Subagent activity", type: "general-purpose",
                                       background: true, status: .completed, startedAt: nil)
            let w = NSWindow(contentViewController: NSHostingController(rootView:
                SubagentPopover(agent: agent, stale: false, transcriptPath: a1)))
            w.title = "Subagent"
            w.makeKeyAndOrderFront(nil)
            debugWindows.append(w)
        case "subagentPopover":
            // Opens (N = 0 is the newest) or closes (no N) a subagent's hover popover.
            let subs = activeTab.flatMap { model.agents[$0.id]?.usage?.subagents } ?? []
            DebugUI.shared.subagentPopover = Int(a1).flatMap { n in subs.reversed().dropFirst(n).first?.id }
        case "activate":
            NSApp.activate()
            NSApp.windows.first { $0 is TerminalWindow }?.makeKeyAndOrderFront(nil)
        case "snapshotSidebar":
            // Renders the panel on its own, e.g. to check rows at a fixed size.
            guard let w = keyWindowID else { return }
            // ImageRenderer draws ScrollViews as placeholders, so rows go in a plain stack.
            let entries = model.clipboard.entries
            let panel = entries.isEmpty ? AnyView(SidebarView(windowID: w, model: model)) : AnyView(
                VStack(spacing: 6) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                        ClipRow(entry: e, isConfirmed: a2 == "confirm" && i == 1, isFlashing: i == 0,
                                copy: {}, paste: {}, delete: {})
                    }
                    Spacer()
                }.padding(10))
            let r = ImageRenderer(content: panel
                .frame(width: 280, height: 520).background(.background).environment(\.colorScheme, .dark))
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: a1))
            }
        case "category":
            // Picks a groups-column row: category all | ungrouped | <group name>
            guard let w = keyWindowID else { return }
            DebugUI.shared.category = switch a1 {
            case "all": .all
            case "ungrouped": .ungrouped
            default: model.displayedGroups(in: w).first { $0.name == a1 }.map { .group($0.id) }
            }
        case "history":
            // Back or Forward through the tabs shown: history -1|1
            if let w = keyWindowID, let d = Int(a1) { model.goInHistory(d, in: w) }
        case "newWindow":
            model.newWindow()
        case "select":
            if let w = keyWindowID, let n = Int(a1) {
                model.update(w) { $0.selectNumber(n) }
                if let t = model.window(w)?.activeTabID { model.select(t) } // same path as a click
            }
        case "rename":
            if let t = activeTab { model.rename(tab: t.id, to: a1) }
        case "tabColor":
            // tabColor <grey|blue|red|yellow|green|pink|purple|cyan|orange|default>
            if let t = activeTab { model.setTabColor(t.id, to: a1 == "default" ? nil : GroupColor(rawValue: a1)) }
        case "roomTalk": // roomTalk <on|off> — toggle "Agents can talk freely" on the active tab's group
            if let g = activeTab?.groupID { model.updateGroup(g) { $0.agentsCanTalk = (a1 != "off") } }
        case "roomProbe": // roomProbe <path> — write the active tab's room + peers as JSON
            guard let t = activeTab else { return }
            var result: [String: Any] = ["canTalk": false, "peers": []]
            if let r = model.roomPeers(of: t.id) {
                result["canTalk"] = true
                result["room"] = r.group.name
                result["peers"] = r.peers.map { ["tab": $0.tabID.uuidString, "title": $0.title] }
            }
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: a1))
        case "roomSend": // roomSend <text> — broadcast from the active tab to its room
            if let t = activeTab { _ = model.roomSend(from: t.id, to: nil, text: a1) }
        case "roomRead": // roomRead <path> — write the active tab's unread room messages as JSON
            guard let t = activeTab else { return }
            _ = model.roomRead(for: t.id, wait: 0) { res in
                let msgs = res.messages.map { ["from": $0.senderTitle, "text": $0.text] }
                try? JSONSerialization.data(withJSONObject: ["messages": msgs], options: [.prettyPrinted]).write(to: URL(fileURLWithPath: a1))
            }
        case "group":
            guard let t = activeTab else { return }
            model.createGroup(with: t.id)
            model.editingGroupID = nil
            if let g = keyWindowID.flatMap({ model.window($0)?.tab(t.id)?.groupID }) {
                model.updateGroup(g) { g in
                    g.name = a1
                    if let c = GroupColor(rawValue: a2) { g.color = c }
                }
            }
        case "joinPrevGroup":
            // Moves the active tab into the group of the tab left of it.
            guard let w = keyWindowID, let win = model.window(w), let t = win.activeTab,
                  let i = win.index(of: t.id), i > 0, let g = win.tabs[i - 1].groupID else { return }
            model.addTab(t.id, toGroup: g)
        case "toggleGroup":
            // Collapses or expands a group by name, whichever tab is active.
            if let w = keyWindowID, let g = model.window(w)?.orderedGroups.first(where: { $0.name == a1 }) {
                model.toggleCollapsed(g.id)
            }
        case "collapse":
            if let g = activeTab?.groupID { model.toggleCollapsed(g) }
        case "editGroup":
            model.editingGroupID = activeTab?.groupID
        case "renaming":
            model.renamingTabID = activeTab?.id
        case "moveTabToNewWindow":
            if let t = activeTab { model.moveTabToNewWindow(t.id) }
        case "type":
            if let t = activeTab, let s = model.sessions.existing(t.id) {
                s.view.send(txt: a1.replacingOccurrences(of: "\\n", with: "\r"))
            }
        case "typeSlow":
            // Types into the active tab one character at a time, like a person (demo recording).
            guard let t = activeTab, let session = model.sessions.existing(t.id) else { return }
            let chars = Array(a1.replacingOccurrences(of: "\\n", with: "\r"))
            for (i, c) in chars.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.045) { session.view.send(txt: String(c)) }
            }
        case "moveSession":
            // Drops a session of supermaschine's on a group by name, or ("-") on Ungrouped:
            // moveSession <session> <group>. Only notes it; nothing is opened.
            guard let w = keyWindowID else { return }
            model.performDrop(.session(a1), into: w, at: model.displayedGroups(in: w).first { $0.name == a2 }.map { .intoGroup($0.id) } ?? .end)
        case "placeSession":
            // Drops a session of supermaschine's right before another: placeSession <session> <other>.
            guard let w = keyWindowID else { return }
            let target = model.tab(showing: a2).map { DropTarget.beforeTab($0.1) } ?? .beforeSession(a2)
            model.performDrop(model.tab(showing: a1).map { .tab($0.1) } ?? .session(a1), into: w, at: target)
        case "dumpRows":
            // The session list as shown: dumpRows <file>, one category after the other.
            guard let w = keyWindowID else { return }
            let lists = [("All", TabCategory.all), ("Ungrouped", .ungrouped)] + model.displayedGroups(in: w).map { ($0.name, .group($0.id)) }
            let text = lists.map { name, c in
                "\(name): " + model.rows(in: c, window: w).map {
                    switch $0 {
                    case .tab(let t): "[" + HostSessions.rowKey(of: t, live: model.liveRemote) + "]"
                    case .unopened(let s): s.name
                    }
                }.joined(separator: " ")
            }.joined(separator: "\n")
            try? text.write(toFile: a1, atomically: true, encoding: .utf8)
        case "openSession":
            // Clicks a session of supermaschine's in the list: attaches to it for real.
            if let w = keyWindowID { model.openSession(a1, in: w) }
        case "killSession":
            // Ends a session of supermaschine's for real, without the question.
            model.killSession(a1)
        case "tabToGroup":
            // Drops the active tab on a group by name.
            guard let w = keyWindowID, let t = activeTab,
                  let g = model.displayedGroups(in: w).first(where: { $0.name == a1 }) else { return }
            model.performDrop(.tab(t.id), into: w, at: .intoGroup(g.id))
        case "deleteGroup":
            if let w = keyWindowID, let g = model.displayedGroups(in: w).first(where: { $0.name == a1 }) { model.ungroup(g.id) }
        case "dumpGroups":
            // The shared groups and what each list shows beyond the tabs.
            guard let w = keyWindowID else { return }
            var out = model.displayedGroups(in: w).map { g in
                "\(g.name) [\(g.color.rawValue)] tabs=\(model.window(w)?.tabs(in: g.id).count ?? 0) unopened="
                    + model.unopenedSessions(in: .group(g.id), window: w).map(\.name).joined(separator: ",")
            }
            out.append("Ungrouped unopened=\(model.unopenedSessions(in: .ungrouped, window: w).count) host=\(model.host.sessions.count) unreachable=\(model.host.unreachable)")
            try? out.joined(separator: "\n").write(toFile: a1, atomically: true, encoding: .utf8)
        case "dump":
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? enc.encode(model.layout).write(to: URL(fileURLWithPath: a1))
        case "probe":
            // Writes view/layer facts about the active terminal to a file.
            guard let t = activeTab, let v = model.sessions.existing(t.id)?.view else { return }
            var lines = ["frame=\(v.frame) superview=\(String(describing: v.superview)) window=\(v.window != nil)",
                         "wantsLayer=\(v.wantsLayer) layer=\(String(describing: v.layer))",
                         "layerBG=\(String(describing: v.layer?.backgroundColor))",
                         "nativeBG=\(v.nativeBackgroundColor) font=\(v.font)",
                         "shellTitle=\(model.sessions.existing(t.id)?.shellTitle ?? "nil") fg=\(model.sessions.existing(t.id)?.foregroundProcess ?? "nil") fgpid=\(ProcessInspector.foregroundGroup(ptyFD: v.process.childfd) ?? 0)",
                         "windowOpaque=\(v.window?.isOpaque ?? true) firstResponder=\(v.window?.firstResponder === v)"]
            var p: NSView? = v.superview
            while let x = p { lines.append("  ancestor \(type(of: x)) opaque=\(x.isOpaque) layerBG=\(String(describing: x.layer?.backgroundColor))"); p = x.superview }
            try? lines.joined(separator: "\n").write(toFile: a1, atomically: true, encoding: .utf8)
        case "screenText":
            // The active terminal's visible lines as text: screenText <path>
            guard let t = activeTab, let term = model.sessions.existing(t.id)?.view.getTerminal() else { return }
            let lines = (0..<term.rows).map { row in
                term.getLine(row: row)?.translateToString(trimRight: true) ?? ""
            }
            try? lines.joined(separator: "\n").write(toFile: a1, atomically: true, encoding: .utf8)
        case "shift":
            // Same path as the menu item (⌃←/⌃→).
            if Int(a1) == -1 { app?.shiftTabLeft(nil) } else { app?.shiftTabRight(nil) }
        case "key":
            // key <keyCode> <mods: c=ctrl o=opt s=shift m=cmd>. Goes through the real event queue.
            guard let code = UInt16(a1), let window = NSApp.orderedWindows.first(where: { $0 is TerminalWindow }) else { return }
            var flags: NSEvent.ModifierFlags = []
            if a2.contains("c") { flags.insert(.control) }
            if a2.contains("o") { flags.insert(.option) }
            if a2.contains("s") { flags.insert(.shift) }
            if a2.contains("m") { flags.insert(.command) }
            let arrows: [UInt16: Int] = [123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey,
                                         125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey]
            if arrows[code] != nil { flags.formUnion([.function, .numericPad]) }
            let chars = arrows[code].map { String(UnicodeScalar($0)!) } ?? ""
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: chars,
                                            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        case "resize":
            if let w = Double(a1), let h = Double(a2), let win = NSApp.orderedWindows.first(where: { $0 is TerminalWindow }) {
                win.setContentSize(NSSize(width: w, height: h))
            }
        case "wintitle":
            // Appends the front window's title to a file (sample it repeatedly to see animation).
            let t = (NSApp.orderedWindows.first { $0 is TerminalWindow }?.title ?? "-") + "\n"
            if let h = FileHandle(forWritingAtPath: a1) { h.seekToEndOfFile(); h.write(Data(t.utf8)); try? h.close() }
            else { try? t.write(toFile: a1, atomically: true, encoding: .utf8) }
        case "resume":
            if let t = activeTab { model.resumeAgent(t.id) }
        case "state":
            // agents, attention and badge, as JSON lines
            var out = ["badge=\(NSApp.dockTile.badgeLabel ?? "-") attention=\(model.attention.count)"]
            let titles = Dictionary(model.layout.windows.flatMap(\.tabs).map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { a, _ in a })
            out.append("activity dots: " + model.activity.compactMap { titles[$0] }.sorted().joined(separator: ", "))
            for (id, a) in model.agents {
                let title = model.layout.windows.lazy.compactMap { $0.tab(id) }.first?.displayTitle ?? "?"
                out.append("\(title): \(a.status.rawValue) waitingFor=\(a.waitingFor ?? "-") attention=\(model.attention.contains(id))")
            }
            for tab in model.layout.windows.flatMap(\.tabs) where tab.agentSession != nil || tab.tmuxSession != nil || tab.remoteSession != nil {
                let rec = model.recovery(tab.id).map { "\($0)" } ?? "-"
                out.append("saved \(tab.displayTitle): claude=\(tab.agentSession?.sessionID ?? "-") cwd=\(tab.agentSession?.cwd ?? "-") tmux=\(tab.tmuxSession?.session ?? "-") \(tab.tmuxSession?.socketArgs ?? []) remote=\(tab.remoteSession?.host ?? "-") recovery=\(rec)")
            }
            let path = a1
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                out.insert("notifications=\(settings.authorizationStatus.rawValue) (2=authorized, 1=denied, 0=not asked) alerts=\(settings.alertSetting.rawValue)", at: 0)
                try? out.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            }
        case "sessionRefs":
            // what "Copy Claude Session Reference" puts on the clipboard, per tab
            let lines = model.layout.windows.flatMap(\.tabs).compactMap { tab in
                ClaudeSessionReference(tab: tab, agent: model.agents[tab.id]).map { "\(tab.displayTitle): \($0.prompt)" }
            }
            try? lines.joined(separator: "\n").write(toFile: a1, atomically: true, encoding: .utf8)
        case "importScan":
            // Dry run: what an import would do, without touching anything.
            let text: String
            do {
                let found = try TerminalAppImport.scan()
                text = TerminalImportPlan.groups(found).map { g in
                    "[\(g.name)]\n" + g.members.map { c in
                        "  \(c.tty) win=\(c.terminalWindowID) sel=\(c.selectedByDefault) title=\(c.tabTitle ?? "-") kind=\(c.kind)"
                    }.joined(separator: "\n")
                }.joined(separator: "\n")
            } catch { text = "error: \(error.localizedDescription)" }
            try? text.write(toFile: a1, atomically: true, encoding: .utf8)
        case "importTTYs":
            // Real import, restricted to the given ttys (comma-separated), for tests on throwaway windows.
            let ttys = Set(a1.split(separator: ",").map(String.init))
            if let w = keyWindowID, let found = try? TerminalAppImport.scan() {
                TerminalAppImport.perform(found.filter { ttys.contains($0.tty) }, into: w, model: model) { r in
                    DebugLog.write("import done tabs=\(r.tabs) handedOver=\(r.handedOver) tmux=\(r.tmux) failed=\(r.failed)")
                }
            }
        case "resumeAll":
            model.resumeAll()
        case "quit":
            NSApp.terminate(nil)
        default:
            NSLog("SmartTerminal debug: unknown command \(cmd)")
        }
    }

    /// Renders every window (frame view + content) to PNG via the layer tree, which
    /// composites translucent layers correctly. Behind-window blur is not captured.
    /// Multiple windows get -0, -1… suffixes.
    private func snapshot(to path: String) {
        let windows = NSApp.windows.compactMap { $0 as? TerminalWindow }.filter(\.isVisible)
        for (i, window) in windows.enumerated() {
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let scale = window.backingScaleFactor
            let size = view.bounds.size
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { continue }
            ctx.scaleBy(x: scale, y: scale)
            // Layer rendering drops SwiftTerm's background; paint it underneath.
            ctx.setFillColor(model.sessions.profile.background.withAlphaComponent(1).cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            if !layer.isGeometryFlipped, view.isFlipped {
                ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
            }
            layer.render(in: ctx)
            // Layer rendering loses the terminal's content; draw it on top from cacheDisplay.
            if let term = model.window(window.windowID)?.activeTab.flatMap({ model.sessions.existing($0.id)?.view }),
               term.window === window, let trep = term.bitmapImageRepForCachingDisplay(in: term.bounds) {
                term.cacheDisplay(in: term.bounds, to: trep)
                let r = term.convert(term.bounds, to: view)
                let flippedY = view.isFlipped ? r.minY : r.minY
                let dst = CGRect(x: r.minX, y: flippedY, width: r.width, height: r.height)
                ctx.setFillColor(model.sessions.profile.background.withAlphaComponent(1).cgColor)
                ctx.fill(dst)
                if let cg = trep.cgImage { ctx.draw(cg, in: dst) }
            }
            let out = windows.count == 1 ? path : path.replacingOccurrences(of: ".png", with: "-\(i).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }
}

#endif
