import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct KeyboardShortcutTests {
    @Test func displayUsesAppleModifierOrder() {
        let c = KeyCombo(key: "]", modifiers: KeyCombo.command | KeyCombo.shift)
        #expect(c.displayCaps == ["⇧", "⌘", "]"]) // ⌃⌥⇧⌘ order, key last
        #expect(c.display == "⇧⌘]")
        #expect(c.has(KeyCombo.command))
        #expect(!c.has(KeyCombo.option))
    }

    @Test func keyLabelsSpecialKeys() {
        #expect(KeyCombo.keyLabel("\t") == "⇥")
        #expect(KeyCombo.keyLabel(" ") == "Space")
        #expect(KeyCombo.keyLabel("a") == "A")
        #expect(KeyCombo.keyLabel("]") == "]")
    }

    @Test func defaultsAreTabBrackets() {
        #expect(ShortcutAction.nextTab.defaultCombo.key == "]")
        #expect(ShortcutAction.previousTab.defaultCombo.key == "[")
        #expect(ShortcutAction.nextTab.defaultCombo.has(KeyCombo.command | KeyCombo.shift))
    }

    @Test func combosRoundTripThroughJSON() throws {
        let c = KeyCombo(key: "t", modifiers: KeyCombo.command | KeyCombo.control)
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(KeyCombo.self, from: data) == c)
    }
}
