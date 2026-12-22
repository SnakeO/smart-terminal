# terminal (vendored)

Termux's `terminal-emulator` and `terminal-view` libraries, Apache License 2.0, copied from
termux-app v0.118.3 (commit in `VENDORED`). Vendored rather than pulled from JitPack: JitPack
builds from GitHub tags, which can move (see docs/android-plan.md, the Citadel lesson).

Our changes, and only these:
- `TerminalSession` no longer starts a local process through JNI (`JNI.java` and the C code are
  gone). Bytes come from and go to a `TerminalSession.Transport`: an SSH channel in this app.
- `TerminalView`: with mouse tracking on (tmux `mouse on`), one wheel step per 2.5 rows of finger
  travel and a fifth of the fling range, since tmux scrolls 5 lines per step.
- `TerminalSession.Transport.resize` also gets the text area's size in pixels, for the SSH channel.
- `GestureAndScaleRecognizer` / `TerminalView`: a touch that had a second finger (a pinch) sends
  no scroll, fling or click.
- `TerminalEmulator`, OSC 52 (copies from the remote side): up to 1 MiB of base64 instead of 8192
  characters. Any OSC over its limit is dropped whole instead of drawing its tail on screen. An ESC
  inside an OSC 52 ends it, so a connection dropped mid-copy can't swallow the redraw. Dropped
  copies are reported through `onCopyFailed`, read requests are ignored, and clipboard text is
  never logged. Tests: `Osc52Test`.
