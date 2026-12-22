package com.pluginslab.smartterminal.pad.dictation

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.pluginslab.smartterminal.pad.remote.Host
import com.pluginslab.smartterminal.pad.remote.TerminalPane
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import kotlin.math.log10
import kotlin.math.sqrt

/**
 * Dictation into the session in front, as on the iPad: record here, send the audio to the
 * Whisper server in the host's Glossa config with the glossary and the text before the
 * cursor as the prompt, and type the result into the tmux pane. Tap to start, tap to stop.
 * No settings on the device: `~/.config/glossa/config.json` and `glossary.txt` are read
 * over the SSH connection, so the Mac's Glossa, the iPad and this share one server.
 */
class Dictation(private val context: Context) {
    sealed interface State {
        data object Idle : State
        data object Starting : State
        data object Recording : State
        data object Transcribing : State
        /** Command mode: the request went to the model; the text so far. */
        data class Composing(val text: String) : State
        /** Command mode: what the model asked back, or a warning about the typed command. */
        data class Notice(val message: String) : State
        data class Failed(val message: String) : State
    }

    var state: State by mutableStateOf(State.Idle)
        private set
    /** Recent loudness (0..1, newest last) for the key bar's waveform; cleared per recording. */
    val levels = mutableStateListOf<Float>()

    val isActive: Boolean get() = state == State.Recording || state == State.Transcribing || state == State.Starting ||
        state is State.Composing

