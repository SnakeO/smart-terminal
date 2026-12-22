package com.pluginslab.smartterminal.pad.remote

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.res.Configuration
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.Toast
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.termux.terminal.TerminalSession
import com.termux.terminal.TerminalSessionClient
import com.termux.view.TerminalView
import com.termux.view.TerminalViewClient
import net.schmizz.sshj.connection.channel.direct.Session
import net.schmizz.sshj.connection.channel.direct.SessionChannel
import java.io.OutputStream
import java.util.concurrent.Executors
import kotlin.math.roundToInt

/**
 * One tab's terminal: Termux's view fed by an SSH shell channel that runs
 * `tmux attach-session -t =<session>` on the host (attach only: a session closed
 * elsewhere must not come back when this pane reconnects; new ones are made first). Lives as long as the process, not the
 * activity, so rotating or resizing the window keeps the screen and the connection.
 */
class TerminalPane(private val appContext: Context, private val host: Host, val session: String) {
    enum class State { Idle, Attaching, Attached, Ended }

    var state by mutableStateOf(State.Idle)
        private set
    var lastError: String? by mutableStateOf(null)
        private set

    private val main = Handler(Looper.getMainLooper())
    /** Writes and resizes go out in order, off the main thread. Never blocks on reading:
     *  the read loop has its own thread, or it would hold this one forever. */
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var sshSession: Session? = null
    @Volatile private var shell: Session.Command? = null
    @Volatile private var out: OutputStream? = null
    /** The text area, in cells and in pixels. */
    private data class Size(val columns: Int, val rows: Int, val width: Int, val height: Int)
    @Volatile private var size: Size? = null

    /** Ctrl latched from the key bar: goes with the next key typed. */
    var ctrl by mutableStateOf(false)
    /** A pinch here settled on a new font size (already saved): the other panes follow. */
    var onFontSize: ((Int) -> Unit)? = null

    private val transport = object : TerminalSession.Transport {
        override fun write(data: ByteArray, offset: Int, count: Int) {
            val copy = data.copyOfRange(offset, offset + count)
            io.execute { runCatching { out?.apply { write(copy); flush() } } }
        }

        override fun resize(columns: Int, rows: Int, widthPixels: Int, heightPixels: Int) {
            val first = size == null
            val new = Size(columns, rows, widthPixels, heightPixels)
            size = new
            if (first && state == State.Idle) attach()
            // The real size, whenever it changes, including right after the channel opens
            // (the iPad lesson: tmux drew wider than the screen when this was missed).
            // In pixels too: with 0 there, tmux (3.5+) asks the terminal itself, and an answer
            // that arrives in pieces ends up typed into the pane (";30;64t"; the iPad's fix).
            io.execute { runCatching { sshSession?.resize(new) } }
        }
    }

    private fun Session.resize(s: Size) =
        (this as SessionChannel).changeWindowDimensions(s.columns, s.rows, s.width, s.height)

    val terminal = TerminalSession(transport, 10_000, SessionClient())

    val view: TerminalView = TerminalView(appContext, null).apply {
        setTerminalViewClient(ViewClient())
        Theme.apply(this)
        isFocusable = true
        isFocusableInTouchMode = true
        attachSession(terminal)
    }

    /** Takes the view out of whatever held it last (a previous layout after rotation). */
    fun detachedView(): TerminalView = view.also { (it.parent as? ViewGroup)?.removeView(it) }

    /** Starts the channel once the view knows its size. */
    fun attach() {
        if (state == State.Attaching || state == State.Attached) return
        val initial = size ?: return
        state = State.Attaching
        Thread({
            try {
                val c = host.connectBlocking()
                val s = c.startSession()
                s.allocatePTY("xterm-256color", initial.columns, initial.rows, initial.width, initial.height, emptyMap())
                // A login shell first, so a tmux server started here gets the user's PATH.
                val cmd = s.exec("exec \"\$SHELL\" -lc " + Host.quote("exec tmux attach-session -t " + Host.quote("=$session")))
                sshSession = s
                shell = cmd
                out = cmd.outputStream
                // Whatever size the view has now, on the writer thread so it stays in order.
                io.execute { size?.let { now -> runCatching { s.resize(now) } } }
                main.post { lastError = null; state = State.Attached }
                val input = cmd.inputStream
                val buf = ByteArray(16 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    val chunk = buf.copyOf(n)
                    main.post { terminal.feed(chunk, chunk.size) }
                }
            } catch (e: Exception) {
                Log.w(TAG, "attach $session", e)
                main.post { lastError = e.message ?: e.javaClass.simpleName }
            }
            runCatching { sshSession?.close() }
            sshSession = null; shell = null; out = null
            main.post { state = State.Ended }
        }, "ssh-read-$session").start()
    }

