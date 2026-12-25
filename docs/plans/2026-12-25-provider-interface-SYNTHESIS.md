# Multi-agent provider interface — synthesized plan

Merged from three independent plans: Claude (lead), Codex, Antigravity (agy). Where a
specific finding came from live inspection, the source agent is noted. This is the
canonical plan; the three source drafts are the other files in this folder + the Codex
session transcript.

## Headline

All three plans converged on the same architecture, and **both Codex and agy independently
inspected the real installed agent files** — eliminating most of the "we'll have to run
them to find out" risk. The remaining unknowns are specific and runtime-only (below).

## Converged architecture (high confidence — all three agree)

1. **Two surfaces, wildly different cost.**
   - **Hand-off (Surface B) is nearly free.** Keep ONE `smart-terminal-mcp` binary and the
     already-agent-agnostic `AgentGate`. Do **not** build four gates/endpoints. Per-agent
     work = register that same binary with each agent's MCP config + make sure the env
     vars reach the MCP child.
   - **Observation (Surface A) is the real work**, and it's per-agent file/title scraping.
2. **Reject ACP as the observation substrate** (all three, independently). ACP *replaces*
   the TUI; it can't attach to a user-driven one. agy verified a kicker: ACP mode actually
   *disables* omp's on-disk MCP (`oh-my-pi/.../mcp/settings.ts:33`). ACP is a future
   "Smart-Terminal-managed agent" feature, not this.
3. **Stateless provider spec (pure, in `SmartTerminalCore`) + stateful watcher/observer
   (in `SmartTerminal`).** A registry picks a provider per tab by argv (+ Claude's
   `~/.claude/sessions/<pid>.json`). `ClaudeWatcher` → `AgentWatcherCoordinator`.
   Claude becomes the reference provider. `ProcessInspector` stays agent-agnostic, extended
   with open-FD listing + pgid child walk.
4. **Generalize `AgentSnapshot`** into a provider-neutral struct with `providerID` +
   `capabilities` (OptionSet). Make `status`, `usage`, `contextTokens`, `contextWindow`
   **optional**: "agent detected but status unknown" (`snapshot.status == nil`) must be
   distinct from "no agent" (`snapshot == nil`) and from `.idle`. Never fabricate a 200k
   window for an agent that doesn't report one; never assume idle when we just can't read
   the transcript. `ClaudeUsage` → normalized `AgentUsage` (don't blindly sum cumulative
   token reports — overcounts Codex/omp). `ClaudeSubagent` → `AgentSubagent`.
5. **Backward-compatible persistence.** `AgentSessionRef` gains `providerID` with a custom
   decoder defaulting legacy `layout.json` to `.claude`; resume dispatches per provider.
6. **tmux**: add `#{pane_tty}` to `TmuxPane` — needed for omp's TTY-keyed session binding.
7. **Biggest risk = session association + MCP isolation**, not the protocol. "Which
   transcript belongs to *this* tab" when two sessions share a cwd; and the MCP server's
   tmux `"-"` frontmost-tab fallback (`AppModel.swift`) becomes more consequential with
   several agents. Require positive evidence; reject ambiguity to a process-level snapshot.

## Best verified findings (what the recon bought us)

- **omp = the cleanest new provider.** It writes a TTY-keyed pointer at
  `~/.omp/agent/terminal-sessions/<ttyName>` (line 1 cwd, line 2 absolute `.jsonl` path) —
  and Smart Terminal *already* knows the tab's tty via `ProcessInspector.ttyName`. Title
  protocol verified (`π >` idle, `π ⠙`/`π :` busy, `π !` waiting) with source line refs
  (agy plan). Rich session JSONL with usage incl. USD cost. Branching-session edge case to
  handle. [source: both; agy most specific]
