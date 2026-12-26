# agent-obs

A Windows Terminal workspace for Claude Code. You type to Claude in the lower pane. The upper pane shows every agent it starts, with its own log, plus their messages, a clock, cost and what is left of your usage limits.

It also shows Codex and Gemini (`agy`) runs that Claude starts from its shell.

```
 ❯ port the shop to rust                                                                             demo-shop  5:42 PM
┌─ ✱ claude-2 ──────────────── debugger ─┐                                    ┌─ ✱ claude-4 ───────────────── patcher ─┐
│ queue service                          │                                    │ part 4                                 │
│ ● Bash(Run queue tests)                │·                                  ·│ ● Edit(f4.rs)                          │
│   └ Exit code 1                        │                                    │                                        │
│   └ queue broke                        │  ·   ┌─ ◆ orchestrator ─────┐   ·  │                                        │
│ ⠋ 2m 53s  ↓ 1.5k  1 calls              │     ·│ 3 working            │·     │ ⠋ 2m 40s  ↓ 1.5k  1 calls              │
└────────────────────────────────────────┘ · · ·│ 4 agents in all      │· · · └────────────────────────────────────────┘
┌─ ✱ claude-7 ───────────────── patcher ─┐     ·│ ↓ 3.0k  2 calls      │·     ┌─ ✱ claude-1 ───────────────── builder ─┐
│ part 7                                 │      │ waiting for agents   │      │ billing service                        │
│ ● Edit(f7.rs)                          │  ·   └──────────────────────┘   ·  │ ● Edit(bill.rs)                        │
│                                        │                                    │   - old line                           │
│                                        │·                                  ·│   + new line                           │
│ ⠋ 2m 37s  ↓ 1.5k  1 calls              │                                    │ ✓ 0m 30s  ↓ 3.0k  1 calls              │
└────────────────────────────────────────┘                                    └────────────────────────────────────────┘
── messages ────────────────────────────────────────────────────────────────────────────────────────────────────────────
 17:40:10  claude-1 → orchestrator      billing ported all green
 17:40:30  orchestrator → claude-2      use the new schema
 LEFT  claude 5h 70% (1h 47m) week 61% (2d 4h)   codex 5h 90% (3h 10m) week 88% (6d 11h)   gemini week 45% (4d 5h)
```

## Requirements

- Windows with Windows PowerShell 5.1 and Windows Terminal (`wt`)
- [Claude Code](https://code.claude.com)
- Optional: Codex CLI, Gemini through `agy`

## Install

```powershell
git clone https://github.com/CandyButcher27/agent-obs
cd agent-obs
powershell -ExecutionPolicy Bypass -File install.ps1
```

This adds one small file, `obs.cmd`, to a folder that is already on your PATH. To uninstall, delete that file and this folder.

### Claude usage limits

Claude Code gives its limits only to the status line, so this part needs one manual step and Node.js. Without it, Claude's limits show as `unknown`.

- No status line yet: add this to `~/.claude/settings.json`, with your own path.

  ```json
  "statusLine": { "type": "command", "command": "node C:/path/to/agent-obs/save-limits.js" }
  ```

- You have a Node status line script: add `require('C:/path/to/agent-obs/save-limits.js')(data.rate_limits)`, where `data` is the parsed input.

## Use

| Command | Opens |
|---|---|
| `obs` | Claude Code with the live view above it. In Win+R it asks for the project. |
| `obs C:\my\project` | the same, for that folder |
| `obs watch` | only the live view, for the most recently active session |
| `obs watch -Project name` | the same, for one project |
| `obs report -Days 7` | success and failure, latency, retries, time by phase, agents, tools, tokens and cost |

Claude decides when to start agents. Ask for subagents if you want them.

## How it works

Claude Code, Codex and `agy` write a log file for every session. The scripts read those files about once a second and draw them. They add no hooks and do not change how your agents run.

Your logs stay on your machine. The only outside call is `agy usage`, every 10 minutes, if `agy` is installed.

## Limits

- The log formats are not documented and can change with any update of these tools.
- "Completed" means that a run ended normally, not that its answer was right.
- Codex and Gemini logs do not name the Claude session that started them. A run is matched to a shell command that names `codex`, `agy` or `agents.sh` at most 2 minutes earlier. `obs watch -AllRuns` shows all recent runs.
- Phases in the report are guessed from the tool and the command.
- Cost uses Claude API prices from 2026-12-26 (in `quota.ps1`). It is not your subscription bill.
- At most 10 agents fit on the screen, fewer in a short window.

## Tests

```powershell
powershell -ExecutionPolicy Bypass -File test_obs.ps1
powershell -ExecutionPolicy Bypass -File test_obs_live.ps1
```

## License

MIT
