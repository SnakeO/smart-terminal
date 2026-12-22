package com.pluginslab.smartterminal.pad.dictation

import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Voice commands for a plain shell, as on the iPad: what you said, plus where the pane is
 * (host, folder, a listing, recent history, the screen), goes to llm-router once, and the one
 * command it answers with is typed into the terminal without Return. You read it and press
 * return yourself. One round: it gets it or it asks, never a follow-up.
 *
 * The endpoint and key come from `~/.config/smart-terminal/assist.json` on the host, read over
 * the app's SSH connection like Glossa's config, so nothing is kept on the device.
 */
class CommandAssist(private val config: Config) {
    data class Config(val endpoint: String, val apiKey: String, val model: String) {
        companion object {
            fun parse(json: String): Config? = runCatching {
                val o = JSONObject(json)
                Config(o.getString("endpoint"), o.optString("apiKey"), o.optString("model", "code"))
            }.getOrNull()
        }
    }

    sealed interface Outcome {
        data class Command(val text: String) : Outcome
        data class Ask(val question: String) : Outcome
    }

    /** Streams the answer, calling [progress] with the text so far. Blocking. */
    fun compose(request: String, context: String, screen: String?, progress: (String) -> Unit): Outcome {
        val url = runCatching { URL(config.endpoint) }.getOrNull()?.takeIf { it.host.isNotEmpty() }
            ?: throw Exception("The endpoint in $CONFIG_PATH is not a URL.")
        var user = "Terminal:\n$context"
        if (!screen.isNullOrEmpty()) user += "\n\nLast lines on screen:\n$screen"
        user += "\n\nRequest: $request"
        val body = JSONObject()
            .put("model", config.model).put("stream", true).put("max_tokens", 400).put("temperature", 0)
            .put("messages", JSONArray()
                .put(JSONObject().put("role", "system").put("content", SYSTEM))
                .put(JSONObject().put("role", "user").put("content", user)))
        val conn = (url.openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"; doOutput = true; connectTimeout = 15_000; readTimeout = 60_000
            setRequestProperty("Content-Type", "application/json")
            if (config.apiKey.isNotEmpty()) setRequestProperty("Authorization", "Bearer ${config.apiKey}")
        }
        try {
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
            val code = conn.responseCode
            if (code != 200) {
                val text = conn.errorStream?.readBytes()?.toString(Charsets.UTF_8) ?: ""
                throw Exception("Command assist failed: HTTP $code ${text.take(120)}")
            }
            val reasoning = StringBuilder()
            val content = StringBuilder()
            conn.inputStream.bufferedReader().forEachLine { line ->
                val (r, c) = delta(line) ?: return@forEachLine
                reasoning.append(r); content.append(c)
                progress((if (content.isEmpty()) reasoning else content).toString().replace("\n", " "))
            }
            return parse(content.toString())
        } finally {
            conn.disconnect()
        }
    }

    companion object {
        const val CONFIG_PATH = "~/.config/smart-terminal/assist.json"

        /** What the host tells about the pane's folder, in one round trip (with the config). */
        fun contextScript(path: String): String {
            val p = if (path.isEmpty()) "~" else "'" + path.replace("'", "'\\''") + "'"
            val d = "$"
            return """
                cd $p 2>/dev/null || cd
                echo "host: $(hostname) ($(. /etc/os-release 2>/dev/null; echo "${d}PRETTY_NAME"))"
                echo "user: $(whoami)   shell: ${d}SHELL"
                echo "cwd: $(pwd)"
                b=$(git branch --show-current 2>/dev/null) && [ -n "${d}b" ] && echo "git branch: ${d}b"
                echo "ls -Ap (first 60):"; ls -Ap 2>/dev/null | head -60
                d=$(docker ps --format '{{.Names}}' 2>/dev/null | tr '\n' ' ') && [ -n "${d}d" ] && echo "docker containers: ${d}d"
                echo "recent shell history:"; tail -n 15 ~/.zsh_history 2>/dev/null | sed 's/^: [0-9]*:[0-9]*;//'
            """.trimIndent()
        }

        private val SYSTEM = """
            You turn a spoken request into ONE shell command, to be typed into the terminal described below. The user reads it and presses return; you never run anything.
            Reply with exactly one line and nothing else:
            CMD: <the command>
            or, when it can't be a sensible command (unclear, not a terminal task, or you'd have to guess a path or name you can't see in the context):
            ASK: <one short question>
            Rules: one line, chain steps with && if needed. Write for the shell named in the context. In zsh: never put ! in a pattern or in double quotes (history expansion breaks it), and a pattern that matches nothing is an error, so for hidden files use zsh's *(D) or *(ND) instead of bash idioms like .[!.]* (sizes of everything here: du -sh -- *(D) | sort -hr). Keep commands as light as the request: the entries here, not the whole tree below. You're already typing into the right terminal: never wrap the command in ssh, tmux send-keys or similar. Prefer names you can see in the context (folders in the listing, docker containers) over guessing. "start claude" means running `claude`. Never use echo or printf to talk to the user: if it isn't a terminal task, ASK. No markdown, no explanation, no backticks.
        """.trimIndent()

        /** One streamed line's reasoning and content, or null when it carries neither. */
        fun delta(line: String): Pair<String, String>? {
            if (!line.startsWith("data: ") || line.contains("[DONE]")) return null
            val d = runCatching {
                JSONObject(line.substring(6)).getJSONArray("choices").getJSONObject(0).getJSONObject("delta")
            }.getOrNull() ?: return null
            // A JSON null isn't a string here (optString would give "null").
            fun text(key: String) = d.opt(key) as? String
            return (text("reasoning_content") ?: text("reasoning") ?: "") to (text("content") ?: "")
        }

        fun parse(raw: String): Outcome {
            val line = raw.lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() }
                ?: throw Exception("No command came back.")
            fun rest(prefix: String) = line.takeIf { it.startsWith(prefix) }
                ?.removePrefix(prefix)?.trim()?.trim('`')?.takeIf { it.isNotEmpty() }
            rest("CMD:")?.let { return Outcome.Command(it) }
            rest("ASK:")?.let { return Outcome.Ask(it) }
            return Outcome.Ask(line)   // not in the format: show it rather than type it
        }

        private val checks = listOf(
            """\brm\s+(-[a-zA-Z]*[rf]|--recursive|--force)""" to "deletes files",
            """\bsudo\b""" to "runs as root",
            """\b(dd|mkfs(\.\w+)?|fdisk|parted|wipefs)\b""" to "writes to a disk",
            """\bgit\s+push\b.*(-f\b|--force)""" to "force-pushes",
            """\bgit\s+(reset\s+--hard|clean\s+-[a-zA-Z]*f)""" to "throws away changes",
            """\b(shutdown|reboot|halt|poweroff)\b""" to "stops the machine",
            """\b(kill|pkill|killall)\b""" to "stops processes",
            """\bchmod\s+(-R\s+)?[0-7]*777\b|\bchown\s+-R\b""" to "changes permissions widely",
            """>\s*/(etc|boot|dev)/""" to "overwrites a system file",
        ).map { (pattern, what) -> Regex(pattern) to what }

        /** Commands worth a second look before return: deleting, privileges, disks, force pushes. */
        fun warning(command: String): String? = checks.firstOrNull { (r, _) -> r.containsMatchIn(command) }
            ?.let { (_, what) -> "Careful: this $what. Check it before return." }
    }
}
