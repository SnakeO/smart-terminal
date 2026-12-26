import Testing
@testable import SmartTerminalCore

@Suite struct LockPromptTests {
    /// #expect can't call a mutating method itself.
    private func ask(_ prompt: inout LockPrompt, locked: Bool, active: Bool) -> Bool {
        prompt.shouldAsk(locked: locked, active: active)
    }

    @Test func asksOnceTheAppIsActiveAfterLaunch() {
        var prompt = LockPrompt()
        prompt.arm()
        #expect(!ask(&prompt, locked: true, active: false))   // still launching
        #expect(ask(&prompt, locked: true, active: true))
    }

    @Test func cancellingDoesNotAskAgain() {
        // Closing the system's dialog makes the app active again.
        var prompt = LockPrompt()
        prompt.arm()
        #expect(ask(&prompt, locked: true, active: true))
        #expect(!ask(&prompt, locked: true, active: true))
    }

    @Test func neverAsksUnlessArmed() {
        var prompt = LockPrompt()
        #expect(!ask(&prompt, locked: true, active: true))
    }

    @Test func aLockTakesBackAPendingAsk() {
        // The screen locks again, or ⇧⌘L, before the app was brought to the front.
        var prompt = LockPrompt()
        prompt.arm()
        prompt.disarm()
        #expect(!ask(&prompt, locked: true, active: true))
    }

    @Test func screenUnlockAsksAgain() {
        var prompt = LockPrompt()
        prompt.arm()
        #expect(ask(&prompt, locked: true, active: true))
        prompt.disarm()   // the screen locks
        prompt.arm()      // and unlocks
        #expect(ask(&prompt, locked: true, active: true))
    }

    @Test func unlockedNeverAsksAndForgetsThePendingAsk() {
        // Unlocked by button before the ask came due: a later manual lock must stay quiet.
        var prompt = LockPrompt()
        prompt.arm()
        #expect(!ask(&prompt, locked: false, active: true))
        #expect(!ask(&prompt, locked: true, active: true))
    }
}
