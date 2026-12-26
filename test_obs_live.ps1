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
    Save "$root\claude\C--demo-shop\s1\subagents\agent-a$n.jsonl" $rows
    $meta = @{ agentType = $role; description = $task; toolUseId = "toolu_$n" }
    if ($finished) { $meta.finished = $true }
    [IO.File]::WriteAllText("$root\claude\C--demo-shop\s1\subagents\agent-a$n.meta.json", ($meta | ConvertTo-Json))
}

try {
    Save "$root\claude\C--demo-shop\s1.jsonl" @(
        @{ type = 'user'; timestamp = At 0; origin = @{ kind = 'human' }; message = @{ content = 'port the shop to rust' } },
        (Use 5 'b1' 'Bash' @{ command = 'bash agents.sh implement wt spec.md out' }),
        (Use 60 's1' 'SendMessage' @{ to = 'a2'; summary = 'use the new schema' }),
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
    Save ($gem -f 'g2') @(@{ type = 'USER_INPUT'; status = 'DONE'; created_at = At -900; content = 'other-session' }, @{ type = 'x' })
    if ($KeepIn) { return }

    $frame = (& "$PSScriptRoot\obs-live.ps1" -Once -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini" -Width 170 -Height 60) -join "`n"
    # Clock and messages are on the right, so a message is "from > to" with its text on the next line.
    foreach ($want in 'you . orchestrator\s*\n.*port the shop', 'orchestrator . claude-2\s*\n.*use the new schema', 'claude-1 . orchestrator\s*\n.*billing ported all green',
        'claude-3 . orchestrator\s*\n.*ended: killed', 'codex-1 . orchestrator\s*\n.*spec done', 'orchestrator . gemini-1\s*\n.*Review the diff', 'gemini-1 . orchestrator\s*\n.*two bugs found',
        'Edit\(bill\.rs\)', '- old line', '\+ new line', 'queue broke', 'read_file\(diff\.md\)', 'file does not exist', '5 working', '9 agents', '1\.5k +1 calls', '\+1 -1', 'prices \$0\.30 ', 'clock') {
        if ($frame -notmatch $want) { throw "missing: $want`n$frame" }
    }
    if ($frame -match '[+-] (same|end)') { throw 'shows an unchanged line as a change' }
    foreach ($n in 2, 4, 5, 6, 7) { if ($frame -notmatch "$([char]0x2731) claude-$n ") { throw "working agent claude-$n has no box`n$frame" } }
    if ($frame -match 'other-session') { throw 'shows a run of another session' }
    $wait = (& "$PSScriptRoot\obs-live.ps1" -Once -Follow 'not-there-yet' -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini") -join "`n"
    if ($wait -notmatch 'Type to Claude in the pane below') { throw "no start screen`n$wait" }
    'ok'
} finally { if (-not $KeepIn -and (Test-Path $root)) { Remove-Item -Recurse -Force $root } }
