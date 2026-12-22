<div align="center">

<img src="Resources/AppIcon.png" width="128" height="128" alt="Smart Terminal icon">

# Smart Terminal

**Terminal.app, with your tabs in a Mail-style sidebar of groups and sessions, for people who run a lot of Claude Code.**

[![Release](https://img.shields.io/github/v/release/pluginslab/smart-terminal)](https://github.com/pluginslab/smart-terminal/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS](https://img.shields.io/badge/macOS-26%2B-black.svg)](#install)
[![Swift](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://swift.org)

</div>

You have fifteen terminal tabs open across four projects. One is tailing the API
logs, two are SSH'd into servers, and five are running Claude Code. Every tab says
`zsh`. Somewhere a Claude session finished twenty minutes ago and has been waiting
for you ever since.

Smart Terminal keeps the Terminal.app you know (same fonts and colors) and adds what
that setup needs. Your tabs sit in **columns, like Mail**: **named, colored groups** on
the left, the group's **sessions** in the middle, each with its folder, **git branch and
uncommitted diff**, and the terminal on the right. Tabs running Claude Code **name
themselves after the session**, show whether Claude is working or waiting, and **notify
you** when one you can't see needs an answer. A **status bar** under the terminal shows
Claude's model, context and tokens.

![Smart Terminal: groups on the left, sessions with their git branch and diff in the middle, and a Claude Code session at work with its status bar](assets/screenshot.png)

## Install

Download the latest **SmartTerminal DMG** from
[Releases](https://github.com/pluginslab/smart-terminal/releases/latest), open it, and
drag Smart Terminal to Applications. It is a signed and notarized universal build
(Apple silicon + Intel) that needs **macOS 26 (Tahoe)** or later.

macOS may ask for two permissions, each the first time it is needed:

- **Notifications**, so you can hear when a Claude session in another tab finishes or needs you.
- **Control Terminal**, only when you use *Import Tabs from Terminal.app*.

Coming from Terminal.app? Use **Shell → Import Tabs from Terminal.app…** to bring your
open tabs over (see [below](#import-from-terminalapp)).

## Usage

### Layout

A window has three columns:

- **Groups** on the left: *All Sessions*, then each group with its color and how many
  tabs it has, then *Ungrouped*. An orange dot means a session in there needs you.
  Double-click a group to name or recolor it, right-click for the rest, and drag
  groups to reorder them. *New Group* at the bottom opens a tab in a new group. The
  button at its top right, next to the traffic lights, collapses the column.
- **Sessions** in the middle: the tabs in that group, as rows. Each row shows the tab's
  name and Claude status, then its folder with the **git branch** (`↑`/`↓` against its
  upstream) and the **uncommitted diff** as `+12 −4` (`?3` for untracked files, a check
  when clean), then Claude's last prompt. In *All Sessions* a stripe in the group's
  color marks each row. Click to switch, double-click to rename, drag to reorder or
  onto a group in the left column to move it there, or out onto the desktop for a new window.
- **The terminal** on the right, with the session's name and folder above it and the
  [status bar](#status-bar-claude-code) below.

Prefer tabs along the top? **View → Tabs in Columns** (`⌃⌘L`) switches to a
Chrome-style tab strip, with group chips you click to collapse. The shortcuts below
work in both.

### Tabs and groups

| Action | How |
| --- | --- |
| New tab (next to the current one, same group, same folder) | `⌘T` |
| New tab in a group (at its end, in its last tab's folder) | `+` above the session list with the group selected, or the colored `+` after the group in the strip |
| New tab at the end, ungrouped | `+` with *All Sessions* or *Ungrouped* selected, or at the end of the strip |
| Rename a tab | double-click it, or `⌘⇧I`. Enter saves, Esc cancels, empty restores the automatic name |
| Put the tab in a new group, or edit its group | `⌥⌘G`, or right-click → *Add Tab to New Group* |
| Collapse or expand a group (strip) | click its chip, or `⌥⌘C` |
| Name, color, ungroup, close or move a group | double-click or right-click it in the left column, or its chip in the strip |
| Move a tab left or right **within its group** | `⌃⌥←` `⌃⌥→` |
| Switch groups | `⌘1`…`⌘8`, `⌘9` for the last (back to the tab last shown there) |
| Switch tabs in the group | `⌥⌘1`…`⌥⌘8`, `⌥⌘9` for the last |
| Switch tabs | `⌃Tab` / `⌃⇧Tab`, `⌘⇧]` / `⌘⇧[` |
| Back and forward through the tabs you looked at, as in Slack | `⌃⌘←` / `⌃⌘→`, or the arrows left of the title above the terminal |
| Move a tab or group to a new window | drag it onto the desktop, or right-click → *Move to New Window* |
| New window, close tab, close window | `⌘N`, `⌘W`, `⌘⇧W` |
| Reopen a closed window (its tabs and groups) | `⌘⇧T` |
| Resume every Claude and tmux session after a restart | *Shell → Resume All Sessions* |
| Font size, clear, find | `⌘+` `⌘-` `⌘0`, `⌘K`, `⌘F` |

**Dragging in the strip.** Where you drop a tab decides its group, the same way Chrome does:

- between two tabs of a group, it joins that group;
- onto a group's chip, it goes to the end of that group;
- onto the left edge of a chip, or next to an ungrouped tab, it is ungrouped;
- drag a chip to move the whole group, including into another window.

Every drop is backed by a model with invariant checks (groups stay contiguous, no
empty groups, no lost tabs). The tests include a randomized run of 8,000 operations
across two windows.

### Claude Code tabs

When a tab runs Claude Code and you haven't renamed it, the tab takes the session's
name: your `/rename`, otherwise Claude's own AI title, otherwise "Claude · folder".
Rename it yourself and your name wins, but Claude's live status prefix stays.

| In the tab | Meaning |
| --- | --- |
| `◐ Add Stripe webhook retries` | Claude is working (the half moon animates, exactly as Claude draws it) |
| `✳ Add Stripe webhook retries` | Claude is idle |
| orange speech bubble with `!` | Claude is waiting on a permission prompt or a question |
| filled orange `✱` | Claude finished while you were in another tab |

When a Claude you can't see finishes or needs you, you get a macOS notification.
Click it to jump to the tab. The Dock badge counts the tabs waiting for you. Hover a
tab for its last prompt and PR link.

**Resume after a restart.** Quit the app, or let it crash, and every tab that was
running Claude comes back with a bar: *Claude session "…" was running here.*
**Resume** (`⌘⇧R`) runs `claude --resume <id>` with the flags the session was started
with. If you exit Claude yourself, the tab forgets the session. With *Shell → Resume
Sessions When Opened* (on by default) each tab resumes when you first look at it, so
thirty sessions don't all start at once at launch.

**Claude inside tmux** works the same way. Smart Terminal asks tmux which pane the
tab's client is showing and follows the Claude running there: the tab's name and
status, notifications and the status bar all work. After a restart the tab offers to get
back into its tmux session:

- **Reattach** if the tmux server still has the session. Claude never stopped, so
  nothing is resumed.
- **Resume in tmux** if the session is gone (after a reboot, say). The session is
  recreated in Claude's folder, `claude --resume <id>` is typed into it, and the tab
  attaches.

Detach (`prefix d`) yourself and the tab forgets the tmux session.

**tmux on another host, over ssh**, comes back too. While a tab's foreground is an
`ssh` that attaches to tmux over there, such as
`ssh server -t "tmux new-session -A -s work 'claude'"`, the tab remembers that command.
After a restart it runs it again (**Reconnect**), and you are back in the session, with
Claude still running in it on the other machine. Only ssh that attaches to tmux
(`attach`, `a`, `new-session -A`) is remembered: a plain `ssh host` or a one-off remote
command never runs again by itself. If the connection drops (sleep, Wi-Fi, the host restarting), the
tab keeps it and offers **Reconnect** right away; *Dismiss* forgets it.

A **tmux** pill at the top right of a session row says it runs in tmux, and
**tmux · host** for tmux over ssh. Hover it for the session's name.

### Commands Claude asks you to run

Some commands only you can run: a login that opens the browser, anything that asks for
a password or a 2FA code. Instead of telling you to type `! <command>`, Claude can hand
it to Smart Terminal. A new tab opens beside the session, in its group, with the command
typed at the prompt and a bar saying who asked and why. Press Return to run it, or edit
it first. Claude waits, then gets the exit status and what the command printed, and
carries on.

Nothing runs without your Return: Smart Terminal types only single lines of plain text
(no line breaks, tabs, control or text-direction characters). The result comes back for
zsh tabs.

Set it up once, for all your Claude Code sessions:

```bash
claude mcp add -s user smart-terminal -- /Applications/SmartTerminal.app/Contents/MacOS/smart-terminal-mcp
```

Outside Smart Terminal the server offers no tools, so the setting is harmless there.

### Status bar: Claude Code

The bar under the terminal shows the Claude Code session in the current tab:

- **Status** on the left: the asterisk spins while Claude works, with a timer for the
  current turn. It turns orange when Claude needs you, and says why (e.g. a permission
  prompt). Running subagents are counted next to it.
- **Model, context and tokens** on the right: `Opus 5.5 · ◔ 232k / 1M · 10.3M tokens`.
  Hover the tokens for the breakdown.

**Click the bar** for the full session details:

- **Context:** how full the context is, as a ring and a token count. Claude's replies
  don't record the context window, so it's taken from `/context` or `/model` output if
  you've run one, from a context already past 200k, or from the model the folder last
  used. Failing all of those it shows "~200k". Run `/context` once to make it exact.
- **Subagents** Claude started: running ones with a live timer, finished ones with how
  long they took, their tokens and tool calls. A new prompt that starts subagents clears
  the list, unless one is still running or failed. Hover one to see what it's doing: its latest
  command and its activity as a mini terminal.
- **Tokens this session:** output, input, cache reads and cache writes.
- **Prompts** typed, how long the last turn took, when the session started, and the model.

Without Claude, the bar shows the folder, the running command and the terminal size.
It's always there, so Claude starting or quitting never resizes the terminal.

It's all read from Claude Code's own session file and transcript. Each transcript is
read once in full, in the background, and then followed as it grows.

### Sidebar: clipboard history

`⌃⌘S`, or the sidebar button at the top right of the window, opens a panel on the
right with a clipboard history. Every copy lands there and flashes as it
arrives: text (including `pbcopy` from a shell, a script or Claude Code), images
(screenshots, *Copy Image*) and files copied in Finder, shown with a Quick Look preview. If the
sidebar is closed, its button bounces and shows a dot instead.

- **Click** an entry to put it back on the clipboard.
- **Right-click** an entry to paste it into the current tab or delete it. Files paste
  as quoted paths. An image is saved as a PNG in a temporary folder and its path is
  pasted, which Claude Code attaches as an image.
- To paste an image straight into Claude Code, click the entry, then press `⌃V` in Claude.
- Copying something that's already in the list moves it back to the top.

Each entry shows where it came from. That's the tab you were in if the copy happened
in Smart Terminal, otherwise the app you were using.

The history holds the last 50 copies (images up to 200 MB in total), in memory only,
and is gone when you quit. The temporary PNGs are removed at the next launch.
Copies that password managers mark as concealed or transient (the
[nspasteboard.org](http://nspasteboard.org) markers, which 1Password uses) are never recorded.

### The title bar

The window title follows Terminal.app's format and updates live, spinner included. In
the columns layout it isn't drawn (the column headers say the same), but it's what the
Window menu and Mission Control show:

```
API — acme-storefront — ◐ Add Stripe webhook retries — caffeinate ◂ claude — 132×38
group  folder            what the program set as title   newest process ◂ command   size
```

### Import from Terminal.app

**Shell → Import Tabs from Terminal.app…** lists your open Terminal.app tabs, grouped
by project folder, with a checkbox each:

- **Claude sessions are handed over.** Smart Terminal types `/exit` into the session
  in Terminal.app, waits for it to stop, and resumes it here with the same flags. A
  session is never running in two places at once.
- **tmux sessions are re-attached here**, and Terminal.app's client is detached.
  Nothing inside tmux restarts.
- **Plain shells** reopen in the same folder.

Claude sessions that are **working right now start unchecked**, because handing one
over stops it mid-turn.

### Look and feel

Smart Terminal reads your **Terminal.app default profile**: font, colors, the 16-color
ANSI palette, background opacity and blur, and "Use Option as Meta key". If that
profile can't be read, it falls back to a built-in dark or light theme.

Your windows, groups (name, color, collapsed state), tab order, custom names and each
tab's working folder are saved and restored at launch. Shells restart in the folder
they were in. A window you close is kept too (the last 10): `⌘⇧T` reopens it, and if
you quit with no window open, the last one you closed comes back at the next launch.
A save that drops a window first copies the previous layout to `layout.json.prev`.

## How it works

Claude Code writes two things Smart Terminal reads, and it never asks Claude for
anything:

- **`~/.claude/sessions/<pid>.json`**, one small file per running Claude process, with
  the session id, folder and a status of `busy`, `idle` or `waiting` (plus
  `waitingFor`, such as a permission prompt). The process group in the foreground of a
  tab's terminal *is* that pid, so detection is exact. The file is read about once a
  second, and only while a program other than the shell is in front.
- **tmux**, when a tmux client is in front of a tab: `tmux list-clients`, matched by the tab's tty, says which
  pane the client shows, and that pane's foreground process group is followed instead,
  with the title its program set. A wrapper such as `zsh -c 'claude …'` leads that
  group, so Claude is looked for among the leader's children too.
- **The session transcript** (`~/.claude/projects/…/<session-id>.jsonl`), for the
  `custom-title`, `ai-title`, `last-prompt` and `pr-link` entries. Transcripts reach
  tens of megabytes, so they are never read whole. The app scans backwards from the end
  in growing windows until it finds a title, then reads only newly appended bytes.

The working/idle animation comes straight from the title Claude sets (`◐`/`◑` while
busy, `✳` when idle). The working folder, command line and newest child process come
from the kernel (`libproc`, `sysctl`), so none of that needs shell integration or
rc-file changes.

The one piece of shell integration is for zsh only, and still doesn't touch your
files. Like VS Code's terminal, each tab's zsh starts with `ZDOTDIR` pointing at a
small folder of startup files that source your own. In a tab opened for a command
Claude proposed, it reports back when that command ends: its exit status and the line
as it ran, as a file in a folder the app watches.

The git line in each session row comes from `git status --porcelain=v2 --branch` and
`git diff --shortstat HEAD`, run once per folder (tabs in the same repository share
it) every few seconds while the session list is on screen.

Import uses AppleScript to list Terminal.app's windows and tabs and their ttys, `ps`
to find each tab's shell and foreground job, the Claude session file to recognise
Claude, and `tmux list-clients` to map a tty to a tmux session.

### Privacy

Everything stays on your Mac. **Smart Terminal makes no network requests of its own.**
Notifications are local, and links open only when you click them. The clipboard
history is kept in memory. An image is written to a temporary file only when you paste
it into a tab. What it reads,
writes and runs is listed in [SECURITY.md](SECURITY.md).

## Configuration

| Variable | Meaning |
| --- | --- |
| `CLAUDE_CONFIG_DIR` | Where Claude Code keeps its data. Defaults to `~/.claude`. |
| `SMART_TERMINAL_SUPPORT_DIR` | Where the layout is saved. Defaults to `~/Library/Application Support/SmartTerminal`. |

## Development

```bash
swift test                   # core model tests (tabs, groups, drops, Claude parsing, import planning)
scripts/bundle.sh --open     # debug build of SmartTerminal.app, then launch it
scripts/dev-run.sh           # dev instance with its own layout file and a debug control channel
scripts/test-run.sh          # throwaway test instance for automated checks
scripts/demo-screenshot.sh   # retake assets/screenshot.png from the app, with invented data (see CONTRIBUTING)
scripts/release.sh           # universal build, Developer ID signing, notarization, DMG in dist/
```

Swift 6.2 and Xcode 26. `SmartTerminalCore` is the UI-free model (tabs, groups, drop
targets, persistence, Claude parsing) and holds almost all of the logic, all of it
unit-tested. `SmartTerminal` is the AppKit/SwiftUI app. Terminal emulation is by
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

See [CONTRIBUTING.md](CONTRIBUTING.md). The design notes and the build log are in
[`docs/`](docs).

## Limitations

- **No automatic updates yet.** Watch the repository's releases.
- **No split panes**, and processes don't survive quitting the app. Only the layout
  and Claude sessions (via resume) come back.
- **Clipboard sources are a best guess.** macOS doesn't say who wrote to the
  clipboard, so a `pbcopy` in a background tab shows up under the tab or app that
  was in front at the time.
- **macOS 26 or later only.**

## License

[MIT](LICENSE). Terminal emulation by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT).
