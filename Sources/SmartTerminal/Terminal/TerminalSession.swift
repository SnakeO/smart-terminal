import AppKit
import SwiftTerm
import SmartTerminalCore

/// SwiftTerm view with hooks for bell, output activity and appearance changes.
final class SmartTerminalView: LocalProcessTerminalView {
    var onBell: (() -> Void)?
    var onOutput: (() -> Void)?
    /// Trackpad pinch: the font size it asks for (SessionRegistry applies it to every tab).
    var onPinch: ((CGFloat) -> Void)?
    var currentFontSize: (() -> CGFloat)?
    /// The view was put in a window or taken out (its tab shown or hidden).
    var onWindowChange: (() -> Void)?

    private var pinchStart: CGFloat = 0
    private var pinchScale: CGFloat = 1

    /// Pinch on the trackpad changes the font size in whole points, live, like ⌘+ / ⌘−.
    override func magnify(with event: NSEvent) {
        guard let onPinch, let currentFontSize else { return super.magnify(with: event) }
        if event.phase == .began || pinchStart == 0 {
            pinchStart = currentFontSize()
            pinchScale = 1
        }
        pinchScale *= 1 + event.magnification
        let size = (pinchStart * pinchScale).rounded()
        if size != currentFontSize() { onPinch(size) }
        if event.phase == .ended || event.phase == .cancelled { pinchStart = 0 }
    }

    // Keep a manual text selection alive while output streams. SwiftTerm's feedPrepare wipes the
    // selection on every feed when mouse reporting is on, so during a working agent you can't
    // highlight anything to copy it. While something is selected we stop reporting the mouse to
    // the program, so feeds leave the selection be; it returns to normal the moment you click
    // away. (Over a program that grabs the mouse — a TUI — hold ⇧ to start the selection, which
    // is SwiftTerm's standard bypass.)
    override func mouseDown(with event: NSEvent) { super.mouseDown(with: event); syncMouseReporting() }
    override func mouseDragged(with event: NSEvent) { super.mouseDragged(with: event); syncMouseReporting() }
    override func mouseUp(with event: NSEvent) { super.mouseUp(with: event); syncMouseReporting() }

    private func syncMouseReporting() { allowMouseReporting = !selectionActive }

    /// Scroll-wheel shortcuts over the terminal, driven by a local monitor because SwiftTerm's own
    /// scrollWheel is `public`, not `open`, so it can't be overridden:
    /// - ⌘ + scroll: several times faster.
    /// - ⌘⌥ + scroll: jump to the top/bottom of the scrollback (shell output). Over a program that
    ///   tracks the mouse — a TUI like Claude Code — there's no terminal scrollback to jump to, so
    ///   that combo is left to the program.
    private var scrollMonitor: Any?

    private func installScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
        guard window != nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let winNum = event.windowNumber, loc = event.locationInWindow, deltaY = event.scrollingDeltaY
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.window?.windowNumber == winNum, mods.contains(.command),
                      self.convert(self.bounds, to: nil).contains(loc) else { return false }
                if mods.contains(.option) {
                    // Jump to the scrollback edge — only when the terminal owns the scrollback.
                    let reportsMouse = self.allowMouseReporting && (self.terminal?.mouseMode ?? .off) != .off
                    guard !reportsMouse, deltaY != 0 else { return false }
                    if deltaY > 0 { self.scrollUp(lines: 1_000_000) } else { self.scrollDown(lines: 1_000_000) }
                    return true
                }
                // ⌘ alone: run SwiftTerm's own scroll with the sensitivity turned up.
                let saved = self.scrollSensitivity
                self.scrollSensitivity = saved * 4
                self.scrollWheel(with: event)
                self.scrollSensitivity = saved
                return true
            }
            return handled ? nil : event
        }
    }

    override func bell(source: Terminal) {
        onBell?()
    }

    /// SwiftTerm paints the default background through `layer.backgroundColor`,
    /// which is a no-op if set before the layer exists; re-apply once hosted.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let bg = nativeBackgroundColor
        nativeBackgroundColor = bg
        installScrollMonitor() // (re)installs while hosted, tears down when the tab is hidden
        onWindowChange?()
    }

    private var lastOutputSignal = Date.distantPast

    /// Every chunk from the pty. Only output that contains a line break counts as
    /// activity: full-screen redraws (tmux's status-line clock, a TUI repainting a
    /// cell) are cursor-addressed and carry none, so they no longer re-mark a tab
    /// moments after you left it. Measured: idle tmux redraw 133 B / 0 LF, a
    /// printed line inside tmux 31 B / 1 LF. Throttled, since chunks can arrive
    /// thousands of times a second.
    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        #if DEBUG
        if ProcessInfo.processInfo.environment["SMART_TERMINAL_LOG_OUTPUT"] == "1" {
            let lf = slice.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
            DebugLog.write("output \(slice.count)B lf=\(lf)")
        }
        #endif
        guard slice.contains(10) else { return }
        let now = Date()
        if now.timeIntervalSince(lastOutputSignal) > 0.5 {
            lastOutputSignal = now
            onOutput?()
        }
    }

}

