# Plan (Claude's independent draft): multi-agent provider interface

Scope: FULL — observation + command hand-off, for Claude Code, Codex, oh-my-pi (omp),
Antigravity (agy). This is my own draft, to be reconciled with the Codex and agy plans.

## 0. Key realizations from reading the code

- **Tab → agent detection is already solved.** `ProcessInspector.arguments(of:)` returns a
  tab's foreground-group argv (works for tmux panes). A provider just declares which
  `argv[0]` it claims (`claude`/`codex`/`omp`/`agy`).
- **`AgentSnapshot` is already the shared UI currency** and is mostly agent-neutral
  (status/title/lastPrompt/usage/subagents/cwd/pr). It's Claude-*shaped* (subagents,
  pr-link) but those fields map to other agents' concepts or stay nil. Keep it.
- **The hand-off gate is already agent-agnostic.** `AgentGate` + the `propose_command`/
  `command_status` MCP tools have zero Claude-specific logic. Every tab's shell already
  gets `SMART_TERMINAL_GATE` + `SMART_TERMINAL_TAB` env (agent-neutral). So hand-off for
  the other agents is almost entirely "register the same `smart-terminal-mcp` binary with
  each agent's MCP config" — NOT new app plumbing. This massively de-risks surface B.
- **ACP is a red herring for observation.** omp and agy both expose ACP (Agent Client
  Protocol) stdio servers, but ACP is for *driving* an agent as a client. The agent in a
  user's tab is a TUI the *user* drives — we can't also attach as its ACP client. So
  observation stays file-scraping + title-glyph parsing (same shape as Claude). ACP/MCP
  matter for hand-off, not watching.

## 1. The interface (SmartTerminalCore, pure + testable)

```swift
public protocol AgentProvider: Sendable {
    var id: String { get }                                   // "claude" | "codex" | "omp" | "agy"
    func claims(argv: [String]) -> Bool                      // argv[0] (+ flags) match
    func parseTitle(_ raw: String) -> (AgentStatus, String)? // nil if not this agent's title
    func sources(for ctx: AgentTabContext) -> [AgentSource]  // file paths to read (provider's business)
    func snapshot(ctx: AgentTabContext, read: [AgentSourceData],
                  title: (AgentStatus, String)?) -> AgentSnapshot?   // pure merge
    var handoff: HandoffDescriptor { get }                   // how it's wired to the gate (or .unsupported)
}
```

`AgentTabContext` = { pid, cwd, argv, homeDir, now }. `AgentSource`/`AgentSourceData`
keep file *reading* in the app layer (watcher) and file *parsing* pure in Core — so
providers stay golden-file testable with captured fixtures. A `ProviderRegistry` picks a
provider for a tab by `claims(argv:)`.

## 2. Refactor map

- `SmartTerminalCore/ClaudeCode.swift` splits:
  - **Stays shared:** `AgentStatus`, `AgentSnapshot`, `AgentSessionRef`, `IdleUnload`, `IdlePanes`.
  - **Becomes ClaudeCodeProvider** (`Providers/Claude/`): `ClaudeTitle`, `ClaudeSessionRecord`,
    `ClaudeTranscriptState`, `ClaudeUsage`, `SubagentActivity`, and `AgentSnapshot.make` logic.
  - **New:** `AgentProvider.swift`, `AgentTabContext`, `ProviderRegistry`,
    `Providers/{Codex,OhMyPi,Antigravity}/`.
- `Terminal/ClaudeWatcher.swift` → `AgentWatcher.swift`: one generic polling engine; per
  tab, asks the registry for the provider, reads the files it declares, calls its pure
  `snapshot(...)`. No agent specifics in the watcher.
- `Model/AgentGate.swift` + `SmartTerminalMCP`: unchanged core; add per-agent registration
  helpers + setup one-liners.
- UI (`ClaudePanel`, status bar, `TabItemView`): de-Claude-ify labels/icons; show per
  provider. Mechanical.

## 3. Per-provider

**Claude** — existing logic, now behind the protocol. Reference implementation.

**Codex** — detect `argv[0]==codex`. Observation: investigate `~/.codex/` (rollout/session
`.jsonl` under `~/.codex/sessions/`, logs under `~/.codex/log/`). MUST run codex to capture
real formats — do not guess. Token/context likely in rollout usage lines. Status: unknown
whether codex sets OSC title glyphs; fallback tier = busy if a child is actively running
(ProcessInspector foreground group), else idle. Hand-off: register `smart-terminal-mcp` in
`~/.codex/config.toml` `[mcp_servers]` (or `codex mcp add` if supported).

**omp (oh-my-pi)** — detect `argv[0]==omp`. Investigate `~/.local/share/omp-sidebar/` — the
name strongly implies omp already emits sidebar/session state we can read directly (best
case). Else scrape its session store. MUST run omp to confirm. Hand-off: register MCP server
in omp's config (it supports MCP + ACP).

**agy (Antigravity)** — detect `argv[0]==agy`. Observation: scrape its session store
(location TBD — run agy to find), including its async subagents. Status glyphs from title if
present. Hand-off: register `smart-terminal-mcp` in agy's MCP/plugin config.

## 4. Registration/setup

Env injection (`SMART_TERMINAL_GATE`/`TAB`) is already universal per tab — no change.
Add an app "Connect agent" action that writes/prints the per-agent MCP registration
(parallel to the existing `claude mcp add -s user smart-terminal -- …` one-liner), done
without destructively editing user config (append/merge, respect the existing zsh
`ZDOTDIR`-sourcing approach).

## 5. Testing

Pure parse/merge per provider → golden-file tests in `Tests/SmartTerminalCoreTests/` with
**captured real fixtures** (one session recording per agent). Keep existing Claude tests.
Registry `claims(argv:)` unit tests. Hand-off: integration check that `propose_command`
from each agent reaches the gate.

## 6. Sequencing (risk-first, each shippable)

1. **Recon spike (biggest unknown — do first):** run codex, omp, agy; capture on-disk
   session formats, title behavior, and MCP-config mechanism. Output: findings doc +
   fixtures. Everything downstream depends on this.
2. **Extract interface, Claude as sole provider** — pure refactor, existing tests stay
   green, no behavior change. Ship.
3. **Hand-off generalization** — per-agent MCP registration + setup; verify propose_command
   from each. Cheap/high-value because the gate is already generic. Ship.
4. **Codex provider** (observation). Ship.
5. **omp provider** (lean on omp-sidebar if it exists). Ship.
6. **agy provider** (incl. subagents). Ship.
7. **UI de-Claude-ification** — neutral per-provider labels/icons. Polish.
