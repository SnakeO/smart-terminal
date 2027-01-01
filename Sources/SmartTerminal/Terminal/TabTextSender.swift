import AppKit
import SmartTerminalCore

/// Types text into a tab's pty as if typed there, without selecting it or bringing it forward — the
/// shared path for MonitorRoom's "type" command and (later) voice dictation.
///
/// Refuses when the app is locked, the tab has closed, or — with `alone` — the input line already
/// has something half-written. A multi-line text goes in as one bracketed paste when the program
/// has that mode on; control characters are stripped (newlines kept). It never resolves a tab by
/// any fallback: an unknown id is a closed tab, never the active one.
@MainActor
enum TabTextSender {
    enum Failure: Error, Equatable {
        case locked
        case tabClosed
        case pendingInput
    }

    /// Sends `text` into `tabID`'s pty. `submit` presses Return after. `alone` holds off when the
    /// input line is half-written.
    static func send(_ text: String, to tabID: UUID, model: AppModel, alone: Bool, submit: Bool) throws {
        if AppLock.shared.locked { throw Failure.locked }
        guard model.windowID(containingTab: tabID) != nil, let session = model.sessions.existing(tabID) else {
            throw Failure.tabClosed
        }
        if alone, hasPendingInput(session) { throw Failure.pendingInput }
        let clean = stripControlCharacters(text)
        if !clean.isEmpty {
            let crText = clean.replacingOccurrences(of: "\n", with: "\r")
            if session.view.getTerminal().bracketedPasteMode, clean.contains("\n") {
                session.view.send(txt: "\u{1b}[200~"); session.view.send(txt: crText); session.view.send(txt: "\u{1b}[201~")
            } else {
                session.view.send(txt: crText)
            }
        }
        if submit { session.view.send(txt: "\r") }
    }

    /// True when the input line has something the person is part-way through typing. Reads the text
    /// BEFORE the cursor (a dim suggestion sits after it) and strips a leading prompt; anything left
    /// is real input. If we can't read it, we say yes.
    static func hasPendingInput(_ session: TerminalSession) -> Bool {
        let term = session.view.getTerminal()
        let (cx, cy) = term.getCursorLocation()
        guard cx > 0, let line = term.getLine(row: cy)?.translateToString(trimRight: false) else { return cx > 0 }
        let chars = Array(line)
        let before = String(chars[0 ..< min(cx, chars.count)])
        let prompt = CharacterSet(charactersIn: " \t│┃╎|>❯›»⟩$#%◆*")
        return !before.trimmingCharacters(in: prompt).isEmpty
    }

    /// Keeps newlines (they become the paste content) and drops other control characters.
    static func stripControlCharacters(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars where u == "\n" || !(u.value < 0x20 || u.value == 0x7F) { out.append(u) }
        return String(out)
    }
}