/// One shell in one tab. Owns the view for the tab's whole life so it survives
/// tab switches and moves between windows.
@MainActor
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    let tabID: UUID
    let view: SmartTerminalView
    private(set) var shellTitle: String?
    private(set) var currentDirectory: String?
    private(set) var foregroundProcess: String?
    private(set) var isRunning = false
    /// Claude Code session in the foreground, if any.
    private(set) var agent: AgentSnapshot?
    /// What to persist so this Claude session can be resumed after a restart.
    var agentRef: AgentSessionRef? {
        guard let agent, let id = agent.sessionID else { return nil }
        return AgentSessionRef(sessionID: id, title: agent.title, arguments: agents.arguments, cwd: agent.cwd,
                               providerID: agents.providerID)
    }
    private let agents = AgentWatcherCoordinator()
    /// Set while a tmux client is in front: the session it shows (persisted for after a restart).
    private(set) var tmuxSession: TmuxSessionRef?
    /// Set while ssh to tmux on another host is in front (persisted for after a restart).
    private(set) var remoteSession: RemoteSessionRef?
    private let tmux = TmuxProbe()
    /// The Claude process last seen here. Gone from the front isn't gone: it may be
    /// suspended or in another tmux window, and then it can still be resumed.
    private var lastAgentPID: pid_t = 0
    /// The ssh client `remoteSession` was read from.
    private var remotePID: pid_t = 0
    /// A program (not the shell) was in front at the last poll.
    private var programWasInFront = false
    var agentStillRunning: Bool { lastAgentPID > 0 && kill(lastAgentPID, 0) == 0 }

    var onChange: ((TerminalSession) -> Void)?
    /// Title-bar inputs changed: program title (every spinner frame), command, grid size.
    var onTerminalTitle: ((TerminalSession) -> Void)?
    /// `/rename` in the tab's Claude.
    var onRename: ((String) -> Void)? {
        get { agents.onRename }
        set { agents.onRename = newValue }
    }
    /// Terminal.app-style process part: "caffeinate ◂ claude --dangerously-skip-permissions", or "-zsh".
    private(set) var commandLine: String?
    var gridSize: (cols: Int, rows: Int) {
        let t = view.getTerminal()
        return (t.cols, t.rows)
    }
    private var lastGlyphStatus: AgentStatus?
    var onExit: ((TerminalSession, Int32?) -> Void)?
    var onBell: ((TerminalSession) -> Void)?
    var onOutput: ((TerminalSession) -> Void)?

    private var pollTimer: Timer?
    private var pollTicks = 0
    /// When the tab was last hidden (its view left the window); nil while shown. A
    /// session started without being shown (Resume All) counts as hidden from the start.
    private(set) var hiddenSince: Date? = Date()
    private var reportedOnce = false
    private let shellPath: String

    init(tabID: UUID, profile: TerminalProfile, fontSize: CGFloat?) {
        self.tabID = tabID
        self.shellPath = Self.userShell()
        self.view = SmartTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        view.processDelegate = self
        view.wantsLayer = true
        // SwiftTerm defaults to 500 lines of scrollback — too small to scroll back through or to
        // find in. Keep a generous history so Find reaches text that has scrolled off screen.
        view.getTerminal().changeScrollback(Self.scrollbackLines)
        profile.apply(to: view, fontSize: fontSize)
        view.onBell = { [weak self] in self.map { $0.onBell?($0) } }
        view.onOutput = { [weak self] in self.map { $0.onOutput?($0) } }
        tmux.onAnswer = { [weak self] in self?.poll() }
        // Shown again: catch up at once instead of at the next background tick.
        view.onWindowChange = { [weak self] in
            guard let self else { return }
            guard self.view.window != nil else { self.hiddenSince = self.hiddenSince ?? Date(); return }
            self.hiddenSince = nil
            self.poll()
        }
    }

    /// A tab you can't see is looked at every `backgroundPollEvery` seconds instead of
    /// every second: with many tabs open, each poll's libproc calls (and, in a tmux tab,
    /// a `tmux list-clients` process) add up. Bells and output still arrive at once;
    /// only cwd, title and Claude status lag by up to that long in a hidden tab.
    static let backgroundPollEvery = 5

    /// Lines of scrollback each terminal keeps (SwiftTerm's own default is only 500).
    static let scrollbackLines = 10_000

    private func tick() {
        pollTicks &+= 1
        if view.window == nil, reportedOnce, pollTicks % Self.backgroundPollEvery != 0 { return }
        poll()
    }

    var isZsh: Bool { (shellPath as NSString).lastPathComponent == "zsh" }

    /// The lines on screen, top to bottom, as text.
    func screenLines() -> [String] {
        let term = view.getTerminal()
        return (0..<term.rows).map { term.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
    }

    func start(cwd: String?) {
        guard !isRunning else { return }
        var isDir: ObjCBool = false
        let dir = cwd.flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue ? $0 : nil }
            ?? Self.homeDirectory
        currentDirectory = dir
        let shellName = (shellPath as NSString).lastPathComponent
        view.startProcess(executable: shellPath, args: [], environment: Self.environment(shell: shellPath, tabID: tabID),
                          execName: "-" + shellName, // leading dash = login shell, like Terminal.app
                          currentDirectory: dir)
        isRunning = true
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Not synchronously: start() runs inside SwiftUI's updateNSView.
        DispatchQueue.main.async { [weak self] in self?.poll() }
    }

    /// Ends the shell and everything running in it (Claude, ssh, a tmux client), and
    /// returns those processes. Callbacks are dropped first: an exit we caused must not
    /// feed back into the model (e.g. closing tabs while the app quits).
    ///
    /// With `reap`, the processes get SIGHUP now and SIGKILL after a grace period.
    /// Without, the caller does that (the app quit reaps every tab in one pass).
    /// SwiftTerm's own terminate only sends SIGTERM to the shell, which an interactive
    /// zsh ignores: closed tabs used to leave their shell and Claude running.
    @discardableResult
    func terminate(reap: Bool = true) -> [ProcessReaper.Target] {
        onExit = nil
        onChange = nil
        onTerminalTitle = nil
        pollTimer?.invalidate()
        pollTimer = nil
        var doomed: [ProcessReaper.Target] = []
        if isRunning {
            doomed = ProcessReaper.tree(of: shellPid)
            view.terminate()
        }
        isRunning = false
        if reap { ProcessReaper.hangUp(doomed, grace: Self.reapGrace, wait: false) }
        return doomed
    }

    /// How long a closed tab's processes get to exit on SIGHUP before SIGKILL.
    static let reapGrace: TimeInterval = 2

    var shellPid: pid_t { view.process?.shellPid ?? 0 }

    /// The tab's terminal device (e.g. /dev/ttys012), for matching it to an agent.
    /// Nil until the shell's pty is up.
    var ttyName: String? {
        guard let fd = view.process?.childfd else { return nil }
        return ProcessInspector.ttyName(ptyMaster: fd)
    }

    /// Name of a non-shell command running in the foreground, e.g. "vim".
    var runningCommand: String? {
        guard isRunning, let pgid = ProcessInspector.foregroundGroup(ptyFD: view.process.childfd),
              pgid != shellPid else { return nil }
        return ProcessInspector.name(of: pgid)
    }

    /// Title shown when the user has not renamed the tab.
    var autoTitle: String {
        let folder = currentDirectory.map(Self.prettyFolder) ?? "Terminal"
        if let agent {
            return agent.title ?? "Claude · \(folder)"
        }
        let base: String
        switch shellTitle.flatMap({ ShellTitle.classify($0, localHostNames: Self.localHostNames) }) {
        case .remote(let host, let path)?: base = "\(host): \(Self.prettyFolder(path))"
        case .custom(let t)?: base = t
        case .localPrompt?, nil: base = folder
        }
        if let cmd = foregroundProcess, !base.contains(cmd) { return "\(base) · \(cmd)" }
        return base
    }

    private static let localHostNames = [ProcessInfo.processInfo.hostName, Host.current().localizedName ?? ""]

    private func poll() {
        guard isRunning else { return }
        let cwd = ProcessInspector.cwd(of: shellPid) ?? currentDirectory
        let fg = runningCommand
        let pgid = ProcessInspector.foregroundGroup(ptyFD: view.process.childfd).flatMap { $0 == shellPid ? nil : $0 }
        if programWasInFront && pgid == nil { resetMouseReporting() }
        programWasInFront = pgid != nil
        // A tmux client in front: follow the pane it shows instead (its own foreground
        // group and the title its program set), and remember the session.
        var claudeGroup = pgid
        var title = shellTitle
        var newTmux: TmuxSessionRef?
        if let pgid, ProcessInspector.name(of: pgid) == "tmux",
           let tty = ProcessInspector.ttyName(ptyMaster: view.process.childfd) {
            tmux.refresh(clientPID: pgid, clientTTY: tty)
            claudeGroup = nil
            if let pane = tmux.pane {
                newTmux = TmuxSessionRef(session: pane.session, socketArgs: tmux.socketArgs)
                claudeGroup = ProcessInspector.terminalForegroundGroup(of: pane.panePID) ?? pane.panePID
                title = pane.title
            }
        } else {
            tmux.reset()
        }
        // ssh in front, attached to tmux over there: worth running again after a restart.
        var newRemote: RemoteSessionRef?
        if let pgid, ProcessInspector.name(of: pgid) == "ssh" {
            if remotePID == pgid {
                newRemote = remoteSession // the same client: its argv can't have changed
            } else {
                newRemote = ProcessInspector.arguments(of: pgid).flatMap(RemoteSessionRef.from(sshArguments:))
                remotePID = pgid
            }
        } else {
            remotePID = 0
        }
        // The agent's own tty: the tab's pty normally, or the tmux pane's tty inside tmux
        // (that's the tty omp keys its session pointer by).
        let agentTTY = newTmux == nil ? ProcessInspector.ttyName(ptyMaster: view.process.childfd) : tmux.pane?.paneTTY
        let newAgent = agents.update(foregroundPGID: claudeGroup, terminalTitle: title,
                                     titleNeedsRecord: claudeGroup != pgid, tty: agentTTY, tabID: tabID)
        if newAgent != nil { lastAgentPID = agents.pid }
        let newCommand = Self.describeCommand(leader: pgid, shell: shellPath)
        if newCommand != commandLine {
            commandLine = newCommand
            onTerminalTitle?(self)
        }
        // Always report the first poll: a tab that starts in its folder and whose shell
        // never sets a title would otherwise keep the placeholder name.
        if !reportedOnce || cwd != currentDirectory || fg != foregroundProcess || newAgent != agent || newTmux != tmuxSession || newRemote != remoteSession {
            reportedOnce = true
            currentDirectory = cwd
            foregroundProcess = fg
            agent = newAgent
            tmuxSession = newTmux
            remoteSession = newRemote
            onChange?(self)
        }
    }

    /// The shell is back in front: a program that turned on mouse or focus reporting
    /// and went away without turning it off (an ssh to tmux that dropped) would
    /// otherwise have every mouse move typed at the prompt as `35;116;1M…`.
    /// Fed to the emulator, not the shell. zsh tabs also do this in precmd (.zshenv),
    /// which is instant; this catches other shells within a poll.
    private func resetMouseReporting() {
        guard view.getTerminal().mouseMode != .off else { return }
        view.feed(text: Self.mouseReset)
    }

    static let mouseReset = "\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1005l\u{1b}[?1006l\u{1b}[?1015l\u{1b}[?1004l"

    // MARK: - LocalProcessTerminalViewDelegate

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { onTerminalTitle?(self) }
    }

    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        MainActor.assumeIsolated {
            let glyphStatus = AgentProviderCatalog.parseAnyTitle(title)?.status
            let statusFlipped = glyphStatus != lastGlyphStatus
            shellTitle = title
            lastGlyphStatus = glyphStatus
            onTerminalTitle?(self) // every frame, so the window title animates like Terminal.app's
            // Spinner frames arrive several times a second; only a busy/idle flip needs a re-read.
            if statusFlipped, glyphStatus != nil { poll() }
            onChange?(self)
        }
    }

    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        MainActor.assumeIsolated {
            // OSC 7 sends a file:// URL.
            guard let directory else { return }
            let path = URL(string: directory)?.path ?? directory
            guard !path.isEmpty, path != currentDirectory else { return }
            currentDirectory = path
            onChange?(self)
        }
    }

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        MainActor.assumeIsolated {
            isRunning = false
            pollTimer?.invalidate()
            onExit?(self, exitCode)
        }
    }

    /// "newest-child ◂ leader args…" for a foreground job, "-zsh" when the shell is in front.
    static func describeCommand(leader: pid_t?, shell: String) -> String {
        guard let leader, let args = ProcessInspector.arguments(of: leader) else {
            return "-" + (shell as NSString).lastPathComponent
        }
        var line = args.joined(separator: " ")
        if line.count > 90 { line = String(line.prefix(89)) + "…" }
        if let child = ProcessInspector.newestChild(ofLeader: leader), let name = ProcessInspector.name(of: child) {
            return "\(name) ◂ \(line)"
        }
        return line
    }

    // MARK: - Environment

    static func userShell() -> String {
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let s = String(cString: sh)
            if FileManager.default.isExecutableFile(atPath: s) { return s }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    static func environment(shell: String, tabID: UUID) -> [String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        // CLAUDE_CONFIG_DIR: the app watches Claude's files there, so the shells' `claude` must use it too.
        for key in ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING", "CLAUDE_CONFIG_DIR"] {
            if let v = inherited[key] { env[key] = v }
        }
        env["HOME"] = Self.homeDirectory
        env["USER"] = env["USER"] ?? NSUserName()
        env["LOGNAME"] = env["LOGNAME"] ?? NSUserName()
        env["PATH"] = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["SHELL"] = shell
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = inherited["LANG"] ?? "en_US.UTF-8"
        env["TERM_PROGRAM"] = "SmartTerminal"
        env["TERM_PROGRAM_VERSION"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        env.merge(ShellIntegration.environment(shell: shell, tabID: tabID, inherited: inherited)) { _, new in new }
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// `$HOME` when set, like a shell, else the account's home. (`NSHomeDirectory()`
    /// ignores `$HOME`; honouring it lets the README demo run in a clean home folder.)
    static var homeDirectory: String {
        if let h = ProcessInfo.processInfo.environment["HOME"], !h.isEmpty { return h }
        return NSHomeDirectory()
    }

    /// The path with a leading home folder shortened to `~`, as a shell prompt shows it.
    static func tildePath(_ path: String) -> String {
        let home = homeDirectory
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func prettyFolder(_ path: String) -> String {
        if path == homeDirectory || path == "~" { return "~" }
        if path == "/" { return "/" }
        return (path as NSString).lastPathComponent
    }
}