    /** Back after the connection dropped: open a new channel. */
    fun reattach() {
        if (state == State.Ended || state == State.Idle) { state = State.Idle; attach() }
    }

    fun write(text: String) = terminal.write(text)

    /** An arrow key, in the form the program in front asked for (application cursor mode). */
    fun arrow(direction: Char) {
        val app = terminal.emulator?.isCursorKeysApplicationMode == true
        write((if (app) "\u001bO" else "\u001b[") + direction)
    }

    /** The cursor's line before the cursor, for Whisper's prompt: in a Claude Code prompt
     *  box that is the sentence being dictated so far. */
    fun textBeforeCursor(maxChars: Int): String? {
        val e = terminal.emulator ?: return null
        val x = e.cursorCol
        if (x <= 0) return null
        val text = e.screen.getSelectedText(0, e.cursorRow, x - 1, e.cursorRow).trimEnd()
        return text.takeLast(maxChars).ifEmpty { null }
    }

    /** The screen's last lines up to the cursor's, for the command assist's context
     *  (tmux's status line is below the cursor, so it's left out). */
    fun screenText(lines: Int): String {
        val e = terminal.emulator ?: return ""
        return e.screen.getSelectedText(0, maxOf(0, e.cursorRow - lines + 1), e.mColumns - 1, e.cursorRow).trim('\n')
    }

    /** The session went away on the host: stop reading. */
    fun close() {
        runCatching { sshSession?.close() }
        io.shutdown()
    }

    /** The key bar's keyboard button: the only thing that raises the on-screen keyboard. */
    fun showKeyboard() {
        view.requestFocus()
        appContext.getSystemService(InputMethodManager::class.java).showSoftInput(view, 0)
    }

    fun hideKeyboard() {
        ctrl = false
        appContext.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(view.windowToken, 0)
    }

    /** Where the pinch has got to, between whole sizes; [shown] is the size on screen. */
    private var zoom = Theme.fontSize(appContext).toFloat()
    private var shown = Theme.fontSize(appContext)
    private val settle = Runnable {
        Theme.saveFontSize(appContext, shown)
        onFontSize?.invoke(shown)
    }

    /** Another pane's pinch changed the size: follow it. */
    fun followFontSize(size: Int) {
        zoom = size.toFloat()
        if (size == shown) return
        shown = size
        Theme.setFontSize(view, size)
    }

    /** Pinch changes the font size live, in whole steps (tmux gets the new columns and rows
     *  at each one). There is no end-of-pinch callback, so it settles shortly after the last. */
    private fun pinch(factor: Float) {
        val sizes = Theme.fontSizes
        zoom = (zoom * factor).coerceIn(sizes.first.toFloat(), sizes.last.toFloat())
        val size = zoom.roundToInt()
        if (size == shown) return
        shown = size
        Theme.setFontSize(view, size)
        val atLimit = size == sizes.first || size == sizes.last
        view.performHapticFeedback(if (atLimit) HapticFeedbackConstants.LONG_PRESS else HapticFeedbackConstants.CLOCK_TICK)
        main.removeCallbacks(settle)
        main.postDelayed(settle, 400)
    }

    /** Picking a session with a hardware keyboard in: typing goes to it without a tap. */
    fun focusIfHardwareKeyboard() {
        val c = appContext.resources.configuration
        if (c.keyboard != Configuration.KEYBOARD_NOKEYS && c.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO) {
            view.post { view.requestFocus() }
        }
    }

