# Run: powershell -NoProfile -File test_obs.ps1
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "obs-test-$PID"
$t0 = [datetime]::UtcNow.AddHours(-1)
function At($s) { $t0.AddSeconds($s).ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
function User($s, $text) { @{ type = 'user'; timestamp = At $s; message = @{ role = 'user'; content = $text } } }
function Reply($s, $id, $stop, $block) {
    @{ type = 'assistant'; timestamp = At $s; message = @{ id = $id; model = 'claude-opus-5-6'; stop_reason = $stop; content = @($block)
        usage = @{ input_tokens = 1000; output_tokens = 1000; cache_read_input_tokens = 0; cache_creation_input_tokens = 1000
            cache_creation = @{ ephemeral_1h_input_tokens = 1000; ephemeral_5m_input_tokens = 0 } } } }
}
function Call($id, $command) { @{ type = 'tool_use'; id = $id; name = 'Bash'; input = @{ command = $command } } }
function Result($s, $id, $bad) { @{ type = 'user'; timestamp = At $s; message = @{ role = 'user'; content = @(@{ type = 'tool_result'; tool_use_id = $id; is_error = $bad; content = 'x' }) } } }
function Save($path, $rows) {
    [void](New-Item -ItemType Directory -Force (Split-Path $path))
    [IO.File]::WriteAllLines($path, [string[]]($rows | ForEach-Object { $_ | ConvertTo-Json -Depth 9 -Compress }))
}
function Assert($name, $got, $want) { if ([math]::Abs($got - $want) -gt 0.01) { throw "${name}: got $got, want $want" } }

try {
    Save "$root\claude\proj\s1.jsonl" @(
        (User 0 'do it'),
        (Reply 10 'm1' 'tool_use' @{ type = 'thinking'; thinking = '' }),
        (Reply 12 'm1' 'tool_use' (Call 'c1' 'uv run pytest')),
        (Result 42 'c1' $true),
        (Reply 47 'm2' 'tool_use' (Call 'c2' 'uv run pytest')),
        (Reply 47 'm2' 'tool_use' (Call 'c3' 'uv run pytest')),
        (Result 67 'c2' $false),
        (Result 67 'c3' $false),
        (Reply 70 'm3' 'end_turn' @{ type = 'text'; text = 'done' }),
        (User 1070 'again'),
        (User 1075 '[Request interrupted by user]'),
        (User 1080 'go on'),
        (Reply 1780 'm4' 'end_turn' @{ type = 'text'; text = 'done' })
    )
    Save "$root\codex\r.jsonl" @(
        @{ type = 'turn_context'; timestamp = At 0; payload = @{ model = 'gpt-x'; effort = 'high' } },
        @{ type = 'event_msg'; timestamp = At 0; payload = @{ type = 'task_started' } },
        @{ type = 'event_msg'; timestamp = At 9; payload = @{ type = 'item_completed'; item = @{ type = 'FileChange'; status = 'completed' } } },
        @{ type = 'event_msg'; timestamp = At 9; payload = @{ type = 'token_count'; info = @{ total_token_usage = @{ input_tokens = 100; cached_input_tokens = 40; output_tokens = 7 } } } },
        @{ type = 'event_msg'; timestamp = At 10; payload = @{ type = 'task_complete' } }
    )
    Save "$root\gemini\g1\.system_generated\logs\transcript.jsonl" @(
        @{ type = 'USER_INPUT'; status = 'DONE'; created_at = At 0; content = 'review' },
        @{ type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = At 5; model = 'gemini-x'; input_tokens = 10; cache_read_tokens = 3; output_tokens = 2; tool_calls = @(@{ name = 'read_file'; args = @{} }) },
        @{ type = 'GENERIC'; status = 'ERROR'; created_at = At 6; content = "Created At: $(At 6)`nCompleted At: $(At 8)" },
        @{ type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = At 9; model = 'gemini-x'; input_tokens = 10; cache_read_tokens = 3; output_tokens = 2; content = 'fine' })
    (Get-Item "$root\gemini\g1\.system_generated\logs\transcript.jsonl").LastWriteTimeUtc = $t0.AddSeconds(20)
    $m = & "$PSScriptRoot\obs.ps1" -Raw -ClaudeRoot "$root\claude" -CodexRoot "$root\codex" -GeminiRoot "$root\gemini"
    $g = @($m.Runs | Where-Object Source -eq 'gemini')
    Assert 'gemini run' $g[0].Seconds 20
    Assert 'gemini failed calls' @($m.Calls | Where-Object { $_.Source -eq 'gemini' -and -not $_.Ok }).Count 1
    Assert 'gemini input' ($m.Usage | Where-Object Source -eq 'gemini' | Measure-Object Input -Sum).Sum 20
    . "$PSScriptRoot\quota.ps1"
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Assert 'quota left' (New-Quota 'x' '5h' 30 ($now + 600)).Left 70
    Assert 'quota after its reset' (New-Quota 'x' '5h' 30 ($now - 600)).Left 100
    $claude = @($m.Runs | Where-Object Source -eq 'claude')
    Assert 'claude runs' $claude.Count 3
    Assert 'failed runs' @($claude | Where-Object Outcome -eq 'failed').Count 1
    Assert 'run latency' $claude[0].Seconds 70
    Assert 'planning' $m.Phases['Planning'] 16
    Assert 'testing' $m.Phases['Testing'] 32
    Assert 'retries' $m.Phases['Retries'] 25
    Assert 'idle time is not counted' (($m.Phases.Values | Measure-Object -Sum).Sum) 799
    Assert 'stalled' $m.Phases['Stalled'] 700
    Assert 'retry calls' @($m.Calls | Where-Object Retry).Count 1
    Assert 'failed calls' @($m.Calls | Where-Object { $_.Source -eq 'claude' -and -not $_.Ok }).Count 1
    # Four replies, each 1k input ($4/M), 1k output ($20/M), 1k one-hour cache write ($8/M); m1 is logged twice.
    if ([math]::Abs(($m.Usage | Measure-Object Cost -Sum).Sum - 0.128) -gt 1e-9) { throw 'cost' }
    $c = @($m.Usage | Where-Object Source -eq 'codex')[0]
    Assert 'codex input' $c.Input 60
    Assert 'codex cached' $c.CacheRead 40
    'ok'
} finally { if (Test-Path $root) { Remove-Item -Recurse -Force $root } }
