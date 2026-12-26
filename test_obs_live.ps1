# Run: powershell -NoProfile -File test_obs_live.ps1
param([string]$KeepIn = '')   # write the sample logs to this folder and leave them there
$ErrorActionPreference = 'Stop'
$root = if ($KeepIn) { $KeepIn } else { Join-Path ([IO.Path]::GetTempPath()) "obs-live-test-$PID" }
$t0 = [datetime]::UtcNow.AddMinutes(-3)
function At($s) { $t0.AddSeconds($s).ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
function Save($path, $rows) {
    [void](New-Item -ItemType Directory -Force (Split-Path $path))
    [IO.File]::WriteAllLines($path, [string[]]($rows | ForEach-Object { (ConvertTo-Json $_ -Depth 9 -Compress) -replace '\\u003c', '<' -replace '\\u003e', '>' }))
}
function Use($s, $id, $name, $in) {
    @{ type = 'assistant'; timestamp = At $s; message = @{ id = "m$id"; model = 'claude-opus-5-6'; usage = @{ output_tokens = 1500 }; stop_reason = 'tool_use'; content = @(@{ type = 'tool_use'; id = $id; name = $name; input = $in }) } }
}
function Agent($n, $role, $task, $finished, $rows) {
    Save "$root\claude\C--demo-shop\s1\subagents\agent-a$n.jsonl" (@(@{ type = 'attachment'; timestamp = At -3600 }) + $rows)
    $meta = @{ agentType = $role; description = $task; toolUseId = "toolu_$n" }
    if ($finished) { $meta.finished = $true }
    [IO.File]::WriteAllText("$root\claude\C--demo-shop\s1\subagents\agent-a$n.meta.json", ($meta | ConvertTo-Json))
}

try {
    Save "$root\claude\C--demo-shop\s1.jsonl" @(
        @{ type = 'user'; timestamp = At 0; origin = @{ kind = 'human' }; message = @{ content = 'port the shop to rust' } },
        (Use 5 'b1' 'Bash' @{ command = 'bash agents.sh implement wt spec.md out' }),
        (Use 60 's1' 'SendMessage' @{ to = 'a2'; summary = 'use the new schema' }),
        @{ type = 'api-request-blob'; message = @{ content = '<task-notification> <tool-use-id>toolu_9</tool-use-id> <status>completed</status></task-notification>' } },   # no timestamp
        @{ type = 'user'; timestamp = At 90; origin = @{ kind = 'task-notification' }
            message = @{ content = '<task-notification> <tool-use-id>toolu_3</tool-use-id> <status>killed</status></task-notification>' } }
    )
    Agent 1 'builder' 'billing service' $true @((Use 10 'x1' 'Edit' @{ file_path = 'C:\a\bill.rs'; old_string = "same`nold line`nend"; new_string = "same`nnew line`nend" }),
        @{ type = 'user'; timestamp = At 11; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = 'x1'; content = 'updated' }) } }, (Use 40 'x2' 'SubagentHandback' @{ message = "billing ported`n**all green**" }))
    Agent 2 'debugger' 'queue service' $false @((Use 11 'y1' 'Bash' @{ description = 'Run queue tests' }),
        @{ type = 'user'; timestamp = At 30; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = 'y1'; is_error = $true; content = "Exit code 1`nqueue broke" }) } })
    Agent 3 'verifier' 'ledger service' $false @((Use 12 'z1' 'Grep' @{ pattern = 'lock' }))
    foreach ($n in 4..7) { Agent $n 'patcher' "part $n" $false @((Use (20 + $n) "p$n" 'Edit' @{ file_path = "C:\a\f$n.rs" })) }
    Save "$root\codex\rollout-1.jsonl" @(
        @{ type = 'turn_context'; timestamp = At 8; payload = @{ model = 'gpt-x'; effort = 'high' } },
        @{ type = 'event_msg'; timestamp = At 8; payload = @{ type = 'task_started' } },
        @{ type = 'event_msg'; timestamp = At 50; payload = @{ type = 'task_complete'; last_agent_message = 'spec done' } })
    Save "$root\codex\rollout-2.jsonl" @(
        @{ type = 'turn_context'; timestamp = At -900; payload = @{ model = 'other-session'; effort = 'high' } },
        @{ type = 'event_msg'; timestamp = At -900; payload = @{ type = 'task_started' } })
    $gem = "$root\gemini\{0}\.system_generated\logs\transcript.jsonl"
    Save ($gem -f 'g1') @(
        @{ type = 'USER_INPUT'; status = 'DONE'; created_at = At 9; content = "<USER_REQUEST>`n/plan Review the diff" },
        @{ type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = At 12; model = 'gemini-x-high'; tool_calls = @(@{ name = 'read_file'; args = @{ Path = '"C:/a/diff.md"' } }) },
        @{ type = 'GENERIC'; status = 'ERROR'; created_at = At 13; error = 'file does not exist' },
        @{ type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = At 14; model = 'gemini-x-high'; content = 'two bugs found' })
    Save ($gem -f 'g3') @(@{ type = 'USER_INPUT'; status = 'DONE'; created_at = At 10; content = 'out of quota' }, @{ type = 'x' })
    Save ($gem -f 'g2') @(@{ type = 'USER_INPUT'; status = 'DONE'; created_at = At -900; content = 'other-session' }, @{ type = 'x' })
    (Get-Item -LiteralPath ($gem -f 'g1')).LastWriteTimeUtc = $t0.AddSeconds(20)   # the end time of a Gemini run
    if ($KeepIn) { return }

    $frame = (& "$PSScriptRoot\obs-live.ps1" -Once -Linger 9999 -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini" -Width 170 -Height 60) -join "`n"
    foreach ($want in 'port the shop', 'demo-shop +\d+:\d\d [AP]M', 'worked \dm   \+1 -1',         'Edit\(bill\.rs\)', '- old line', '\+ new line', 'queue broke', 'read_file\(diff\.md\)', 'file does not exist', 'claude-3 failed  \dm ago  and 1 more', '10 agents', 'out of quota', 'stopped without an answer', '1\.5k +1 calls', '\+1 -1', '0m 30s') {
        if ($frame -notmatch $want) { throw "missing: $want`n$frame" }
    }
    if ($frame -match '[+-] (same|end)') { throw 'shows an unchanged line as a change' }
    foreach ($n in 2, 4, 5, 6, 7) { if ($frame -notmatch "$([char]0x2731) claude-$n ") { throw "working agent claude-$n has no box`n$frame" } }
    if ($frame -match '\dh \d\dm +.{0,4}1\.5k') { throw "counts time from before an agent began`n$frame" }
    if ($frame -match 'API prices') { throw 'shows the cost of the session' }
    if ($frame -match 'other-session') { throw 'shows a run of another session' }
    $seconds = New-Object 'Collections.Generic.SortedSet[long]'
    foreach ($m in 32, 0, 5, 30) { [void]$seconds.Add($m) }
    $prompts = New-Object 'Collections.Generic.HashSet[long]'
    [void]$prompts.Add(30)
    if ([ObsTime]::Worked($seconds, $prompts, 10, $false) -ne 7) { throw 'counts a break as work' }
    if ([ObsTime]::Worked($seconds, $prompts, 600, $false) -ne 7) { throw 'counts waiting for a prompt' }
    [ObsTime]::Add($t0, '{"type":"assistant","input":{"type":"user"}}', $seconds, $prompts)
    if ($prompts.Count -ne 1) { throw 'tool input counted as a prompt' }
    [ObsTime]::Add($t0, '{"type":"user"}', $seconds, $prompts)
    if ($prompts.Count -ne 1) { throw 'prompt erased work in the same second' }
    # A short window: every agent still has a box.
    $small = (& "$PSScriptRoot\obs-live.ps1" -Once -Linger 9999 -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini" -Width 150 -Height 18) -join "`n"
    foreach ($name in @(1..7 | ForEach-Object { "claude-$_" }) + 'codex-1', 'gemini-1') { if ($small -notmatch "$([char]0x2731) $name ") { throw "no box for $name in a short window`n$small" } }
    # Finished agents leave the screen, working ones stay.
    $later = (& "$PSScriptRoot\obs-live.ps1" -Once -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini" -Width 170 -Height 60) -join "`n"
    if ($later -notmatch 'claude-3 ') { throw "a failed agent left unseen`n$later" }
    foreach ($name in 'claude-1', 'codex-1', 'gemini-1') { if ($later -match "$([char]0x2731) $name ") { throw "$name ended but is still on the screen`n$later" } }
    foreach ($n in 2, 4, 5, 6, 7) { if ($later -notmatch "$([char]0x2731) claude-$n ") { throw "working agent claude-$n left the screen`n$later" } }
    # A new message clears the agents that ended, and keeps the working ones.
    $next = ConvertTo-Json @{ type = 'user'; timestamp = At 170; origin = @{ kind = 'human' }; message = @{ content = 'now the docs' } } -Depth 9 -Compress
    [IO.File]::AppendAllText("$root\claude\C--demo-shop\s1.jsonl", "$next`n")
    $after = (& "$PSScriptRoot\obs-live.ps1" -Once -Linger 9999 -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini" -Width 170 -Height 60) -join "`n"
    foreach ($name in 'claude-1', 'claude-3', 'codex-1', 'gemini-1') { if ($after -match "$([char]0x2731) $name ") { throw "$name ended but was not cleared`n$after" } }
    foreach ($n in 2, 4, 5, 6, 7) { if ($after -notmatch "$([char]0x2731) claude-$n ") { throw "working agent claude-$n was cleared`n$after" } }
    # After a stop, agents that write nothing more go too.
    $stop = ConvertTo-Json @{ type = 'user'; timestamp = At 100; message = @{ content = @(@{ type = 'text'; text = '[Request interrupted by user]' }) } } -Depth 9 -Compress
    [IO.File]::AppendAllText("$root\claude\C--demo-shop\s1.jsonl", "$stop`n")
    $empty = (& "$PSScriptRoot\obs-live.ps1" -Once -Linger 9999 -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini" -Width 170 -Height 60) -join "`n"
    if ($empty -match "$([char]0x2731) (claude|codex|gemini)-[2-7] ") { throw "stopped agents still on the screen`n$empty" }
    $wait = (& "$PSScriptRoot\obs-live.ps1" -Once -Follow 'not-there-yet' -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini") -join "`n"
    if ($wait -notmatch 'Type to Claude in the pane below') { throw "no start screen`n$wait" }
    # /resume in the Claude pane: the view goes to the resumed session at once.
    $state = "$root\sessions\123.json"
    [void](New-Item -ItemType Directory -Force (Split-Path $state))
    [IO.File]::WriteAllText($state, '{"pid":123,"sessionId":"not-there-yet"}')
    [void](. "$PSScriptRoot\obs-live.ps1" -Once -Follow 'not-there-yet' -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini")
    [IO.File]::WriteAllText($state, '{"pid":123,"sessionId":"s1"}')
    Update-Follow
    if ($script:mainFile.BaseName -ne 's1' -or -not $script:workers.Count) { throw 'did not follow /resume' }
    $script:claudeFile = $null
    Reset-View
    $script:mainFile = Get-Item "$root\claude\C--demo-shop\s1.jsonl"
    $script:main = New-Reader $script:mainFile.FullName
    [IO.File]::WriteAllText($state, "old`r$([char]27)[32m42%$([char]27)[0m`r`n ")
    $rows = @(@{ type = 'user'; timestamp = At 0; message = @{ content = 'go' } })
    $rows += @{ type = 'queue-operation'; timestamp = At 11; content = '<task-notification><tool-use-id>u1</tool-use-id><status>completed</status>' }
    foreach ($n in 1..4) {
        $rows += Use $n "u$n" 'PowerShell' @{ command = "job$n" }
        $rows += @{ type = 'user'; timestamp = At ($n + 1); message = @{ content = @(@{ type = 'tool_result'; tool_use_id = "u$n"; content = 'started' }) }
            toolUseResult = @{ backgroundTaskId = "b$n"; backgroundOutputPath = $state } }
    }
    $rows += @{ type = 'attachment'; timestamp = At 12; content = '<task-notification><tool-use-id>u2</tool-use-id><status>failed</status>' }
    $rows += Use 13 'stop' 'TaskStop' @{ task_id = 'b3' }
    $rows += @{ type = 'assistant'; timestamp = At 15; message = @{ stop_reason = 'end_turn'; content = @() } }
    Save $script:main.Path $rows
    Read-ClaudeLines $script:main $null
    Update-Tasks
    Update-Frame 120 14 0
    if ($script:canvas.Plain(1) -notmatch 'waiting for tasks' -or $script:canvas.Plain(10) -notmatch 'job4 +\dm \d\ds +42%$') { throw 'missing running task or output' }
    if ($script:canvas.Plain(11) -notmatch 'job2 +0m 10s' -or $script:visibleTasks.Count -ne 2) { throw 'wrong linger or failure' }
    if ($script:tasks.u1.State -ne 'done' -or $script:tasks.u1.End -ne (ConvertTo-Time (At 11))) { throw 'wrong completion' }
    if ($script:tasks.u3.State -ne 'stopped' -or $script:tasks.u3.End -ne (ConvertTo-Time (At 13))) { throw 'wrong stop' }
    $Linger = 9999
    Update-Tasks
    Update-Frame 120 14 0
    if ($script:canvas.Plain(13) -notmatch '4 background tasks, 2 not shown') { throw 'missing task count' }
    # A higher window: boxes with a double border. More tasks give more and lower boxes; only what cannot fit is counted.
    $few = $script:visibleTasks
    foreach ($case in @(4, 24, 4, 1), @(5, 24, 5, 2), @(12, 24, 12, 3), @(14, 24, 12, 3), @(4, 15, 4, 1)) {
        $count, $high, $boxes, $rows = $case
        $script:visibleTasks = @(1..$count | ForEach-Object { $few[0] })
        Update-Frame 120 $high 0
        $lines = 0..($high - 1) | ForEach-Object { $script:canvas.Plain($_) }
        $found = [regex]::Matches(($lines -join "`n"), "$([char]0x2554)$([char]0x2550) >_ job4 ").Count
        $foundRows = @($lines | Where-Object { $_ -match '>_ job4 ' }).Count
        if ($found -ne $boxes -or $foundRows -ne $rows) { throw "$count tasks in $high lines: $found boxes in $foundRows rows`n$($lines -join "`n")" }
        if (($lines[-1] -match 'not shown') -ne ($boxes -lt $count)) { throw "wrong count of hidden tasks: $($lines[-1])" }
        if (($lines -join "`n") -notmatch "42% +$([char]0x2551)") { throw "no output in a task box`n$($lines -join "`n")" }
    }
    $script:visibleTasks = $few
    [IO.File]::AppendAllText($script:main.Path, "$next`n")
    Read-ClaudeLines $script:main $null
    if ([ObsTime]::Worked($script:active, $script:prompts, 600, $false) -ne 15) { throw 'wrong incremental work time' }
    $Linger = 5
    Update-Tasks
    if ($script:visibleTasks.Count -ne 1 -or $script:visibleTasks[0].Id -ne 'b4') { throw 'wrong tasks after prompt' }
    $task = $script:tasks.u4
    [IO.File]::WriteAllText($state, '')
    $task.ReadAt = [datetime]::MinValue
    Update-Tasks
    Update-Frame 120 14 0
    if ($script:canvas.Plain(11) -notmatch 'no output yet$') { throw 'wrong empty running row' }
    [IO.File]::WriteAllText($state, "[killed]`nmore [exited with code 0]")
    $task.ReadAt = [datetime]::MinValue
    Update-Tasks
    if ($task.State -ne 'running' -or $task.Output -ne 'more [exited with code 0]') { throw 'matched a partial or earlier mark' }
    $script:claudeFile = "$PID.json"
    Update-Tasks
    if ($task.State -ne 'stopped' -or $task.End -ne $task.Result) { throw 'task outlived its Claude' }
    $script:claudeFile = $null
    [IO.File]::WriteAllText($state, '[killed]')
    $script:tasks.u4 = @{ Path = $state; State = 'running'; ReadAt = [datetime]::MinValue; Start = $t0; Name = 'job4' }
    Update-Tasks
    Update-Frame 120 14 0
    if ($script:canvas.Plain(11) -notmatch 'no output$') { throw 'wrong empty stopped row' }
    foreach ($case in @{'[exited with code 0]'='done'; '[exited with code 1]'='failed'; '[killed]'='stopped'}.GetEnumerator()) {
        $task = $script:tasks.u4 = @{ Path = $state; State = 'running'; ReadAt = [datetime]::MinValue; Start = $t0; Name = 'job4' }
        [IO.File]::WriteAllText($state, "progress`r`n$($case.Key)`n `n")
        Update-Tasks
        if ($task.State -ne $case.Value -or $task.End -ne [IO.File]::GetLastWriteTimeUtc($state) -or $task.Output -ne 'progress') { throw "wrong end for $($case.Key)" }
        $script:notices.u4 = @{ Status = 'failed'; Time = $t0 }
        Set-TaskNotice 'u4'
        $task.ReadAt = [datetime]::MinValue
        [IO.File]::WriteAllText($state, 'changed')
        Update-Tasks
        if ($task.State -ne $case.Value -or $task.Output -ne 'progress') { throw 'finished task changed' }
    }
    # MCP servers: one box each, with the action but not its input.
    foreach ($case in @('mcp__claude_ai_Gmail__search_threads', 'Gmail', 'search threads'), @('mcp__claude-in-chrome__navigate', 'Chrome', 'navigate'),
        @('mcp__01234567-89ab-4cde-8f01-23456789abcd__get_file', '01234567', 'get file'), @('mcp__plugin_claude-platform_docs__get_doc', 'claude-platform docs', 'get doc')) {
        $mcp = Split-McpName $case[0]
        if ($mcp.Server -ne $case[1] -or $mcp.Action -ne $case[2]) { throw "wrong name for $($case[0]): $($mcp.Server), $($mcp.Action)" }
    }
    if (Split-McpName 'Bash') { throw 'took a normal tool for an MCP server' }
    function Result($s, $id, $bad) { @{ type = 'user'; timestamp = $s; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = $id; is_error = $bad; content = 'text' }) } } }
    function Screen($high) { Update-Frame 120 $high 0; (0..($high - 1) | ForEach-Object { $script:canvas.Plain($_) }) -join "`n" }
    Reset-View
    $script:mainFile = Get-Item "$root\claude\C--demo-shop\s1.jsonl"
    $script:main = New-Reader "$root\mcp.jsonl"
    $worker = @{ Name = 'claude-1'; Kind = 'claude'; State = 'running'; Log = New-Reader "$root\mcp-sub.jsonl" }
    $t0 = [datetime]::UtcNow.AddSeconds(-30)
    Save $script:main.Path @((Use 0 'g1' 'mcp__claude_ai_Gmail__search_threads' @{ query = 'secret-query' }), (Result (At 4) 'g1' $false),
        (Use 5 'g2' 'mcp__claude_ai_Gmail__get_thread' @{}), (Use 6 'c1' 'mcp__claude-in-chrome__navigate' @{}), (Result (At 8) 'c1' $true))
    Save $worker.Log.Path @((Use 7 'w1' 'mcp__scrappy__fetch' @{ url = 'https://example.com' }), (Use 7 'w2' 'mcp__scrappy__fetch' @{ url = 'https://example.com' }))
    Read-ClaudeLines $script:main $null
    Read-ClaudeLines $worker.Log $worker
    Update-Servers
    $boxes = Screen 24
    foreach ($want in "$($Thick.Icon) Gmail ", "$($Thick.Icon) Chrome ", "$($Thick.Icon) scrappy .+ claude-1 ", 'get thread  0m 2\ds', 'failed navigate  0m 02s', '1 call  1 error', '2 calls  2 running') {
        if ($boxes -notmatch $want) { throw "missing in the server boxes: $want`n$boxes" }
    }
    if (($boxes -split "`n" | Where-Object { $_.Contains($Thick.V) }) -match 'secret-query') { throw "a server box shows the input`n$boxes" }
    if ($script:main.Doing -ne 'Chrome: navigate') { throw "raw tool name: $($script:main.Doing)" }
    # Background commands keep their place, servers are counted.
    $script:visibleTasks = @(1..11 | ForEach-Object { $few[0] })
    $boxes = Screen 24
    if ([regex]::Matches($boxes, '>_ job4 ').Count -ne 11 -or $boxes -notmatch '3 connectors, 2 not shown') { throw "wrong order of boxes`n$boxes" }
    $script:visibleTasks = @()
    if ((Screen 14) -notmatch '3 connectors, 3 not shown') { throw 'low window lost the servers without a word' }
    # A stop or the end of an agent also ends a call that never got its result.
    $script:stopped = [datetime]::UtcNow; $worker.State = 'done'
    Update-Servers
    if ($script:servers.Gmail.Last.State -ne 'stopped' -or @($script:servers.Values | Where-Object { $_.Open.Count }).Count) { throw 'a stopped call still runs' }
    foreach ($server in $script:servers.Values) { $server.Last.End = [datetime]::UtcNow.AddSeconds(-61) }
    Update-Servers
    if ($script:visibleServers.Count) { throw 'servers stay longer than a minute' }
    # The bottom line: the most urgent thing first.
    Reset-View
    $script:mainFile = Get-Item "$root\claude\C--demo-shop\s1.jsonl"
    $script:main = New-Reader "$root\line.jsonl"
    $now = [datetime]::UtcNow
    function Last-Line($width = 150) { Update-Frame $width 24 0; $script:canvas.Plain(23) }
    function Expect($want) { $line = Last-Line; if ($line -notmatch $want) { throw "bottom line is not '$want': $line" } }
    $row = Use 0 'q1' 'Bash' @{ command = 'x' }
    $row.message.usage = @{ input_tokens = 2000; cache_read_input_tokens = 139000; cache_creation_input_tokens = 1000; output_tokens = 5 }
    $empty = Use 1 'q2' 'Bash' @{ command = 'x' }
    $empty.message.usage = @{ input_tokens = 0; output_tokens = 0 }
    Save $script:main.Path @($row, $empty)
    Read-ClaudeLines $script:main $null
    $script:cleared = $now.AddSeconds(-125)
    Expect 'Claude working  2m +context 142\.0k   worked 0m   \+0 -0'
    if ((Last-Line 70) -notmatch 'Claude working  2m +worked 0m ') { throw "narrow bottom line: $(Last-Line 70)" }
    $script:main.Last = $now.AddMinutes(-12); Expect 'Claude silent  12m'
    $script:main.Idle = $true; Expect 'Idle  12m'
    $script:main.Last = $now.AddSeconds(-130); Expect 'Your turn  2m ago'
    $script:visibleTasks = @(@{ Name = 'job'; State = 'running'; Start = $now.AddSeconds(-200); Output = 'x'; Recent = @('x') }); Expect '1 background command running  longest 3m'
    foreach ($n in 1, 2) { $script:workers["w$n"] = @{ Name = "claude-$n"; Kind = 'claude'; Role = 'x'; Task = 'x'; State = 'running'; Start = $now.AddSeconds(-400 * $n); Log = New-Reader 'x' }; $script:workers["w$n"].Log.Last = $now.AddSeconds(-34) }
    Expect '2 agents working  longest 13m'
    $script:main.Calls['ask'] = @{ name = 'AskUserQuestion' }; Expect 'Claude asks you something'
    $script:workers.w2.State = 'failed'; Expect 'claude-2 failed  3\ds ago '
    'ok'
} finally { if (-not $KeepIn -and (Test-Path $root)) { Remove-Item -Recurse -Force $root } }
