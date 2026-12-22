package com.termux.terminal;

import static org.junit.Assert.assertEquals;

import org.junit.Test;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.List;

/** Copies from the remote side, in the form tmux sends them: ESC ] 52 ; ; base64 BEL. */
public class Osc52Test {
    private final List<String> copies = new ArrayList<>();
    private final List<Boolean> failures = new ArrayList<>(); // true = too large

    private final TerminalEmulator emulator = new TerminalEmulator(new TerminalOutput() {
        @Override public void write(byte[] data, int offset, int count) {}
        @Override public void titleChanged(String oldTitle, String newTitle) {}
        @Override public void onCopyTextToClipboard(String text) { copies.add(text); }
        @Override public void onCopyFailed(boolean tooLarge) { failures.add(tooLarge); }
        @Override public void onPasteTextFromClipboard() {}
        @Override public void onBell() {}
        @Override public void onColorsChanged() {}
    }, 80, 24, 10, 20, 2000, null);

    /** In the 16 KB pieces the app reads from SSH. */
    private void feed(String s) {
        byte[] b = s.getBytes(StandardCharsets.UTF_8);
        for (int i = 0; i < b.length; i += 16384) {
            byte[] piece = Arrays.copyOfRange(b, i, Math.min(b.length, i + 16384));
            emulator.append(piece, piece.length);
        }
    }

    private static String osc52(String text, String end) {
        return "\033]52;;" + Base64.getEncoder().encodeToString(text.getBytes(StandardCharsets.UTF_8)) + end;
    }

    private String screen() { return emulator.getScreen().getTranscriptText(); }

    private void assertCopied(String text) {
        assertEquals(Collections.singletonList(text), copies);
        assertEquals(Collections.emptyList(), failures);
        assertEquals("", screen());
    }

    @Test public void shortCopyWithAccentsAndEmoji() {
        feed(osc52("olá ação 🎉\nline 2", "\007"));
        assertCopied("olá ação 🎉\nline 2");
    }

    @Test public void endsWithStringTerminatorToo() {
        feed(osc52("hello", "\033\\"));
        assertCopied("hello");
    }

    @Test public void justOverTheOldLimit() {
        feed(osc52("x".repeat(6142), "\007"));
        assertCopied("x".repeat(6142));
    }

    @Test public void largestCopy() {
        // "52;;" plus the base64 fills the limit exactly.
        String text = "x".repeat((TerminalEmulator.MAX_OSC52_STRING_LENGTH - 4) / 4 * 3);
        feed(osc52(text, "\007"));
        assertCopied(text);
    }

    @Test public void tooLargeIsDroppedWholeAndReportedOnce() {
        for (String end : new String[]{"\007", "\033\\"}) {
            copies.clear();
            failures.clear();
            feed(osc52("x".repeat(2_000_000), end));
            assertEquals(Collections.emptyList(), copies);
            assertEquals(Collections.singletonList(true), failures);
            assertEquals("", screen());
        }
        feed(osc52("next", "\007") + "shown");
        assertEquals(Collections.singletonList("next"), copies);
        assertEquals("shown", screen());
    }

    @Test public void connectionDroppedMidCopyDoesNotSwallowTheScreen() {
        String whole = osc52("x".repeat(100_000), "\007");
        feed(whole.substring(0, 50_000));
        feed("\033[2J\033[Hredrawn");
        assertEquals("redrawn", screen());
        assertEquals(Collections.emptyList(), copies);
        assertEquals(Collections.singletonList(false), failures);
    }

    @Test public void connectionDroppedMidTooLargeCopyDoesNotSwallowTheScreen() {
        feed(osc52("x".repeat(2_000_000), ""));
        feed("\033[2J\033[Hredrawn");
        assertEquals("redrawn", screen());
        assertEquals(Collections.singletonList(true), failures);
    }

    @Test public void invalidBase64IsReported() {
        feed("\033]52;c;***\007");
        assertEquals(Collections.emptyList(), copies);
        assertEquals(Collections.singletonList(false), failures);
    }

    @Test public void clipboardReadRequestsAreIgnored() {
        feed("\033]52;c;?\007");
        assertEquals(Collections.emptyList(), copies);
        assertEquals(Collections.emptyList(), failures);
        assertEquals("", screen());
    }

    @Test public void otherOscsKeepTheSmallLimitAndDoNotSpill() {
        feed("\033]2;" + "t".repeat(20_000) + "\007shown");
        assertEquals("shown", screen());
        assertEquals(Collections.emptyList(), failures);
    }
}