    private inner class SessionClient : TerminalSessionClient {
        override fun onTextChanged(changedSession: TerminalSession) = view.onScreenUpdated()
        override fun onTitleChanged(changedSession: TerminalSession) {}
        override fun onSessionFinished(finishedSession: TerminalSession) {}
        override fun onCopyTextToClipboard(session: TerminalSession, text: String) {
            // Android itself refuses very large clips, by throwing.
            runCatching {
                appContext.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("terminal", text))
            }.onFailure {
                Log.w(TAG, "clipboard refused ${text.length} characters: ${it.javaClass.simpleName}")
                onCopyFailed(session, tooLarge = true)
            }
        }
        override fun onCopyFailed(session: TerminalSession, tooLarge: Boolean) {
            val why = if (tooLarge) "The copied text is too large for this device." else "The copy didn't arrive complete."
            Toast.makeText(appContext, "$why The clipboard wasn't changed.", Toast.LENGTH_LONG).show()
        }
        override fun onPasteTextFromClipboard(session: TerminalSession?) {
            val clip = appContext.getSystemService(ClipboardManager::class.java).primaryClip ?: return
            val text = clip.getItemAt(0)?.coerceToText(appContext)?.toString() ?: return
            terminal.emulator?.paste(text)
        }
        override fun onBell(session: TerminalSession) {}
        override fun onColorsChanged(session: TerminalSession) {}
        override fun onTerminalCursorStateChange(state: Boolean) {}
        override fun getTerminalCursorStyle(): Int? = null
        override fun logError(tag: String?, message: String?) { Log.e(tag, message ?: "") }
        override fun logWarn(tag: String?, message: String?) { Log.w(tag, message ?: "") }
        override fun logInfo(tag: String?, message: String?) {}
        override fun logDebug(tag: String?, message: String?) {}
        override fun logVerbose(tag: String?, message: String?) {}
        override fun logStackTraceWithMessage(tag: String?, message: String?, e: Exception?) { Log.e(tag, message, e) }
        override fun logStackTrace(tag: String?, e: Exception?) { Log.e(tag, "", e) }
    }

    private inner class ViewClient : TerminalViewClient {
        /** Returning 1 each time makes `scale` the change since the last call. */
        override fun onScale(scale: Float): Float { pinch(scale); return 1f }
        /** A tap doesn't raise the on-screen keyboard (the view takes focus, nothing pops up);
         *  only the key bar's keyboard button does. Long-press still selects text. */
        override fun onSingleTapUp(e: MotionEvent?) {}
        override fun shouldBackButtonBeMappedToEscape() = false
        /** Plain characters from the IME: no autocorrect or composing over a terminal. */
        override fun shouldEnforceCharBasedInput() = true
        override fun shouldUseCtrlSpaceWorkaround() = false
        override fun isTerminalViewSelected() = true
        override fun copyModeChanged(copyMode: Boolean) {}
        /** Called before the key is handled: a latched ctrl still goes with it, then drops
         *  (keys such as arrows and backspace never reach onCodePoint). */
        override fun onKeyDown(keyCode: Int, e: KeyEvent?, session: TerminalSession?): Boolean {
            if (ctrl && !KeyEvent.isModifierKey(keyCode) && e?.isSystem != true) main.post { ctrl = false }
            return false
        }
        override fun onKeyUp(keyCode: Int, e: KeyEvent?) = false
        override fun onLongPress(event: MotionEvent?) = false
        override fun readControlKey() = ctrl
        override fun readAltKey() = false
        override fun readShiftKey() = false
        override fun readFnKey() = false
        /** Ctrl has been read for this character (`ctrlDown`): the next one goes without it. */
        override fun onCodePoint(codePoint: Int, ctrlDown: Boolean, session: TerminalSession?): Boolean {
            ctrl = false
            return false
        }
        override fun onEmulatorSet() {}
        override fun logError(tag: String?, message: String?) { Log.e(tag, message ?: "") }
        override fun logWarn(tag: String?, message: String?) { Log.w(tag, message ?: "") }
        override fun logInfo(tag: String?, message: String?) {}
        override fun logDebug(tag: String?, message: String?) {}
        override fun logVerbose(tag: String?, message: String?) {}
        override fun logStackTraceWithMessage(tag: String?, message: String?, e: Exception?) { Log.e(tag, message, e) }
        override fun logStackTrace(tag: String?, e: Exception?) { Log.e(tag, "", e) }
    }

    companion object { private const val TAG = "TerminalPane" }
}
