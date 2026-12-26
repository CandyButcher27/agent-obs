# agent-obs

**See what every AI agent is doing while you talk to Claude Code.**

`obs` opens one Windows Terminal window. You type to Claude Code in the lower pane. The upper pane shows every agent that Claude starts, each with its own live log.

![The live view with three Claude agents and one Codex agent at work around the orchestrator](docs/live-view.png)

<sub>A real run: Claude and Codex agents work on a small demo project. This is the upper pane.</sub>

## What you get

- **A box for each agent:** role, task, tool calls, code changes, errors, time, output tokens
- **Usage left** in your 5-hour and weekly limits
- **Cost** of the session at Claude API prices
- **Lines changed** by all agents together, as `+71 -10`
- **Codex and Gemini** (`agy`) runs too, when Claude starts them from its shell
- **A report** on success rate, latency, retries, tools, tokens and cost for any number of days

It is plain PowerShell, with nothing to compile and no packages to install.

## How it works

```
 you ──► Claude Code ──► starts agents: Claude, Codex, Gemini
              │                    │
              └──── log files ─────┘
                        │  read about once a second
                        ▼
                    live view
```

Claude Code, Codex and `agy` already write a log for every session. The live view only reads those logs, so your agents run exactly as before. No hooks, no proxy.

## Requirements

- Windows with Windows PowerShell 5.1 (included in Windows) and [Windows Terminal](https://aka.ms/terminal)
- [Claude Code](https://code.claude.com), signed in
- Optional: Codex CLI, Gemini through `agy`, Node.js for the Claude usage limits

## Install

```powershell
git clone https://github.com/CandyButcher27/agent-obs
cd agent-obs
powershell -ExecutionPolicy Bypass -File install.ps1
```

This adds one small file, `obs.cmd`, to a folder that is already on your PATH. If you move the `agent-obs` folder, run `install.ps1` again.

## Try it

1. Press Win+R, type `obs` and press Enter. You get a normal PowerShell prompt with a list of your recent projects:
   - `open 1` opens a project from the list.
   - Or move with `cd`, `ls` and Tab as usual, then type `open` to use the folder you are in.

   In a terminal that is already in a project, `obs` opens that folder at once.
2. In the lower pane, type:

   ```
   Start two subagents in parallel. One lists the main folders of this project, the other finds the largest file. Then summarise both.
   ```

3. Two boxes appear in the upper pane and fill with their logs. Each gets a check mark when its agent is done.

Claude decides when to start agents and does small tasks alone. Ask for subagents when you want them.

## Commands

| Command | Opens |
|---|---|
| `obs` | Claude Code with the live view above it. In your user folder, it lets you choose a folder first. |
| `obs C:\my\project` | the same, for that folder |
| `obs watch` | only the live view, for the most recently active session |
| `obs watch -Project name` | the same, for one project |
| `obs watch -Linger 60` | the same, but finished agents stay for 60 seconds, not 5 |
| `obs watch -AllRuns` | also Codex and Gemini runs that this session did not start |
| `obs report -Days 7` | the report |

Press `q` in the live view to close it. Click a pane, or press Alt and an arrow key, to move between the two.

## Read the screen

| Sign | Meaning |
|---|---|
| Orange, green, purple box | Claude, Codex, Gemini agent. The color is darker once the agent has ended. |
| `⠋` `✓` `✗` `○` | working, done, failed, silent for more than 10 minutes |
| `↓ 7.2k` | output tokens |
| Green and red lines | code added and removed |
| `+71 -10` | lines that agents added and removed in this session |
| Moving dot | a message between the orchestrator and an agent |

Boxes shrink as more agents start. The smallest ones show only the name, time and task.

When an agent ends:

- **Done:** its box leaves after 5 seconds. Its result is in the Claude pane.
- **Failed:** its box stays until your next message to Claude. This includes Codex and Gemini runs that stop without an answer, for example when the quota is used up.
- **You stopped Claude:** an agent that then writes nothing for a minute leaves too.

If you use `/resume` in the Claude pane, the live view moves to that session.

## Show Claude usage limits

Claude Code gives its limits only to the status line, so this needs one manual step. Without it, `claude` shows `unknown`.

**No status line yet:** add this to `~/.claude/settings.json`, with your own path.

```json
"statusLine": { "type": "command", "command": "node C:/path/to/agent-obs/save-limits.js" }
```

**You have a Node status line script:** add this line, where `data` is the parsed input.

```js
require('C:/path/to/agent-obs/save-limits.js')(data.rate_limits)
```

Codex limits come from its latest log, Gemini limits from `agy usage`. Neither needs setup.

## Privacy

- Your logs stay on your machine. There is no telemetry.
- The only outside call is `agy usage`, every 10 minutes, if `agy` is installed.
- It writes two small files with usage numbers: `~/.claude/usage-limits.json` and `%LOCALAPPDATA%\obs\gemini-usage.txt`.
- The screen shows prompts, commands and code. Think of that before you share a screenshot.

## Problems

| You see | Do this |
|---|---|
| `obs` is not recognized | Run `install.ps1` again, then open a new terminal |
| "Type to Claude in the pane below" does not go away | Send Claude a first message. Its log starts only then. |
| No agent boxes | Claude is working alone. Ask it for subagents. |
| `claude unknown` | See [Show Claude usage limits](#show-claude-usage-limits) |
| "Make the window at least 71 x 12" | Enlarge the window, or drag the line between the panes down |

## Known limits

- The log formats are not documented and can change with any update of these tools.
- "Completed" means that a run ended normally, not that its answer was right.
- Codex and Gemini logs do not name the Claude session that started them. A run is matched to a shell command that names `codex`, `agy` or `agents.sh` at most 2 minutes earlier.
- `+` and `-` add up every edit, so they can differ from `git diff`. Changes made by shell commands or by Gemini are not counted, and a file that is written again in full counts as all new. Equal lines in the middle of one edit count as removed and added.
- Cost and call totals can be too low for very long sessions. The live view reads only the last 8 MB of each log.
- Cost uses Claude API prices from 2026-12-26, listed in `quota.ps1`. It is not your subscription bill.
- In a very small window, some agents may not fit. The bottom line then says how many are not shown.

## Uninstall

Run `where.exe obs` to find `obs.cmd`, and delete that file. Then delete the `agent-obs` folder and the two files under [Privacy](#privacy). If you changed your status line, undo that as well.

## Contribute

Issues and pull requests are welcome. Please run both checks first:

```powershell
powershell -ExecutionPolicy Bypass -File test_obs.ps1
powershell -ExecutionPolicy Bypass -File test_obs_live.ps1
```

| File | Does |
|---|---|
| `obs-start.ps1` | lets you choose a folder and opens the window with both panes |
| `obs-live.ps1` | the live view |
| `obs.ps1` | the report |
| `quota.ps1` | prices and usage limits |
| `save-limits.js` | keeps the limits that Claude Code gives to the status line |

## License

[MIT](LICENSE). This project is not affiliated with Anthropic, OpenAI or Google.
