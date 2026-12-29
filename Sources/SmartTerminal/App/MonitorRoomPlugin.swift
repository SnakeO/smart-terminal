import AppKit
import Foundation
import SmartTerminalCore

/// Connects Smart Terminal to the MonitorRoom iPad app as a plugin (protocol 1).
///
/// MonitorRoom shows Mac windows on an iPad; a tap on an agent should land on its exact
/// tab. We tell it about every open tab ("places") and about the non-Claude agents running
/// in them, and we handle "go" (select a tab and bring its window forward). MonitorRoom
/// already tracks Claude Code itself, so Claude is reported as a place but left out of the
/// agents list to avoid showing twice.
///
/// Transport: one JSON object per line over the Unix socket
/// `~/Library/Application Support/MonitorRoom/plugins.sock`. If the socket isn't there
/// (MonitorRoom not running) we retry every few seconds; after any drop we reconnect and
/// resend hello + the full lists. The person allows the plugin once in MonitorRoom.
@MainActor
final class MonitorRoomPlugin {
    static let shared = MonitorRoomPlugin()
    weak var model: AppModel?

    private static var socketPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/MonitorRoom/plugins.sock")
    }

    private let ioQueue = DispatchQueue(label: "com.pluginslab.smartterminal.window-mirror")
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var inBuf = Data()
    private var lastPlaces = ""
    private var lastAgents = ""
    private var retrying = false
    /// Set when the socket drops mid-write, so a later publish() reconnects instead of writing to a dead fd.
    private var stopped = true

    func start() { stopped = false; connect() }

    func stop() {
        stopped = true
        teardown()
    }

    // MARK: - Connection

    private func scheduleRetry() {
        guard !retrying, !stopped else { return }
        retrying = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.retrying = false
            self?.connect()
        }
    }

    private func connect() {
        guard fd < 0, !stopped else { return }
        let path = Self.socketPath
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < cap else { return } // path too long: nothing we can do
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { raw in
            raw.withMemoryRebound(to: CChar.self, capacity: cap) { dst in
                path.withCString { strncpy(dst, $0, cap - 1) }
            }
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { scheduleRetry(); return }
        // Without SO_NOSIGPIPE, a write() after MonitorRoom has gone raises SIGPIPE and kills the
        // whole app with no crash report. Make write() fail with EPIPE instead so send() just drops.
        var noSigPipe: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &addr) { ap in
            ap.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard connected else { close(s); scheduleRetry(); return }
        fd = s
        inBuf = Data(); lastPlaces = ""; lastAgents = ""
        startReading()
        sendHello()
        publish()
        observe()
    }

    private func teardown() {
        readSource?.cancel(); readSource = nil
        if fd >= 0 { close(fd); fd = -1 }
    }

    private func dropAndRetry() {
        teardown()
        scheduleRetry()
    }

    private func startReading() {
        // The source fires on ioQueue, NOT the main actor. Two things are needed to survive that:
        // (1) the handler MUST be @Sendable. startReading() is in a @MainActor class, so an
        //     ordinary closure literal here is inferred main-actor-isolated, and the Swift 6
        //     runtime asserts that isolation on ENTRY to the handler — before its first line —
        //     which traps (SIGTRAP in dispatch_assert_queue) because it runs on ioQueue. @Sendable
        //     makes the handler non-isolated so no entry check happens. (Capturing fd is not
        //     enough on its own: the trap fires before any line of the body runs.)
        // (2) never touch @MainActor self synchronously here — hop to main for received/dropAndRetry.
        let readFD = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: ioQueue)
        src.setEventHandler { @Sendable [weak self] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = read(readFD, &chunk, chunk.count)
            if n <= 0 { DispatchQueue.main.async { self?.dropAndRetry() }; return }
            let data = Data(chunk[0..<n])
            DispatchQueue.main.async { self?.received(data) }
        }
        readSource = src
        src.resume()
    }

    private func send(_ object: [String: Any]) {
        guard fd >= 0 else { return }
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A) // newline-delimited
        let ok = data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
            var off = 0
            while off < buf.count {
                let n = write(fd, buf.baseAddress!.advanced(by: off), buf.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        if !ok { dropAndRetry() }
    }

    // MARK: - Outgoing

    private func sendHello() {
        send(["type": "hello", "protocol": 1, "id": "com.pluginslab.smartterminal",
              "name": "Smart Terminal", "can": ["go", "type", "alone"]])
    }

    /// Re-registers on every model change (withObservationTracking fires once), then republishes.
    private func observe() {
        guard let model else { return }
        withObservationTracking {
            _ = NSApp.windows.compactMap { $0 as? TerminalWindow }.map { tw in
                tw.windowID.flatMap { model.window($0) }.map { ($0.tabs, $0.activeTabID) }
            }
            _ = model.agents
        } onChange: { [weak self] in
            DispatchQueue.main.async { guard let self, self.fd >= 0 else { return }; self.publish(); self.observe() }
        }
    }

    /// Sends places and agents, but only the lists that changed since last time.
    private func publish() {
        guard fd >= 0, let model else { return }
        let places = currentPlaces(model)
        if let json = Self.stable(["type": "places", "places": places]), json != lastPlaces {
            lastPlaces = json
            send(["type": "places", "places": places])
        }
        let agents = currentAgents(model)
        if let json = Self.stable(["type": "agents", "agents": agents]), json != lastAgents {
            lastAgents = json
            send(["type": "agents", "agents": agents])
        }
    }

    private static func stable(_ object: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Every tab in every open window. `id` is our stable tab UUID; `window` is the macOS
    /// window number (a forward-ordering hint — not stable across a restart, so MonitorRoom
    /// matches by `id`). Tabs not open in a window (unopened / remote tmux) have no window
    /// and are skipped.
    private func currentPlaces(_ model: AppModel) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for tw in NSApp.windows.compactMap({ $0 as? TerminalWindow }) {
            guard tw.isVisible || tw.isMiniaturized, let wid = tw.windowID, let layout = model.window(wid) else { continue }
            for tab in layout.tabs {
                var place: [String: Any] = ["id": tab.id.uuidString,
                                            "title": tab.displayTitle,
                                            "window": tw.windowNumber,
                                            "selected": layout.activeTabID == tab.id]
                if let session = model.sessions.existing(tab.id) {
                    if let tty = session.ttyName { place["tty"] = tty }
                    if session.shellPid > 0 { place["pid"] = Int(session.shellPid) }
                }
                out.append(place)
            }
        }
        return out
    }

    /// The agents MonitorRoom can't see on its own: oh-my-pi and Antigravity. It tracks
    /// Claude and Codex itself (and de-dupes by tty if we sent them too).
    private static let ownAgentKinds: Set<String> = ["claude", "codex"]
    private func currentAgents(_ model: AppModel) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for (tabID, snap) in model.agents where !Self.ownAgentKinds.contains(snap.providerID.rawValue) {
            guard model.windowID(containingTab: tabID) != nil else { continue } // only tabs we also report as places
            var agent: [String: Any] = ["id": tabID.uuidString,
                                        "kind": snap.providerID.rawValue,
                                        "name": snap.title ?? model.window(model.windowID(containingTab: tabID)!)?
                                            .tabs.first(where: { $0.id == tabID })?.displayTitle ?? snap.providerID.rawValue,
                                        "status": Self.status(snap.status),
                                        "place": tabID.uuidString]
            if let text = snap.waitingFor ?? snap.lastPrompt, !text.isEmpty { agent["text"] = text }
            if let started = snap.startedAt { agent["since"] = Int(started.timeIntervalSince1970) }
            out.append(agent)
        }
        return out
    }

    private static func status(_ s: AgentStatus) -> String {
        switch s {
        case .busy: "working"
        case .waiting: "waiting"
        case .idle: "idle"
        }
    }

    // MARK: - Incoming

    private func received(_ data: Data) {
        inBuf.append(data)
        while let nl = inBuf.firstIndex(of: 0x0A) {
            let line = inBuf[inBuf.startIndex..<nl]
            inBuf.removeSubrange(inBuf.startIndex...nl)
            guard !line.isEmpty, let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        switch obj["type"] as? String {
        case "welcome":
            break // allowed; our hello + lists are already on the way
        case "go":
            let request = obj["request"]
            guard let model, let place = obj["place"] as? String, let tabID = UUID(uuidString: place),
                  model.windowID(containingTab: tabID) != nil else {
                result(obj["request"], ok: false, reason: "That tab has closed")
                return
            }
            bringForward(tabID, model: model)
            result(request, ok: true)
        case "type":
            handleType(obj)
        default:
            break // ignore unknown types we don't advertise (watch, …)
        }
    }

    /// Enters text into a tab as if typed there, without selecting it or coming forward. `submit`
    /// presses Return after; `alone` types only when nothing is half-written on the input line.
    /// Control characters are stripped; a multi-line text goes in as one bracketed paste when the
    /// program has that mode on. Refused while the app is locked.
    private func handleType(_ obj: [String: Any]) {
        let request = obj["request"]
        if AppLock.shared.locked {
            result(request, ok: false, reason: "Smart Terminal is locked")
            return
        }
        guard let model, let place = obj["place"] as? String, let tabID = UUID(uuidString: place),
              model.windowID(containingTab: tabID) != nil, let session = model.sessions.existing(tabID) else {
            result(request, ok: false, reason: "That tab has closed")
            return
        }
        if obj["alone"] as? Bool == true, Self.hasPendingInput(session) {
            result(request, ok: false, reason: "Something is half-written there")
            return
        }
        let text = Self.stripControlCharacters(obj["text"] as? String ?? "")
        if !text.isEmpty {
            let crText = text.replacingOccurrences(of: "\n", with: "\r")
            if session.view.getTerminal().bracketedPasteMode, text.contains("\n") {
                session.view.send(txt: "\u{1b}[200~"); session.view.send(txt: crText); session.view.send(txt: "\u{1b}[201~")
            } else {
                session.view.send(txt: crText)
            }
        }
        if obj["submit"] as? Bool == true { session.view.send(txt: "\r") }
        result(request, ok: true)
    }

    /// True when the input line has something the person is part-way through typing, so `alone`
    /// typing holds off. We read the text BEFORE the cursor (a dim suggestion sits after it) and
    /// strip a leading prompt; anything left is real input. If we can't read it, we say yes.
    private static func hasPendingInput(_ session: TerminalSession) -> Bool {
        let term = session.view.getTerminal()
        let (cx, cy) = term.getCursorLocation()
        guard cx > 0, let line = term.getLine(row: cy)?.translateToString(trimRight: false) else { return cx > 0 }
        let chars = Array(line)
        let before = String(chars[0 ..< min(cx, chars.count)])
        let prompt = CharacterSet(charactersIn: " \t│┃╎|>❯›»⟩$#%◆*")
        return !before.trimmingCharacters(in: prompt).isEmpty
    }

    /// Keeps newlines (they become the paste content) and drops other control characters.
    private static func stripControlCharacters(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars where u == "\n" || !(u.value < 0x20 || u.value == 0x7F) { out.append(u) }
        return String(out)
    }

    private func result(_ request: Any?, ok: Bool, reason: String? = nil) {
        var msg: [String: Any] = ["type": "result", "ok": ok]
        if let request { msg["request"] = request }
        if let reason { msg["reason"] = reason }
        send(msg)
    }

    private func bringForward(_ tabID: UUID, model: AppModel) {
        model.select(tabID)
        guard let wid = model.windowID(containingTab: tabID),
              let win = NSApp.windows.compactMap({ $0 as? TerminalWindow }).first(where: { $0.windowID == wid }) else { return }
        if win.isMiniaturized { win.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}
