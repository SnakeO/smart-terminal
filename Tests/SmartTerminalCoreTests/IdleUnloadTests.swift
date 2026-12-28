import Testing
@testable import SmartTerminalCore

@Suite struct IdleUnloadTests {
    private func unload(_ hidden: Double, tmux: Bool = true, agent: AgentStatus? = nil, attention: Bool = false) -> Bool {
        IdleUnload.shouldUnload(hiddenFor: hidden, after: 7200, inTmux: tmux, agent: agent, wantsAttention: attention)
    }

    @Test func hiddenTmuxTabUnloadsAfterThreshold() {
        #expect(unload(7200))                         // a plain tmux shell, idle long enough
        #expect(!unload(7199))
    }

    @Test func keepsWhatWouldLoseSomething() {
        #expect(!unload(99999, tmux: false))          // a plain shell or Claude here: unloading ends it
        #expect(!unload(99999, agent: .idle))        // idle-looking, but may hold a live connection (scheduled jobs)
        #expect(!unload(99999, agent: .busy))        // working: its finish would go unnoticed
        #expect(!unload(99999, agent: .waiting))     // a permission prompt waits for you
        #expect(!unload(99999, attention: true))     // a bell not yet seen
    }
}
