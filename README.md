# agent-obs

[![checks](https://github.com/CandyButcher27/agent-obs/actions/workflows/checks.yml/badge.svg)](https://github.com/CandyButcher27/agent-obs/actions/workflows/checks.yml)

**See what every AI agent is doing while you talk to Claude Code.**

`obs` opens one Windows Terminal window. Run it again and the next session becomes a new tab there. You type to Claude Code in the lower pane. The upper pane shows every agent that Claude starts, each with its own live log.

![Five agents around the orchestrator, two background commands and two MCP servers in the upper pane, Claude Code with the status line in the lower pane](docs/live-view.png)

<sub>Sample data: Claude, Codex and Gemini agents work on a web shop. Three still work, two are done. Below them: two background commands and two MCP servers.</sub>

## What you get

- **A box for each agent:** role, task, tool calls, code changes, errors, time, output tokens
- **Background commands**, each in its own box with its last lines of output
- **MCP servers and connectors** in use, with their calls and errors
- **What needs you:** a failed agent, a question from Claude, or your turn
- **Usage left** in your 5-hour and weekly limits
- **Cost** of the Claude, Codex and Gemini use at API prices, for today
- **Lines changed** by all agents together, as `+71 -10`
- **Codex and Gemini** (`agy`) runs too, when Claude starts them from its shell
- **A report** on success rate, latency, retries, tools, tokens and cost for any number of days

It is plain PowerShell, with nothing to compile and no other packages needed.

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
- You talk to Claude Code. Codex and Gemini agents show when Claude starts them, but `obs` cannot follow a session that you run in Codex, OpenCode or another tool yet.
- Optional: Codex CLI, Gemini through `agy`, Node.js for the Claude usage limits

## Install

Choose one. All of them give you the `obs` command and the look.

**Scoop**

```powershell
scoop install https://raw.githubusercontent.com/CandyButcher27/agent-obs/main/bucket/agent-obs.json
```

**npm**

```powershell
npm install -g --allow-scripts=obs-agents obs-agents
```

The package is called `obs-agents`. Its install script adds the look; npm 12 runs it only with `--allow-scripts`.

**PowerShell only**

```powershell
irm https://candybutcher27.github.io/agent-obs | iex
```

This puts agent-obs in `%LOCALAPPDATA%\agent-obs`. You can read [get.ps1](get.ps1) and [install.ps1](install.ps1) first, both are short.

**Git**

```powershell
git clone https://github.com/CandyButcher27/agent-obs
cd agent-obs
powershell -ExecutionPolicy Bypass -File install.ps1
```

If you move this folder later, run `install.ps1` again.

Then close all Windows Terminal windows once, so that Terminal loads the look.

**Update**

| Installed with | Run |
|---|---|
| Scoop | `scoop update agent-obs` |
| npm | the install line again |
| PowerShell | the install line again |
| Git | `git pull` |

**The look** is two extra Windows Terminal profiles, `obs` and `obs claude`, with a night sky. Your other profiles stay as they are. To use your own pictures, replace `sky.jpg` and `hill.jpg` in the `look` folder; dark ones keep the text readable. Updates bring the original pictures back.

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
| `obs board` | the [board](#board): the work in this project in columns, in your browser |
| `obs report -Days 7` | the report |
| `obs statusline` | nothing; it turns on the [status line](#status-line) |
| `obs uninstall` | nothing; see [Uninstall](#uninstall) |

When you close Claude, the live view closes with it, and so does the tab. To go on later, run `claude --continue` in the same folder. Click `[r refresh]` at the bottom right of the live view to refresh it, for example after an update; Claude keeps running. Click `[q quit]` to close only the live view. The keys `r` and `q` do the same, but only while the live view has the keyboard: press Alt+Up first, and Alt+Down to go back to Claude. Click a pane, or press Alt and an arrow key, to move between the two.

To resize the panes, drag the last row of the live view, marked `drag ↕`, up or down. Or hold Alt+Shift and press the up or down arrow. The line moves in steps of 5%, and both panes adapt to their new size. The red line itself does not react to the mouse, because Windows Terminal does not support that yet. To select text in the live view, hold Shift while you drag.

Every `obs` command opens a tab in the same window. Press Ctrl+Tab for the next tab, or Ctrl+Alt and a number for a certain one. Drag a tab out to give it its own window.

## Read the screen

![Yellow double-line boxes for a load test and a dev server, blue thick-line boxes for the github and Chrome MCP servers, and the bottom line](docs/boxes.png)

| Sign | Meaning |
|---|---|
| Orange, green, purple box | Claude, Codex, Gemini agent. The color is darker once the agent has ended. |
| `⠋` `✓` `✗` `○` | working, done, failed, silent for more than 10 minutes |
| `↓ 7.2k` | output tokens |
| Green and red lines | code added and removed |
| Yellow box with double lines `>_` | A background command Claude started, with its last lines of output and how long it ran. `○` means stopped. In a low window it is one row instead. |
| Blue box with thick lines `⇄` | An MCP server or connector that Claude or an agent used in the last minute: the action, how long it took, calls and errors. The name at the right is the agent that made the call. Inputs are not shown there. |
| Message at the bottom left | the most urgent thing: a failure, a question from Claude, work in progress, or `Your turn` |
| `context 142k` | what Claude read for its last answer, so how full its memory is. Claude Code shortens the conversation when it is nearly full. |
| `worked 45m` | time Claude and its Claude agents worked across the whole session. Gaps over 10 minutes and time waiting for your next prompt are left out. |
| `+71 -10` | lines that agents added and removed in this session |
| Moving dot | a message between the orchestrator and an agent |

Boxes shrink as more agents start. The smallest ones show only the name, time and task.

When an agent ends:

- **Done:** its box leaves after 5 seconds. Its result is in the Claude pane.
- **Failed:** its box stays until your next message to Claude. This includes Codex and Gemini runs that stop without an answer, for example when the quota is used up.
- **You stopped Claude:** an agent that then writes nothing for a minute leaves too.

If you use `/resume` in the Claude pane, the live view moves to that session.

## Board

`obs board` opens a web page for the project you are in, with one card for each Claude Code or Codex session and each planned item. In your user folder it lists all projects on this computer, with what waits for you in each; choose one there or at the top right. A project is a repository with its worktrees, or else a folder.

A session card shows what the session cost at API prices with its agents, and its question if it has one. Inside are its agents, steps, working time, last message and pull requests. It needs Node.js 20 or newer.

| Column | What is in it |
|---|---|
| Planned | One card for each item in the lists "Next" and "Open threads" in the project's `mimi/STATE.md` ([mimi](https://github.com/CandyButcher27/mimi)) and for each task in its `docs/tasks.md`: a heading `## T1 Title` for each, with a line `Status: done` once it is. Without these files the column stays empty. |
| Working | Claude or Codex works on it right now |
| Needs you | It ended with a question, waits for an answer, failed, broke off or left steps open. The card shows the question. |
| In review | It has an open pull request |
| Done | It ended, and nothing above applies |

The columns come from the logs, so a card can be wrong. Drag it, or open it and choose a column. A session stays there until it goes on, a planned item until its text changes.

A session that nobody touched for 2 days leaves the board, and a project without recent work moves behind "Show older". Nothing is deleted: choose a longer period at the top right to see it again.

- Tasks of an `/orchestrate` run ([candy-skills](https://github.com/CandyButcher27/candy-skills) 1.5 or newer) show their stage, and for each round whether checks and review passed.
- A session belongs to the project it was started in, also when it works on another one.
- The board only shows work. It does not start, stop or change a session.
- Runs without a person, such as `claude -p` and `codex exec`, are hidden. Choose "Automated runs" in the project list to see them. Codex runs that Claude started a moment before are agents in Claude's card.
- Cloud sessions leave no log here, so they are missing. So are Gemini runs.
- It answers only on your computer, at `http://127.0.0.1:4777`, and ends 10 minutes after you close the page. `obs board --port 5000` uses another port.

## Jobs that run elsewhere

A job on Kaggle, GitHub Actions or a server shows up only while a local command watches it.
Paste this into `~/.claude/CLAUDE.md` to have Claude start one.

```
When you start a remote job, run a local background command to watch it.
Print the job status every minute and stop watching when the job ends.
```

## Status line

One line in every Claude Code session, in `obs` or not: what is left of each limit, when it resets, how full Claude's context is, and what today's use would cost at API prices.

```
claude 5h 70% (2h 13m) week 55% (2d 3h) ctx 21% (42k) $6.00 | codex 5h 86% (2h 11m) week 86% (6d 9h) $3.20 | gemini week 19% (4d 4h) $2.33
```

`ctx` is how much of the context is used; the limits show what is left. It needs Node.js. It is not on by default, because it replaces your current status line. To turn it on:

```powershell
obs statusline
```

Your old settings are kept in `~/.claude/settings.json.before-obs`.

**You want to keep your own status line:** add this line to a Node script, where `data` is the parsed input. `obs` then shows the limits in the live view.

```js
require('C:/path/to/agent-obs/save-limits.js')(data.rate_limits)
```

Claude Code gives its limits only to the status line. Without one of these two, `claude` shows `unknown`. Codex limits come from its latest log, Gemini limits from `agy usage`.

## Privacy

- Your logs stay on your machine. There is no telemetry.
- Outside calls: `agy usage`, every 10 minutes, if `agy` is installed. The board also asks GitHub through your `gh` command for the state of the pull requests that your sessions name.
- It writes only usage numbers and log file names, to `~/.claude/usage-limits.json` and the folder `%LOCALAPPDATA%\obs`, where the board also keeps your moves and ticks.
- The screen shows prompts, commands and code. Think of that before you share a screenshot.

## Problems

| You see | Do this |
|---|---|
| `obs` is not recognized | Open a new terminal. If that does not help, install again. |
| "Type to Claude in the pane below" does not go away | Send Claude a first message. Its log starts only then. |
| No agent boxes | Claude is working alone. Ask it for subagents. |
| Claude Code is all white in a normal terminal | Run `Remove-Item Env:NO_COLOR, Env:FORCE_COLOR, Env:TERM -ErrorAction Ignore`, then start `claude` again |
| `claude unknown` | See [Status line](#status-line) |
| "Make the window at least 71 x 12" | Enlarge the window, or press Alt+Shift+Down to make the live view larger |

## Known limits

- The log formats are not documented and can change with any update of these tools.
- "Completed" means that a run ended normally, not that its answer was right.
- Codex and Gemini logs do not name the Claude session that started them. A run is matched to a shell command that names `codex`, `agy` or `agents.sh` at most 2 minutes earlier.
- `+` and `-` add up every edit, so they can differ from `git diff`. Changes made by shell commands or by Gemini are not counted, and a file that is written again in full counts as all new. Equal lines in the middle of one edit count as removed and added.
- Token and call totals can be too low for very long sessions. The live view reads only the last 8 MB of each log.
- Cost uses the standard API prices of Anthropic, OpenAI and Google from 2026-12-26, listed in `prices.json`. It is not your subscription bill. OpenAI's higher price for prompts above 272,000 tokens is not counted.
- In a very small window, some agents may not fit. The bottom line then says how many are not shown.

## Uninstall

```powershell
obs uninstall
```

This removes the look, the status line and the saved usage numbers, and brings back your old status line. Then remove the program:

| Installed with | Run |
|---|---|
| Scoop | `scoop uninstall agent-obs` (does `obs uninstall` for you) |
| npm | `npm uninstall -g obs-agents` |
| PowerShell | delete `%LOCALAPPDATA%\agent-obs` |
| Git | delete the `agent-obs` folder |

## Contribute

Issues and pull requests are welcome. Please run the checks first:

```powershell
powershell -ExecutionPolicy Bypass -File test_obs.ps1
powershell -ExecutionPolicy Bypass -File test_obs_live.ps1
node test_statusline.js
```

| File | Does |
|---|---|
| `get.ps1`, `install.ps1` | download, install, uninstall |
| `package.json`, `bucket/` | the npm and Scoop packages |
| `obs-start.ps1` | lets you choose a folder and opens the tab with both panes |
| `obs-live.ps1` | the live view |
| `obs.ps1` | the report |
| `quota.ps1`, `prices.json` | usage limits and API prices |
| `statusline.js` | the status line |
| `save-limits.js` | keeps the limits that Claude Code gives to the status line |

## License

[MIT](LICENSE). This project is not affiliated with Anthropic, OpenAI or Google.
