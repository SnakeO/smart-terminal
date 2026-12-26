import Testing
@testable import SmartTerminalCore

@Suite struct StatusIconThemeTests {
    @Test func statusMapsToTheRightIconState() {
        #expect(StatusIconState.from(status: .busy, waiting: false) == .working)
        #expect(StatusIconState.from(status: .busy, waiting: true) == .working)
        #expect(StatusIconState.from(status: .waiting, waiting: false) == .needsYou)
        #expect(StatusIconState.from(status: .waiting, waiting: true) == .needsYou)
        #expect(StatusIconState.from(status: .idle, waiting: false) == .idle)
        #expect(StatusIconState.from(status: .idle, waiting: true) == .done)
    }

    @Test func nativeThemeHasNoFolderOthersDo() {
        #expect(StatusIconTheme.claudeStar.usesNativeGlyph)
        #expect(StatusIconTheme.claudeStar.assetFolder == nil)
        for theme in StatusIconTheme.allCases where theme != .claudeStar {
            #expect(!theme.usesNativeGlyph)
            #expect(theme.assetFolder != nil)
        }
    }

    @Test func stateRawValuesMatchFileNames() {
        #expect(StatusIconState.working.rawValue == "working")
        #expect(StatusIconState.idle.rawValue == "idle")
        #expect(StatusIconState.needsYou.rawValue == "needs-you")
        #expect(StatusIconState.done.rawValue == "done")
    }
}
