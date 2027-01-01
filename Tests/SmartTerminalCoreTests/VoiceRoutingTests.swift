import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct VoiceRoutingTests {
    private let idA = "A1111111-1111-4111-8111-111111111111"
    private func roster(canReceive: Bool = true) -> [VoiceRoutingRequest.Tab] {
        [.init(id: idA, name: "monitor-room", group: nil, provider: "claude", status: "idle",
               isActive: false, canReceive: canReceive, recent: [])]
    }

    @Test func normalizeFolds() {
        #expect(VoiceName.normalize("Monitor-Room") == "monitor room")
        #expect(VoiceName.normalize("MONITOR_ROOM") == "monitor room")
        #expect(VoiceName.normalize("  monitor   room ") == "monitor room")
    }

    @Test func parsesJSONAmidProse() {
        let out = "Sure, here is the route:\n{\"tabID\":\"\(idA)\",\"message\":\"Please make the text bigger.\"}\nDone."
        let r = VoiceRoutingResponse.parse(out)
        #expect(r?.tabID == idA)
        #expect(r?.message == "Please make the text bigger.")
    }

    @Test func validDeliver() {
        let r = VoiceRoutingResponse(tabID: idA, message: "Please make the text bigger.")
        #expect(VoiceRouteValidator.validate(r, roster: roster()) ==
                .deliver(tabID: UUID(uuidString: idA)!, message: "Please make the text bigger."))
    }

    @Test func declinesUnknownOrIneligibleOrUnsafe() {
        // unknown id (valid UUID not in roster)
        let unknown = VoiceRoutingResponse(tabID: "B2222222-2222-4222-8222-222222222222", message: "hi")
        if case .declined = VoiceRouteValidator.validate(unknown, roster: roster()) {} else { Issue.record("should decline unknown") }
        // not eligible
        let ineligible = VoiceRoutingResponse(tabID: idA, message: "hi")
        if case .declined = VoiceRouteValidator.validate(ineligible, roster: roster(canReceive: false)) {} else { Issue.record("should decline ineligible") }
        // control chars / multiline
        let multiline = VoiceRoutingResponse(tabID: idA, message: "line1\nline2")
        if case .declined = VoiceRouteValidator.validate(multiline, roster: roster()) {} else { Issue.record("should decline multiline") }
        // command-looking
        let cmd = VoiceRoutingResponse(tabID: idA, message: "/rm -rf")
        if case .declined = VoiceRouteValidator.validate(cmd, roster: roster()) {} else { Issue.record("should decline command") }
        // null destination
        let none = VoiceRoutingResponse(tabID: nil, message: nil, reason: "ambiguous")
        if case .declined("ambiguous") = VoiceRouteValidator.validate(none, roster: roster()) {} else { Issue.record("should relay reason") }
    }
}
