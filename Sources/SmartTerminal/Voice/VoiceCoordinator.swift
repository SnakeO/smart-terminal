import AppKit
import Observation
import SmartTerminalCore

/// Owns one dictation request end to end: push-to-talk → speech → session context → interpreter CLI
/// → validate → deliver into the chosen tab. Its observable `state` drives the HUD. A monotonically
/// increasing request id makes every late callback (speech result, CLI reply) check it still belongs
/// to the current request, so a cancelled or superseded request never delivers.
@MainActor @Observable final class VoiceCoordinator {
    enum State: Equatable {
        case idle
        case listening(partial: String)
        case transcribing
        case interpreting
        case sent(String)      // destination name
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var originWindowID: UUID?

    private weak var model: AppModel?
    private let transcriber = SpeechTranscriber()
    private var preStarted: InterpreterProcess?
    private var roster: VoiceRoutingRequest?
    private var requestID = 0

    init(model: AppModel) { self.model = model }

    private var settings: VoiceSettings { VoiceSettingsStore.shared.settings }
    private var isBusy: Bool {
        switch state { case .listening, .transcribing, .interpreting: return true; default: return false }
    }

    // MARK: Gesture entry points (called by PushToTalkMonitor)

    func beginListening() {
        guard settings.enabled, !AppLock.shared.locked, !isBusy, model != nil else { return }
        requestID += 1
        let id = requestID
        originWindowID = (NSApp.keyWindow as? TerminalWindow)?.windowID
        // Build the roster and pre-spawn the interpreter NOW, while the user is still speaking.
        roster = buildRoster()
        preStarted = spawnInterpreter()
        transcriber.onPartial = { [weak self] partial in
            guard let self, self.requestID == id, case .listening = self.state else { return }
            self.state = .listening(partial: partial)
        }
        do {
            try transcriber.start(localeID: settings.localeID, onDeviceOnly: settings.onDeviceOnly,
                                  contextualStrings: roster?.tabs.map(\.name) ?? [])
            state = .listening(partial: "")
        } catch {
            teardown(); fail(error.voiceMessage)
        }
    }

    func finishListening() {
        guard case .listening = state else { return }
        let id = requestID
        state = .transcribing
        Task { [weak self] in
            guard let self else { return }
            let transcript = await self.transcriber.finish()
            guard self.requestID == id else { return }
            await self.process(transcript: transcript, id: id)
        }
    }

    func cancel() {
        requestID += 1
        teardown()
        state = .idle
    }

    // MARK: Pipeline

    private func process(transcript: String, id: Int) async {
        guard !transcript.isEmpty else { cleanupProcess(); fail("No speech detected"); return }
        guard let base = roster else { cleanupProcess(); fail("No sessions to route to"); return }
        let request = VoiceRoutingRequest(transcript: transcript, activeTabID: base.activeTabID, tabs: base.tabs)
        state = .interpreting
        let result = await CLIInterpreter.interpret(request, settings: settings, preStarted: preStarted)
        preStarted = nil
        guard requestID == id else { return }
        switch result {
        case .failure(let error):
            fail(error.voiceMessage)
        case .success(let response):
            switch VoiceRouteValidator.validate(response, roster: request.tabs) {
            case .declined(let reason): fail(reason)
            case .deliver(let tabID, let message): deliver(tabID: tabID, message: message)
            }
        }
    }

    private func deliver(tabID: UUID, message: String) {
        guard let model else { fail("No window"); return }
        let name = model.windowID(containingTab: tabID).flatMap { model.window($0)?.tab(tabID) }?.displayTitle ?? "the agent"
        // Live-agent re-check: if the agent has gone and the tab is now a bare shell, typing the
        // message + Return would run it as a shell command. Refuse.
        guard model.agents[tabID] != nil else { fail("\(name) is no longer running"); return }
        do {
            try TabTextSender.send(message, to: tabID, model: model, alone: true, submit: true)
            state = .sent(name)
            autoHide(after: 2)
        } catch TabTextSender.Failure.pendingInput {
            fail("There's unfinished input in \(name)")
        } catch TabTextSender.Failure.locked {
            fail("Smart Terminal is locked")
        } catch {
            fail("Couldn't send to \(name)")
        }
    }

    // MARK: Context

    private func buildRoster() -> VoiceRoutingRequest {
        guard let model else { return VoiceRoutingRequest(transcript: "", activeTabID: nil, tabs: []) }
        let activeID = (NSApp.keyWindow as? TerminalWindow)?.windowID.flatMap { model.window($0)?.activeTabID }
        var tabs: [VoiceRoutingRequest.Tab] = []
        for window in model.layout.windows {
            for tab in window.tabs {
                let agent = model.agents[tab.id]
                var recent: [VoiceRoutingRequest.Message] = []
                if settings.includeRecentContext, let agent {
                    if let w = agent.waitingFor, !w.isEmpty { recent.append(.init(role: "assistant", text: "Waiting on: " + String(w.prefix(400)))) }
                    if let p = agent.lastPrompt, !p.isEmpty { recent.append(.init(role: "user", text: String(p.prefix(400)))) }
                }
                tabs.append(.init(id: tab.id.uuidString,
                                  name: tab.displayTitle,
                                  group: tab.groupID.flatMap { window.group($0) }?.name,
                                  provider: agent?.providerID.rawValue,
                                  status: agent.map { Self.statusString($0.status) },
                                  isActive: tab.id == activeID,
                                  canReceive: agent != nil,
                                  recent: recent))
            }
        }
        return VoiceRoutingRequest(transcript: "", activeTabID: activeID?.uuidString, tabs: tabs)
    }

    private func spawnInterpreter() -> InterpreterProcess? {
        guard let exe = CLIInterpreter.resolveExecutable(settings.executable) else { return nil }
        let process = InterpreterProcess()
        return process.start(executable: exe, args: settings.arguments, env: CLIInterpreter.environment()) ? process : nil
    }

    private static func statusString(_ s: AgentStatus) -> String {
        switch s { case .busy: return "working"; case .waiting: return "waiting"; case .idle: return "idle" }
    }

    // MARK: Helpers

    private func fail(_ reason: String) { state = .failed(reason); autoHide(after: 3.5) }

    private func autoHide(after: Double) {
        let id = requestID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(after))
            if self.requestID == id { self.state = .idle }
        }
    }

    private func cleanupProcess() { preStarted?.cancel(); preStarted = nil }
    private func teardown() { transcriber.cancel(); cleanupProcess(); roster = nil }
}

extension Error {
    /// A short, user-facing reason for the voice HUD.
    var voiceMessage: String {
        if let f = self as? CLIInterpreter.Failure {
            switch f {
            case .executableNotFound: return "Couldn't find the interpreter command"
            case .launchFailed: return "The interpreter couldn't start"
            case .badResponse: return "The interpreter returned an invalid response"
            }
        }
        if let f = self as? InterpreterProcess.Failure {
            return f == .timedOut ? "The interpreter timed out" : "The interpreter couldn't start"
        }
        if let f = self as? SpeechTranscriber.Failure {
            switch f {
            case .notAuthorized: return "Microphone or speech permission is off"
            case .onDeviceUnavailable: return "On-device speech isn't available for this language"
            case .recognizerUnavailable: return "Speech recognition is unavailable"
            case .noAudio: return "No microphone input"
            }
        }
        return "Something went wrong"
    }
}
