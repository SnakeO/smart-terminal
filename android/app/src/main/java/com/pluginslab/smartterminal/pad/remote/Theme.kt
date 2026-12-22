package com.pluginslab.smartterminal.pad.remote

import android.content.Context
import androidx.core.content.res.ResourcesCompat
import com.pluginslab.smartterminal.pad.R
import com.termux.terminal.TerminalColors
import com.termux.view.TerminalView
import java.util.Properties

/** The Mac's terminal profile ("Clear Dark", FiraCode Nerd Font Mono 15), as on the iPad. */
object Theme {
    const val BACKGROUND = 0x102030
    const val TEXT = 0xC8D3DF
    private val ansi = intArrayOf(
        0x35424B, 0xB35547, 0x6CAA70, 0xC4AB62, 0x6D95B3, 0xBD7BCC, 0x7BCACD, 0xDDE5EB,
        0x465C6C, 0xDF6C59, 0x78BD7D, 0xE5C871, 0x66B5EC, 0xD389E5, 0x84DDE0, 0xE5EEF5,
    )

    private fun hex(c: Int) = "#%06x".format(c)

    init {
        val p = Properties()
        ansi.forEachIndexed { i, c -> p["color$i"] = hex(c) }
        p["foreground"] = hex(TEXT)
        p["background"] = hex(BACKGROUND)
        p["cursor"] = hex(TEXT)
        TerminalColors.COLOR_SCHEME.updateWith(p)
    }

    /** The terminal's font size: pinch on a terminal to change it, for all of them. */
    val fontSizes = 9..28
    private const val FONT_SIZE = "terminalFontSize"
    private fun prefs(ctx: Context) = ctx.getSharedPreferences("terminal", Context.MODE_PRIVATE)

    fun fontSize(ctx: Context): Int = prefs(ctx).getInt(FONT_SIZE, 15).coerceIn(fontSizes)
    fun saveFontSize(ctx: Context, size: Int) = prefs(ctx).edit().putInt(FONT_SIZE, size).apply()

    /** Points on the iPad; sp here, so it follows the tablet's font size setting. */
    fun setFontSize(view: TerminalView, size: Int) {
        view.setTextSize((size * view.resources.displayMetrics.scaledDensity).toInt())
        view.invalidate()  // setTextSize only redraws when the columns or rows change
    }

    fun apply(view: TerminalView) {
        val ctx = view.context
        setFontSize(view, fontSize(ctx))  // creates the renderer; the typeface needs it
        ResourcesCompat.getFont(ctx, R.font.firacode_regular)?.let { view.setTypeface(it) }
        view.setBackgroundColor(0xFF000000.toInt() or BACKGROUND)
    }
}