- **Codex**: rollouts at `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` + index in
  `session_index.jsonl` / `state_5.sqlite` (`threads` table); event types `session_meta`,
  `turn_context`, `task_started/complete`, `token_count` (cumulative — don't sum). Two
  authoritative binding options: **Codex hooks** (`$CODEX_HOME/hooks.json`,
  SessionStart/Stop/…) and open-FD check. Title: Braille spinner + `[ ! ]`/`[ . ]` waiting.
  [source: both]
- **agy**: richest via its **terminal-title callback** (`agy --settings` overlay) that
  receives structured JSON (conversation_id, agent_state, tokens, context_window,
  subagents) — Codex's recommended path. Verified on-disk fallback:
  `conversation_summaries.db` (cols `has_waiting_steps`, `status`, `spawner_conversation_id`
  for the subagent tree) + `brain/<id>/.../transcript.jsonl`; `presence/<id>.lock` open-FD
  binding. [source: Codex = callback; agy = SQLite — see "decision" below]
- **Hand-off env forwarding is the sharp edge.** Codex needs
  `env_vars = ["SMART_TERMINAL_GATE","SMART_TERMINAL_TAB","TMUX"]` in
  `[mcp_servers.smart-terminal]` or it strips them. agy's **shared `agy server`** may spawn
  the MCP child with the daemon's env, not the tab's — so `SMART_TERMINAL_TAB` can be lost
  (mitigated: the MCP server already falls back to `tab="-"` frontmost). Both flagged this
  as the #1 thing to verify live. [source: both]
- Best registration UX: official CLIs where they exist (`claude mcp add`, `codex mcp add`),
  atomic `.bak`-guarded JSON merge for omp (`~/.omp/agent/mcp.json`), and a **self-contained
  plugin folder** for agy (`~/.gemini/config/plugins/smart-terminal/`) so we never edit the
  user's `mcp_config.json`. [source: agy]
- A small bundled **`smart-terminal-observer`** helper executable (separate from the MCP
  server) to receive Codex hook events / agy title-callback JSON and write a minimal,
  sanitized, versioned record into an app-controlled inbox the app watches. This is the
  clean way to get *authoritative* tab↔session binding. [source: Codex]

## One real divergence to resolve (agy observation)

- **Codex** recommends the agy **title-callback helper** as the primary rich source
  (authoritative, avoids fragile private formats, gives tab-binding).
- **agy** recommends reading **`conversation_summaries.db`** directly (zero config, but a
  private SQLite format + the shared-server association problem).
- **Lead decision:** prefer the agent's own callback/hook for tab↔session binding (Codex's
  observer-helper pattern) as Tier 2; keep SQLite/transcript scraping as Tier 1 degraded
  mode that works with zero setup. Same pattern for Codex (hooks = authoritative, rollout
  scraping = degraded). This unifies both and matches the "capabilities + optional data"
  model.

## Sequencing (risk-first; each milestone shippable)

- **M0 — Live recon spikes (no repo edits).** Lock the runtime-only unknowns, all flagged
  by both: (a) does each agent's stdio-MCP child inherit `SMART_TERMINAL_GATE`/`TAB`
  (Codex `env_vars`; agy shared-server); (b) session↔tab association with two sessions in
  one cwd (open-FD behavior per agent); (c) exact live title/`waiting` glyphs; (d) omp
  compaction + subagent-launch entries; Codex approval + subagent events. Output: sanitized
  fixtures + a compatibility note. Both agents already did the read-only half of this.
- **M1 — Core extraction, Claude-only, zero regression.** Generalize
  `AgentSnapshot`/`AgentUsage`/`AgentSessionRef`, add the provider spec + watcher +
  registry, move Claude behind `ClaudeProvider`, de-Claude-ify the views/notifier. Exit:
  all existing tests green, no visible change.
- **M2 — Hand-off universalization + Setup sheet.** Generalize `SmartTerminalMCP` wording,
  add `provider` attribution, ship `Shell ▸ Agent Integrations…`. All four agents get
  `propose_command` immediately (cheap, because the gate is already generic).
- **M3 — omp provider** (easiest; TTY pointer + title + usage + cost + resume).
- **M4 — Codex provider** (rollout tailing + sqlite fallback + hooks; open-FD binding).
- **M5 — agy provider** (title-callback helper + summaries.db fallback + subagent tree).
- **M6 — Polish** (TerminalAppImport/ImportSheet; optionally remote HostSessions).

Codex's rough estimate: ~19–28 engineer-days solo; first useful multi-agent release after
M0–M3 (+omp).

## Testing (converged)

Pure parse/detect/merge/resume/registration logic stays in `SmartTerminalCore` with
**captured, sanitized, versioned fixtures** per agent+version
(`Tests/.../Fixtures/{claude,codex/0.180.0,omp/19.8.4,agy/1.6.4}`). Keep the existing Claude
suites green as the regression baseline. Add detection tests (launchers, pgid groups, PID
reuse, misleading argv like `vim claude.md`, admin subcommands, tmux pane switches,
ambiguous matches), an MCP subprocess integration harness, and a **live multi-agent matrix**
— especially "two instances of the same agent in the same cwd, propose_command from each"
to expose shared-server/env-isolation bugs.
