import Testing
@testable import SmartTerminalCore

@Suite struct PushToTalkGestureTests {
    @Test func validDoubleHoldStartsAndStops() {
        var g = PushToTalkGesture()
        #expect(g.handle(.controlDown(0)) == .none)
        #expect(g.handle(.controlUp(0.10)) == .none)        // a tap
        #expect(g.handle(.controlDown(0.30)) == .armHold)   // second within the interval
        #expect(g.handle(.holdElapsed) == .startListening)
        #expect(g.isListening)
        #expect(g.handle(.controlUp(2.0)) == .stopListening)
        #expect(!g.isListening)
    }

    @Test func quickDoubleTapWithoutHoldDoesNotStart() {
        var g = PushToTalkGesture()
        _ = g.handle(.controlDown(0)); _ = g.handle(.controlUp(0.10))
        #expect(g.handle(.controlDown(0.30)) == .armHold)
        #expect(g.handle(.controlUp(0.34)) == .none)        // released before holdElapsed
        #expect(!g.isListening)
    }

    @Test func slowSecondPressIsNotArmed() {
        var g = PushToTalkGesture()
        _ = g.handle(.controlDown(0)); _ = g.handle(.controlUp(0.10))
        #expect(g.handle(.controlDown(1.0)) == .none)       // >0.35 after release
    }

    @Test func longFirstPressIsNotATap() {
        var g = PushToTalkGesture()
        _ = g.handle(.controlDown(0))
        #expect(g.handle(.controlUp(0.5)) == .none)         // held too long to count as a tap
        #expect(g.handle(.controlDown(0.6)) == .none)       // a fresh first press, not armed
    }

    @Test func otherInputWhileListeningCancels() {
        var g = PushToTalkGesture()
        _ = g.handle(.controlDown(0)); _ = g.handle(.controlUp(0.10)); _ = g.handle(.controlDown(0.30)); _ = g.handle(.holdElapsed)
        #expect(g.isListening)
        #expect(g.handle(.otherInput) == .cancel)
        #expect(!g.isListening)
    }

    @Test func focusLostWhileFormingResets() {
        var g = PushToTalkGesture()
        _ = g.handle(.controlDown(0)); _ = g.handle(.controlUp(0.10)); _ = g.handle(.controlDown(0.30))
        #expect(g.handle(.focusLost) == .none)              // armed but not listening → reset
        #expect(!g.isListening)
    }
}
