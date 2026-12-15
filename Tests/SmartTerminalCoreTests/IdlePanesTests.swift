import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct IdlePanesTests {
    @Test func releasesOnlyPanesHiddenLongEnough() {
        var seen: [String: Date] = [:]
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        // a, b, c opened; a in front.
        #expect(IdlePanes.sweep(open: ["a", "b", "c"], lastShown: &seen, selected: "a", now: t0).isEmpty)
        // 20 min later b is shown for a while, then a again.
        #expect(IdlePanes.sweep(open: ["a", "b", "c"], lastShown: &seen, selected: "b", now: t0 + 1200).isEmpty)
        // 31 min after the start: c was never shown since opening, b 11 min ago, a in front.
        #expect(IdlePanes.sweep(open: ["a", "b", "c"], lastShown: &seen, selected: "a", now: t0 + 1860) == ["c"])
        #expect(seen["c"] == nil)
        // The one in front is never let go, however long.
        #expect(IdlePanes.sweep(open: ["a", "b"], lastShown: &seen, selected: "a", now: t0 + 99_999) == ["b"])
    }

    @Test func forgetsClosedSessions() {
        var seen: [String: Date] = ["gone": Date(timeIntervalSince1970: 0)]
        _ = IdlePanes.sweep(open: ["a"], lastShown: &seen, selected: "a", now: Date())
        #expect(seen.keys.sorted() == ["a"])
    }
}
