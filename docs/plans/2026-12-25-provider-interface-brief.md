# Brief: multi-agent provider interface for Smart Terminal

> Shared brief for two independent planners (Codex and Antigravity). Produce an
> **implementation plan**, not code. Read the real source before planning; cite
> exact files/types/line ranges. Flag risks and unknowns explicitly.

## Goal

Smart Terminal is today hardwired to be aware of **Claude Code**. Generalize it into a
**provider interface** that any terminal coding agent can implement, and ship four
providers: **Claude Code** (refactor the existing code behind the interface),
**OpenAI Codex** (`codex`), **oh-my-pi** (`omp`), and **Google Antigravity** (`agy`).

Scope = **FULL**: both integration surfaces (see below), for all four agents.

## The app (context)

Native macOS app (Swift 6.2, macOS 26+, SwiftTerm). ~10.6k lines across
`Sources/SmartTerminal` (AppKit/SwiftUI app), `Sources/SmartTerminalCore` (pure logic,
unit-tested in `Tests/`), `Sources/SmartTerminalMCP` (a stdio MCP server binary).
It shows terminal tabs in a sidebar, each row showing the agent's status; a status bar
shows the agent's model/context/tokens. Repo is a fork: `SnakeO/smart-terminal`.

## Two surfaces to generalize

### Surface A — OBSERVATION ("watching")
Produce, per tab, an `AgentSnapshot` (status busy/idle/waiting, title, last prompt,
tokens/context window, model, subagents, cwd, PR link) for the sidebar + status bar +
notifications. Today this is Claude-specific, from THREE sources:

1. **Terminal title glyphs** (OSC 0/2): `◐◓◑◒…` = busy, `✳` = idle.
   See `SmartTerminalCore/ClaudeCode.swift` `ClaudeTitle` (hardcoded glyph sets).
2. **`~/.claude/sessions/<pid>.json`**: status, sessionId, name, waitingFor, timestamps.
   See `ClaudeSessionRecord`.
3. **`~/.claude/projects/<dir>/<sessionId>.jsonl`** (transcript): titles, last-prompt,
   pr-link, and token/context/model/subagent accounting. See `ClaudeTranscriptState`,
   `ClaudeUsage`, `SubagentActivity`.

All three merge in `AgentSnapshot.make(record:transcript:terminalTitle:usage:…)`.
Polling/watching lives in `Sources/SmartTerminal/Terminal/ClaudeWatcher.swift`.
Which process runs in a tab (and its argv — `claude`, `codex`, `omp`, `agy`) is already
discoverable via `Sources/SmartTerminal/Terminal/ProcessInspector.swift`
(libproc/sysctl: foreground pgid + argv, works for tmux panes too).

### Surface B — COMMAND HAND-OFF ("taking orders")
The agent asks the app to open a new tab with a command typed in (not run) for the user
to approve; result flows back. Two MCP tools: `propose_command`, `command_status`
(`Sources/SmartTerminalMCP/main.swift`). They reach the app via a local token-protected
HTTP gate (`Sources/SmartTerminal/Model/AgentGate.swift`, `127.0.0.1`, token in
`chromium-gate.json`), discovered by shells through env vars `SMART_TERMINAL_GATE` +
`SMART_TERMINAL_TAB`.
**Key fact:** the gate/app side is ALREADY agent-agnostic — nothing in `AgentGate` is
Claude-specific. The only Claude coupling is that the MCP server is registered via
`claude mcp add`. So hand-off for the other agents is primarily about registering the
same gate with each agent's tool/MCP system.

## What each agent exposes (research as part of planning — verify, don't assume)

- **Claude Code**: `~/.claude/sessions`, `~/.claude/projects/*.jsonl`, title glyphs above.
  MCP via `claude mcp add`.
- **Codex** (`codex`, installed, logged in): own session/rollout files (investigate
  `~/.codex/`), own title/status conventions, MCP support via its config.
- **oh-my-pi** (`omp`, installed; note `~/.local/share/omp-sidebar/`): TUI plus **RPC and
  ACP stdio modes**, subagents, session management. ACP may be the richest integration path.
- **Antigravity** (`agy`, installed): TUI, print mode, **ACP stdio server** (`agy acp`),
  plan/auto/accept-edits modes, subagents, MCP/plugins, skills, hooks. SSH-optimized.

Note ACP (Agent Client Protocol) recurs across omp and agy — consider whether an
ACP-based observation/control path is a better common substrate than scraping per-agent
session files, or whether a tiered approach (title-glyph status for all + rich per-agent
adapters where available) is more pragmatic.

## Deliverables (the plan)

1. **Interface design**: the protocol(s). Propose the `AgentProvider` abstraction — how a
   provider claims a tab (from argv/process), yields an `AgentSnapshot` (observation), and
   advertises/participates in hand-off. Keep `AgentSnapshot` as the shared UI currency; say
   what must change in it (it's currently Claude-shaped — e.g. subagents, pr-link).
2. **Refactor map**: exactly what moves from `ClaudeCode.swift`/`ClaudeWatcher.swift`/
   `AgentGate.swift` behind the interface, and what stays. Name types and files.
3. **Per-provider plan**: for each of Codex/omp/agy, how to detect it, read its status,
   and wire hand-off (which mechanism: session files vs ACP vs MCP). Call out what's
   feasible now vs. degraded (e.g. status-only) vs. blocked.
4. **Registration/setup**: how each agent learns about the gate (per-agent equivalent of
   `claude mcp add`), and how the app injects env/config without touching user files
   destructively (note the existing zsh `ZDOTDIR` sourcing approach).
5. **Testing**: what goes in `SmartTerminalCore` + `Tests/` (pure parsing/merge logic is
   already unit-tested there — keep providers testable the same way).
6. **Sequencing**: incremental milestones, each shippable; biggest risks first.

Be concrete and opinionated. Where you'd need to run the agent to learn its file formats,
say so rather than guessing.
