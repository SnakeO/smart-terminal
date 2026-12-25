# Milestone 0 — recon findings (live, this machine, 2026-12-25)

All probes below were pure OS/config inspection — **no agent API quota spent**, no repo
code changed. Versions: codex 0.180.0, omp 19.8.4, agy 1.6.4.

## Unknown #1 — MCP env forwarding (does the agent pass SMART_TERMINAL_GATE/TAB to its MCP child?)

Largely RESOLVED from real working examples in the user's own configs:

- **Codex** — `~/.codex/config.toml` forwards parent-env vars to MCP children via
  `env_vars = [...]` (the user's `node_repl` server uses exactly this). Answer:
  `[mcp_servers.smart-terminal] env_vars = ["SMART_TERMINAL_GATE","SMART_TERMINAL_TAB","TMUX"]`.
  Default behavior strips env, so this line is REQUIRED. (Register via `codex mcp add`,
  then augment with `env_vars`.)
- **omp** — `~/.omp/agent/mcp.json` supports `${VAR}` expansion in a server's `env` block
  (the user's `agent-cron` server uses `"${PI_TERMINAL_OWNER_PID}"`). Answer: add
  `"env": {"SMART_TERMINAL_GATE":"${SMART_TERMINAL_GATE}","SMART_TERMINAL_TAB":"${SMART_TERMINAL_TAB}"}`.
- **agy** — `agy mcp add --env 'KEY=${VAR}'` stores the literal `${VAR}` in
  `~/.gemini/config/mcp_config.json` (verified by a reversible add/read/remove). Spawn-time
  expansion is consistent with this but STILL needs a live MCP-child confirmation.

STILL LIVE: confirm each agent actually delivers the vars to the spawned MCP child at
runtime (env-dump stub + one real tool call). High confidence for codex/omp; agy is the
one to watch because of the shared server (below).

## Unknown #2 — session↔tab binding (which conversation belongs to THIS tab)

- **agy shared-server binding — CONFIRMED PROBLEMATIC (decisive).** The default topology is
  a shared daemon (`~/.gemini/antigravity-cli/daemon/cli_59401.json`, pid 95668 live).
  `lsof` shows the **daemon** holds `conversation_summaries.db` open and holds a **writable
  lock (`157u`) on exactly ONE** `presence/<convID>.lock` — the globally-active
  conversation — while ~22,600 other `.lock` files are just inert files. So:
  - You CANNOT bind tab→conversation by lsof-ing the tab's own `agy` process; it doesn't
    hold the lock. The daemon does, and only for the frontmost conversation (global, not
    per-tab).
  - => For agy, prefer the **terminal-title callback helper** (runs in the tab's own
    process, can stamp `SMART_TERMINAL_TAB` → `conversation_id`), with **`agy --no-server`**
    (embedded; the tab's agy then holds its own presence lock) as the opt-in fallback.
  - This is evidence for the lead decision in the synthesis: callback-first for agy.
- **omp** — pointer files confirmed on disk at `~/.omp/agent/terminal-sessions/<key>`,
  keyed by **tty** (`ttys002`, …) directly, and by a **tmux pane identity**
  (`apple-w0t12p0:<UUID>`) when inside tmux. The omp provider must compute both key forms
  (raw tty outside tmux; pane key inside). Smart Terminal already has the tty via
  `ProcessInspector.ttyName`; pane key needs the new `#{pane_tty}`/pane-id from tmux.
- **codex** — `state_5.sqlite` (40MB) + `sessions/YYYY/MM/DD/rollout-*.jsonl` confirmed.
  Live `codex app-server` daemons are running (ChatGPT desktop) — detection MUST exclude
  `app-server`/`exec`/`mcp` etc. (both plans said so; now confirmed necessary). Open-FD
  rollout binding + two-sessions-same-cwd collision still need a live check.

## Unknown #3 — live title/waiting glyphs

STILL LIVE for all three — requires running each agent in a pty, doing one turn, and
triggering one approval dialog, to capture exact OSC 0/2 sequences and the waiting marker.
(Schemas/line-refs were already extracted by the planners; this is just confirming the
live bytes.) Spends a little agent API quota.

## What's left in M0 (all need live interactive turns → agent API quota, ideally in the built app)

1. Env-dump stub MCP server registered with each agent; drive ONE tool call each to confirm
   `SMART_TERMINAL_GATE`/`TAB` arrive in the child (esp. agy shared-server vs `--no-server`).
2. Capture live OSC title + waiting glyphs per agent (pty harness, one turn + one approval).
3. Codex rollout open-FD behavior and two-same-cwd collision check.

Everything else M0 set out to answer is resolved above.

### agy observation via conversation_summaries.db — empirical limits (2026-12-25)
Drove `agy` live in a tab and inspected the DB:
- The DB opens read-only only with `?immutable=1` (the shared daemon holds a lock);
  immutable reads **skip the WAL**, so a **just-started conversation is invisible** until
  Antigravity checkpoints (which happens after real write activity).
- `conversation_summaries` columns confirmed: `conversation_id, title, agent_name, status
  (CASCADE_RUN_STATUS_*), has_waiting_steps, not_fully_idle, workspace_uris (JSON file://
  array), killed, non_top_level, …`. Status mapping and cwd matching work (unit-tested).
- Consequence: the DB-based `AgyWatcher` **fails safe** — it shows nothing for a fresh
  idle session rather than wrong data, and should populate once agy checkpoints. The
  robust fix remains a bundled **title-callback helper** (per-tab, real-time, stamps
  SMART_TERMINAL_TAB → conversation_id), which needs its own live probing (does agy run
  the title command per tab with our env, incl. under the shared server).

## Live-driven results (drove the real app + agents in a throwaway test instance)

Launched a throwaway `scripts/test-run.sh` instance and drove it via `scripts/debug.sh`
(`type`, `wintitle`, `screenText`, `probe`, `state`). Real captures:

### omp — FULLY VALIDATED
- **Idle title**: OSC title `π > smart-terminal` (`shellTitle=π > smart-terminal`). `π >` = idle. ✓
- **Busy title**: `π ⠙ smart-terminal` (braille spinner). ✓ After the turn it returns to
  `π >` and shows an AI-generated title (`π > 🏓 PONG: …`).
- **Session pointer**: writing a tab's omp created `~/.omp/agent/terminal-sessions/ttys024`
  (TTY-keyed), contents: line1 `/Users/.../smart-terminal` (cwd), line2 the session
  `.jsonl` path, line3 `fresh`, line4 `cwdstat <dev> <inode>`. After the first turn the
  `fresh` line is dropped. The tab's tty (`ttys024`) is exactly `ProcessInspector.ttyName`.
- **Launcher**: runs as `bun` (`fg=bun`) → detection must claim `bun` + omp entrypoint.
- **tmux nuance (new):** omp pointers also exist keyed as `apple-w0t12p0:<UUID>` (a terminal
  identity), NOT a raw `pane_tty`, when under tmux/another terminal. So `#{pane_tty}` helps
  but the omp provider (M3) must compute omp's actual in-tmux key form — verify against omp
  source in M3.

### codex — key facts validated
- Bare `codex` opens a **"Command Center"** multi-session picker (reads `state_5.sqlite`,
  showing tasks grouped by project), not a direct chat.
- **No status-glyph OSC title** at idle or while working (`shellTitle=nil`; window title is
  just the app/shell fallback `smart-terminal · codex`). => **codex status cannot come from
  the title**; it must come from rollout files + `state_5.sqlite` (+ optional hooks).
- Detection: interactive codex argv is the real `.../bin/codex` with **no subcommand**,
  clearly distinct from the live `codex app-server` daemons (which must be excluded). ✓
- The live `app-server` daemon holds a rollout `.jsonl` open; the fresh interactive codex
  hadn't created/opened its rollout before a real turn — rollout open-FD binding for the
  interactive CLI still to confirm during M3/M5 (needs driving codex past Command Center).

### App detection gap (baseline proof)
With only the Claude watcher, the app's `state` showed **no agent** for the omp/codex tabs —
the exact gap the provider interface (M1) + providers (M3–M5) fill.

### Test-suite note (pre-existing, not from this work)
`ProcessReaperTests.findsLeftoversByMarkerAndSparesLiveTabs` fails on this machine in the
baseline too (marker-based env scan returns nothing while the process tree is found) —
reading other processes' environment appears blocked under `swift test` on macOS 26. Track
separately; it does not gate M1.

