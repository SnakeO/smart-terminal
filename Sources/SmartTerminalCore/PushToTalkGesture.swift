import Foundation

/// Pure, testable timing state machine for the push-to-talk gesture: press Control, release it,
/// press the SAME Control again and HOLD — that starts listening; releasing it stops. A single
/// press, a slow sequence, a quick double-tap without the hold, or any other key cancels it.
///
/// AppKit-free on purpose. The monitor feeds it timestamped events and arms a short hold timer when
/// asked (`.armHold`), then feeds `.holdElapsed`.
public struct PushToTalkGesture {
    public static let maxFirstPress = 0.25   // a tap: Control up within this of Control down
    public static let maxTapInterval = 0.35  // second press must come within this of the first release
    public static let minHold = 0.12         // second press held at least this long → listening

    public enum Event: Equatable {
        case controlDown(Double)   // timestamp (NSEvent.timestamp)
        case controlUp(Double)
        case holdElapsed           // the hold timer fired
        case otherInput            // any non-gesture key/click — cancels a forming gesture
        case focusLost             // window/app lost focus or locked
    }

    public enum Action: Equatable {
        case none
        case armHold        // start a `minHold`-second timer that will send `.holdElapsed`
        case startListening
        case stopListening
        case cancel         // abort an in-progress listen (discard)
    }

    private enum State: Equatable {
        case idle
        case firstDown(Double)
        case waitingSecond(Double)   // time of the first release
        case secondDown(Double)
        case listening
    }

    private var state: State = .idle

    public init() {}

    public var isListening: Bool { state == .listening }

    public mutating func handle(_ event: Event) -> Action {
        switch (state, event) {
        case let (.idle, .controlDown(t)):
            state = .firstDown(t); return .none

        case let (.firstDown(t0), .controlUp(t1)):
            state = (t1 - t0 <= Self.maxFirstPress) ? .waitingSecond(t1) : .idle
            return .none

        case let (.waitingSecond(t1), .controlDown(t2)):
            if t2 - t1 <= Self.maxTapInterval { state = .secondDown(t2); return .armHold }
            state = .firstDown(t2); return .none   // too slow: treat as a fresh first press

        case (.secondDown, .holdElapsed):
            state = .listening; return .startListening

        case (.secondDown, .controlUp):
            state = .idle; return .none            // released before the hold: just a double-tap

        case (.listening, .controlUp):
            state = .idle; return .stopListening

        case (.listening, .focusLost), (.listening, .otherInput):
            state = .idle; return .cancel

        case (.idle, _), (.listening, _):
            return .none                           // ignore stray events in terminal states

        default:
            // Any other event (otherInput / focusLost / stray controlUp) while forming the gesture
            // resets to idle without starting anything.
            state = .idle; return .none
        }
    }

    public mutating func reset() { state = .idle }
}
