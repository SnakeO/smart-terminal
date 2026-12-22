package com.pluginslab.smartterminal.pad.dictation

import com.pluginslab.smartterminal.pad.dictation.CommandAssist.Outcome
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.TimeUnit

class CommandAssistTest {
    @Test fun parsesCommandsAndQuestions() {
        assertEquals(Outcome.Command("ls -la"), CommandAssist.parse("\n  CMD: `ls -la`\nmore"))
        assertEquals(Outcome.Ask("Which folder?"), CommandAssist.parse("ASK: Which folder?"))
        // Not in the format, or an empty command: shown, never typed.
        assertEquals(Outcome.Ask("rm -rf /"), CommandAssist.parse("rm -rf /"))
        assertEquals(Outcome.Ask("CMD:"), CommandAssist.parse("CMD: "))
        assertThrows(Exception::class.java) { CommandAssist.parse(" \n") }
    }

    @Test fun readsStreamedLines() {
        assertEquals("" to "CMD", CommandAssist.delta("""data: {"choices":[{"delta":{"content":"CMD"}}]}"""))
        assertEquals("hm" to "", CommandAssist.delta("""data: {"choices":[{"delta":{"reasoning_content":"hm","content":null}}]}"""))
        assertEquals("hm" to "", CommandAssist.delta("""data: {"choices":[{"delta":{"reasoning_content":null,"reasoning":"hm"}}]}"""))
        assertNull(CommandAssist.delta("data: [DONE]"))
        assertNull(CommandAssist.delta("""data: {"choices":[]}"""))
        assertNull(CommandAssist.delta(""))
    }

    @Test fun warnsAboutRiskyCommands() {
        for (c in listOf("rm -rf build", "sudo ls", "git push --force", "git reset --hard HEAD~1", "pkill node", "echo x > /etc/hosts")) {
            assertNotNull(c, CommandAssist.warning(c))
        }
        for (c in listOf("ls -la", "git push", "git status", "docker ps", "rmdir empty")) assertNull(c, CommandAssist.warning(c))
    }

    @Test fun parsesConfig() {
        assertEquals(CommandAssist.Config("http://h/v1", "", "code"), CommandAssist.Config.parse("""{"endpoint":"http://h/v1"}"""))
        assertNull(CommandAssist.Config.parse(""))
    }

    /** The script goes through a real sh: its quoting and its `$`s survive Kotlin's. */
    @Test fun contextScriptRuns() {
        val dir = java.io.File.createTempFile("it's a", " dir").apply { delete(); mkdirs() }
        try {
            java.io.File(dir, "marker.txt").writeText("")
            val p = ProcessBuilder("sh", "-c", CommandAssist.contextScript(dir.path)).redirectErrorStream(true)
                // No docker, and a home without any shell history.
                .apply { environment()["PATH"] = "/usr/bin:/bin"; environment()["HOME"] = dir.path; environment()["SHELL"] = "/bin/zsh" }
                .start()
            val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
            assertTrue(p.waitFor(10, TimeUnit.SECONDS))
            assertTrue(out, out.contains("shell: /bin/zsh"))
            assertTrue(out, out.contains(dir.name))
            assertTrue(out, out.contains("marker.txt"))
            assertTrue(out, out.contains("recent shell history:"))
        } finally {
            dir.deleteRecursively()
        }
    }
}
