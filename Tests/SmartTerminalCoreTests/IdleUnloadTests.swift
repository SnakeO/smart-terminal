import Testing
@testable import SmartTerminalCore

@Suite struct IdleUnloadTests {
    private func unload(_ hidden: Double, tmux: Bool = true, agent: AgentStatus? = nil, attention: Bool = false) -> Bool {
        IdleUnload.shouldUnload(hiddenFor: hidden, after: 7200, inTmux: tmux, agent: agent, wantsAttention: attention)
    }

    @Test func hiddenTmuxTabUnloadsAfterThreshold() {
        #expect(unload(7200))
        #expect(unload(9000, agent: .idle))
        #expect(!unload(7199))
    }

    @Test func keepsWhatWouldLoseSomething() {
        #expect(!unload(99999, tmux: false))          // a plain shell or Claude here: unloading ends it
        #expect(!unload(99999, agent: .busy))        // working: its finish would go unnoticed
        #expect(!unload(99999, agent: .waiting))     // a permission prompt waits for you
        #expect(!unload(99999, attention: true))     // a bell not yet seen
    }
}