    /** Set by the activity: asks for the microphone, then calls back with the answer. */
    var requestMicrophone: ((granted: (Boolean) -> Unit) -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var config: Config? = null
    @Volatile private var glossary: List<String> = emptyList()
    /** For a plain shell, what was said becomes a command (see [CommandAssist]). */
    @Volatile private var assist: CommandAssist.Config? = null
    @Volatile private var assistContext = ""
    private var commandMode = false
    private var configThread: Thread? = null
    private var recorder: Thread? = null
    @Volatile private var recording = false
    private val pcm = ByteArrayOutputStream()

    /** [commandIn]: the pane's folder when it runs a plain shell (no Claude): then what you
     *  say becomes a command typed for you, not the words themselves. */
    fun toggle(host: Host, pane: TerminalPane, commandIn: String? = null) = when (state) {
        State.Recording -> stop(pane)
        State.Starting, State.Transcribing, is State.Composing -> Unit
        else -> start(host, commandIn)
    }

    private fun start(host: Host, folder: String?) {
        main.removeCallbacks(clear)
        state = State.Starting
        commandMode = folder != null
        val ask = requestMicrophone
        if (ask == null) begin(host, folder) else ask { ok -> if (ok) begin(host, folder) else fail("Microphone access is off for Smart Terminal. Turn it on in Settings → Apps → Smart Terminal → Permissions.") }
    }

    @SuppressLint("MissingPermission")
    private fun begin(host: Host, folder: String?) {
        // Config and glossary while you talk: two files, one round trip (plus the assist's
        // config and the folder's context in command mode).
        configThread = Thread {
            var script = "cat ${Config.PATH} 2>/dev/null; echo '@@GLOSSA@@'; cat ${Config.GLOSSARY_PATH} 2>/dev/null"
            if (folder != null) script += "; echo '@@ASSIST@@'; cat ${CommandAssist.CONFIG_PATH} 2>/dev/null; " +
                "echo '@@CONTEXT@@'; " + CommandAssist.contextScript(folder)
            val out = host.runBlocking("sh -c " + Host.quote(script)) ?: ""
            val extra = out.substringAfter("@@ASSIST@@\n", "")
            assist = CommandAssist.Config.parse(extra.substringBefore("@@CONTEXT@@\n"))
            assistContext = extra.substringAfter("@@CONTEXT@@\n", "")
            val parts = out.substringBefore("@@ASSIST@@\n").split("@@GLOSSA@@\n")
            config = Config.parse(parts[0])
            glossary = if (parts.size > 1) Config.glossary(parts[1]) else emptyList()
        }.apply { start() }
        levels.clear()
        synchronized(pcm) { pcm.reset() }
        val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val rec = try {
            AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(min, RATE))
        } catch (e: Exception) { fail("No microphone input."); return }
        if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); fail("No microphone input."); return }
        recording = true
        rec.startRecording()
        state = State.Recording
        recorder = Thread({
            val buf = ShortArray(800)   // 50 ms at 16 kHz, one waveform bar each
            // Android's voice-recognition input comes in much quieter than the iPad's (no
            // gain), so a fixed -50…0 dBFS scale barely moved. The bars follow the loudest
            // level so far instead (falling back slowly), over a -60 dBFS floor.
            var peak = -30.0
            var loudest = -120.0
            val bytes = ByteBuffer.allocate(buf.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            while (recording) {
                val n = rec.read(buf, 0, buf.size)
                if (n <= 0) continue
                var sum = 0.0
                bytes.clear()
                for (i in 0 until n) { val v = buf[i] / 32768.0; sum += v * v; bytes.putShort(buf[i]) }
                synchronized(pcm) { pcm.write(bytes.array(), 0, n * 2) }
                val db = 20 * log10(maxOf(sqrt(sum / n), 1e-6))
                loudest = maxOf(loudest, db)
                peak = maxOf(db, peak - 0.05, -30.0)
                val level = ((db + 60) / (peak + 60)).coerceIn(0.0, 1.0).let { it * it }.toFloat()
                main.post { levels.add(level); if (levels.size > 400) levels.removeRange(0, levels.size - 400) }
            }
            rec.stop(); rec.release()
            Log.i(TAG, "loudest %.1f dBFS".format(loudest))
        }, "dictation-rec").apply { start() }
    }

    private fun stop(pane: TerminalPane) {
        recording = false
        recorder?.join(500)
        val samples = synchronized(pcm) { pcm.toByteArray() }
        val seconds = samples.size / 2.0 / RATE
        val before = pane.textBeforeCursor(config?.contextChars ?: 300)
        val commands = commandMode
        val screen = if (commands) pane.screenText(30) else null
        state = State.Transcribing
        Thread({
            configThread?.join(10_000)
            val c = config
            if (c == null || c.endpoint.isEmpty()) {
                main.post { fail("No dictation config on the host. Put Glossa's config.json at ~/.config/glossa/ there (endpoint, apiKey, model).") }
                return@Thread
            }
            if (seconds < c.minSeconds) { main.post { state = State.Idle }; return@Thread }
            // In command mode the shell prompt isn't dictated text: only the glossary helps.
            val prompt = Config.prompt(glossary, if (c.useContext && !commands) before else null)
            try {
                val started = System.currentTimeMillis()
                val text = transcribe(c, wav(samples), prompt)
                Log.i(TAG, "transcribed in ${System.currentTimeMillis() - started} ms")
                if (commands) command(text, screen, pane)
                else main.post { insert(text, before, pane); state = State.Idle }
            } catch (e: Exception) {
                Log.w(TAG, "transcribe", e)
                main.post { fail(e.message ?: e.javaClass.simpleName) }
            }
        }, "dictation-send").start()
    }

    private fun insert(raw: String, before: String?, pane: TerminalPane) {
        var text = raw.trim().replace("\n", " ")
        if (text.isEmpty()) return
        // Whisper's non-speech markers: [BLANK_AUDIO], (silence), [Music] …
        if ((text.startsWith("[") && text.endsWith("]")) || (text.startsWith("(") && text.endsWith(")"))) return
        val last = before?.lastOrNull()
        if (last != null && !last.isWhitespace() && last !in "([{\"'“‘") text = " $text"
        pane.write(text)
    }

    /** One round: the request and the pane's context to the model, its one command typed
     *  without Return, or its question shown in the key bar. Off the main thread. */
    private fun command(raw: String, screen: String?, pane: TerminalPane) {
        val request = raw.trim()
        if (request.isEmpty() || (request.startsWith("[") && request.endsWith("]"))) {
            main.post { state = State.Idle }
            return
        }
        val config = assist
            ?: throw Exception("No command assist config on the host: ${CommandAssist.CONFIG_PATH} (endpoint, apiKey, model).")
        main.post { state = State.Composing("\u201C$request\u201D") }
        val started = System.currentTimeMillis()
        val outcome = CommandAssist(config).compose(request, assistContext, screen) { text ->
            if (text.isNotEmpty()) main.post { if (state is State.Composing) state = State.Composing(text) }
        }
        Log.i(TAG, "assist in ${System.currentTimeMillis() - started} ms")
        main.post {
            when (outcome) {
                is CommandAssist.Outcome.Command -> {
                    pane.write(outcome.text)
                    val warning = CommandAssist.warning(outcome.text)
                    if (warning != null) notice(warning) else state = State.Idle
                }
                is CommandAssist.Outcome.Ask -> notice(outcome.question)
            }
        }
    }

    private val clear = Runnable { if (state is State.Failed || state is State.Notice) state = State.Idle }

    /** Shown in the key bar for a while, then gone. */
    private fun notice(message: String) = show(State.Notice(message), 10_000)

    private fun fail(message: String) {
        Log.w(TAG, "failed: $message")
        show(State.Failed(message), 6000)
    }

    private fun show(s: State, millis: Long) {
        state = s
        main.removeCallbacks(clear)
        main.postDelayed(clear, millis)
    }

    /** One multipart POST in the OpenAI `/v1/audio/transcriptions` shape. */
    private fun transcribe(c: Config, wav: ByteArray, prompt: String): String {
        val boundary = "----SmartTerminal-${UUID.randomUUID()}"
        val conn = (URL(c.endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"; doOutput = true; connectTimeout = 15_000; readTimeout = 60_000
            setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
            if (c.apiKey.isNotEmpty()) setRequestProperty("Authorization", "Bearer ${c.apiKey}")
        }
        val body = ByteArrayOutputStream()
        fun field(name: String, value: String) =
            body.write("--$boundary\r\nContent-Disposition: form-data; name=\"$name\"\r\n\r\n$value\r\n".toByteArray())
        field("model", c.model)
        field("response_format", "json")
        field("temperature", "0.0")
        if (c.language.isNotEmpty()) field("language", c.language)
        if (prompt.isNotEmpty()) field("prompt", prompt)
        body.write("--$boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".toByteArray())
        body.write(wav)
        body.write("\r\n--$boundary--\r\n".toByteArray())
        conn.outputStream.use { it.write(body.toByteArray()) }
        val code = conn.responseCode
        val text = (if (code in 200..299) conn.inputStream else conn.errorStream)?.readBytes()?.toString(Charsets.UTF_8) ?: ""
        if (code !in 200..299) throw Exception("Transcription failed: HTTP $code ${text.take(120)}")
        return JSONObject(text).optString("text", null) ?: throw Exception("Transcription failed: unexpected response.")
    }

    private fun wav(pcm16: ByteArray): ByteArray {
        val b = ByteBuffer.allocate(44 + pcm16.size).order(ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray()).putInt(36 + pcm16.size).put("WAVE".toByteArray())
        b.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
        b.put("data".toByteArray()).putInt(pcm16.size).put(pcm16)
        return b.array()
    }

    /** Glossa's config.json; only the keys dictation needs. */
    data class Config(
        val endpoint: String = "", val apiKey: String = "", val model: String = "whisper-1",
        val language: String = "en", val useContext: Boolean = true, val contextChars: Int = 300,
        val minSeconds: Double = 0.4,
    ) {
        companion object {
            const val PATH = "~/.config/glossa/config.json"
            const val GLOSSARY_PATH = "~/.config/glossa/glossary.txt"

            fun parse(json: String): Config? = runCatching {
                val o = JSONObject(json)
                Config(o.optString("endpoint"), o.optString("apiKey"), o.optString("model", "whisper-1"),
                    o.optString("language", "en"), o.optBoolean("useContext", true), o.optInt("contextChars", 300),
                    o.optDouble("minSeconds", 0.4))
            }.getOrNull()

            /** One term per line; `#` lines and blanks skipped (Glossa's format). */
            fun glossary(text: String) = text.split("\n").map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }

            /** Vocabulary first, the text before the cursor last, so context is what gets cut. */
            fun prompt(glossary: List<String>, before: String?): String = listOfNotNull(
                glossary.takeIf { it.isNotEmpty() }?.let { "Vocabulary: " + it.joinToString(", ") + "." },
                before?.trim()?.takeIf { it.isNotEmpty() },
            ).joinToString("\n")
        }
    }

    companion object {
        private const val TAG = "Dictation"
        private const val RATE = 16_000
    }
}
