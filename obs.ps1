#requires -Version 5.1 -PSEdition Desktop
# obs.ps1 [-Days 1] [-Project name] [-Watch [-Every 10]] [-Raw]
# Reads the logs that Claude Code, Codex and Gemini (agy) already write, and asks `agy usage` for the Gemini limit.
param(
    [ValidateRange(0.01, 3650)][double]$Days = 1,
    [string]$Project = '',
    [switch]$Watch,
    [ValidateRange(1, 3600)][int]$Every = 10,
    [switch]$Raw,
    [string]$ClaudeRoot = "$HOME\.claude\projects",
    [string]$CodexRoot = "$HOME\.codex\sessions",
    [string]$GeminiRoot = "$HOME\.gemini\antigravity-cli\brain"
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue
$json.RecursionLimit = 1000
. "$PSScriptRoot\quota.ps1"

function Get-Phase([string]$tool, [string]$command) {
    switch -Regex ($tool) {
        '^(AskUserQuestion|ExitPlanMode)$' { return 'Waiting for you' }
        '^(Edit|Write|NotebookEdit|FileChange)$' { return 'Coding' }
        '^(read_file|Read|Grep|Glob|WebFetch|WebSearch|ToolSearch)$|__(search|fetch|crawl|get|read|list)' { return 'Understanding' }
        '^(Task(Create|Update|List|Get)|TodoWrite|EnterPlanMode)$' { return 'Planning' }
        '^(Agent|Task|SendMessage)$' { return 'Delegating' }
        '^(Bash|PowerShell)$' {
            if ($command -match '\b(pytest|unittest|vitest|jest|playwright|ruff|mypy|tsc|eslint)\b|\b(npm|pnpm|yarn|cargo|go|dotnet)( run)? test\b') { return 'Testing' }
            if ($command -match '^\s*(cd [^;&]+(&&|;)\s*)?(cat|ls|head|tail|grep|rg|find|wc|sed -n|git (log|diff|status|show)|Get-Content|Get-ChildItem|Select-String)\b') { return 'Understanding' }
            return 'Other commands'
        }
    }
    'Other tools'
}

function New-Log($source, $agent, $project, $session) {
    @{ Source = $source; Agent = $agent; Project = $project; Session = $session; Last = $null; Failed = @{}
       Calls = New-Object Collections.ArrayList; Usage = New-Object Collections.ArrayList
       Runs = New-Object Collections.ArrayList; Phases = @{}; Notices = @{} }
}

# Time between two log lines goes to the phase of the later line. An empty phase only moves the clock.
function Step-Clock($log, $time, $phase) {
    if ($log.Last -and $phase -and $time -gt $log.Last) { $log.Phases[$phase] += ($time - $log.Last).TotalSeconds }
    if (-not $log.Last -or $time -gt $log.Last) { $log.Last = $time }
}

function Add-Run($log, $start, $end, $outcome) {
    [void]$log.Runs.Add([pscustomobject]@{ Source = $log.Source; Agent = $log.Agent; Project = $log.Project; Session = $log.Session
        Start = $start; Seconds = [math]::Max(0, ($end - $start).TotalSeconds); Outcome = $outcome })
}

function Add-Call($log, $tool, $phase, $ok, $retry, $seconds, $time) {
    [void]$log.Calls.Add([pscustomobject]@{ Source = $log.Source; Agent = $log.Agent; Project = $log.Project; Session = $log.Session
        Time = $time; Tool = $tool; Phase = $phase; Ok = $ok; Retry = $retry; Seconds = $seconds })
}

function Add-Usage($log, $model, $in, $read, $write, $out, $cost) {
    [void]$log.Usage.Add([pscustomobject]@{ Source = $log.Source; Agent = $log.Agent; Project = $log.Project; Session = $log.Session
        Model = $model; Input = $in; CacheRead = $read; CacheWrite = $write; Output = $out; Cost = $cost })
}

function ConvertTo-Time([string]$s) { [datetime]::Parse($s, [cultureinfo]::InvariantCulture, 'AdjustToUniversal') }

# Agents append to these files while we read them, so the file must stay open for writing.
function Open-Log($path) {
    New-Object IO.StreamReader (New-Object IO.FileStream $path, 'Open', 'Read', 'ReadWrite,Delete')
}

$rxTime = [regex]'"timestamp":"([^"]+)"'
$rxResult = [regex]'"tool_use_id":"([^"]+)"'
$rxNotice = [regex]'<tool-use-id>(\w+)</tool-use-id>.*?<status>(\w+)</status>'

function Read-ClaudeLog($file, $since) {
    $meta = $null
    $metaPath = $file.FullName -replace '\.jsonl$', '.meta.json'
    if ($file.Name -like 'agent-*' -and (Test-Path -LiteralPath $metaPath)) { $meta = $json.DeserializeObject([IO.File]::ReadAllText($metaPath)) }
    $isSub = $file.Name -like 'agent-*'
    $agent = if ($meta -and $meta['agentType']) { $meta['agentType'] } elseif ($isSub) { 'subagent' } else { 'claude (main)' }
    $folder = $file.FullName.Substring($ClaudeRoot.Length).TrimStart('\').Split('\')[0]
    $log = New-Log 'claude' $agent $folder $file.BaseName
    $pending = @{}; $seen = @{}
    $first = $null; $start = $null; $end = $null; $stop = $null; $bad = $false
    $live = $file.LastWriteTimeUtc -gt [datetime]::UtcNow.AddMinutes(-10)
    $reader = Open-Log $file.FullName
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.Contains('<task-notification>')) {
                foreach ($m in $rxNotice.Matches($line)) { $log.Notices[$m.Groups[1].Value] = $m.Groups[2].Value }
            }
            $isAssistant = $line.Contains('"type":"assistant"')
            if (-not $isAssistant -and -not $line.Contains('"type":"user"')) { continue }

            # Tool results hold most of the bytes. The three fields needed come out by regex, without a JSON parse.
            if (-not $isAssistant -and $line.Contains('"type":"tool_result"')) {
                $time = ConvertTo-Time $rxTime.Match($line).Groups[1].Value
                if ($time -lt $since) { continue }
                $call = $pending[$rxResult.Match($line).Groups[1].Value]
                if (-not $call) { Step-Clock $log $time $null; continue }
                $pending.Remove($call.Id)
                $ok = -not $line.Contains('"is_error":true')
                $log.Failed[$call.Tool] = -not $ok
                Step-Clock $log $time $(if ($call.Retry) { 'Retries' } else { $call.Phase })
                Add-Call $log $call.Tool $call.Phase $ok $call.Retry ($time - $call.Time).TotalSeconds $call.Time
                continue
            }

            try { $row = $json.DeserializeObject($line) } catch { continue }  # last line can be half written
            if ($row['type'] -notin 'assistant', 'user' -or -not $row['timestamp']) { continue }
            $time = ConvertTo-Time $row['timestamp']
            if ($time -lt $since) { continue }
            if (-not $first) { $first = $time }
            $msg = $row['message']

            if ($row['type'] -eq 'user') {
                $text = if ($msg['content'] -is [string]) { $msg['content'] } else { ($msg['content'] | ForEach-Object { $_['text'] }) -join ' ' }
                if ($text.StartsWith('[Request interrupted')) { $bad = $true; $end = $time; Step-Clock $log $time $null; continue }
                $isNotice = $text.StartsWith('<task-notification>')
                Step-Clock $log $time $(if ($isNotice) { 'Waiting on background' })
                if ($isSub -or $isNotice -or $row['isMeta']) { continue }
                # A prompt sent while Claude still works steers the same task; it does not start a new one.
                if ($start -and $stop -and -not $bad -and $stop -ne 'end_turn') { continue }
                if ($start -and ($stop -or $bad)) { Add-Run $log $start $end $(if ($bad) { 'failed' } else { 'completed' }) }
                $start = $time; $end = $time; $stop = $null; $bad = $false
                continue
            }

            if ($row['isApiErrorMessage']) { $bad = $true; $end = $time; Step-Clock $log $time $null; continue }
            # No model reply takes 10 minutes: the laptop slept, or a usage limit was reached.
            if ($log.Last -and ($time - $log.Last).TotalMinutes -gt 10) { Step-Clock $log $time 'Stalled' }
            $end = $time; $bad = $false
            if ($msg['stop_reason']) { $stop = $msg['stop_reason'] }
            foreach ($b in $msg['content']) {
                if ($b['type'] -eq 'tool_use') {
                    $phase = Get-Phase $b['name'] $b['input']['command']
                    $retry = [bool]$log.Failed[$b['name']]
                    $log.Failed[$b['name']] = $false  # one failure explains one retry, not a whole parallel batch
                    $pending[$b['id']] = @{ Id = $b['id']; Tool = $b['name']; Phase = $phase; Retry = $retry; Time = $time }
                    Step-Clock $log $time $(if ($retry) { 'Retries' } else { $phase })
                } elseif ($b['type'] -like '*thinking') { Step-Clock $log $time 'Planning' }
                else { Step-Clock $log $time 'Writing replies' }
            }
            # One reply is logged as several lines that repeat the same usage.
            $u = $msg['usage']
            if ($u -and -not $seen[$msg['id']]) {
                $seen[$msg['id']] = $true
                $write = [long]$u['cache_creation_input_tokens']
                $cost = Get-ReplyCost $msg['model'] $u
                Add-Usage $log $msg['model'] ([long]$u['input_tokens']) ([long]$u['cache_read_input_tokens']) $write ([long]$u['output_tokens']) $cost
            }
        }
    } finally { $reader.Dispose() }

    if ($isSub -and $first) {
        $outcome = if ($meta -and $meta['finished']) { 'completed' } elseif ($live) { 'running' } else { 'failed' }
        Add-Run $log $first $log.Last $outcome
        if ($meta) { $log.Runs[0] | Add-Member ToolUseId $meta['toolUseId'] }
    } elseif ($start -and ($stop -or $bad)) {
        Add-Run $log $start $end $(if ($bad) { 'failed' } elseif ($stop -eq 'end_turn') { 'completed' } elseif ($live) { 'running' } else { 'failed' })
    }
    $log
}

function Read-CodexLog($file, $since) {
    $log = New-Log 'codex' 'codex' '' $file.BaseName
    $model = 'codex'; $start = $null; $base = @(0, 0, 0); $total = $base
    $live = $file.LastWriteTimeUtc -gt [datetime]::UtcNow.AddMinutes(-10)
    $reader = Open-Log $file.FullName
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -notmatch '"type":"(session_meta|turn_context|task_started|task_complete|turn_aborted|token_count|item_completed)"') { continue }
            try { $row = $json.DeserializeObject($line) } catch { continue }
            $p = $row['payload']
            if ($row['type'] -eq 'session_meta') { $log.Project = $p['cwd']; continue }
            if ($row['type'] -eq 'turn_context') { $model = $p['model']; $log.Agent = "codex $model $($p['effort'])"; continue }
            if ($row['type'] -ne 'event_msg') { continue }
            $time = ConvertTo-Time $row['timestamp']
            if ($p['type'] -eq 'token_count' -and $p['info']) {
                $t = $p['info']['total_token_usage']
                $total = $t['input_tokens'], $t['cached_input_tokens'], $t['output_tokens']
                if ($time -lt $since) { $base = $total }
            }
            if ($time -lt $since) { continue }
            switch ($p['type']) {
                'task_started' { $start = $time; Step-Clock $log $time $null }
                'task_complete' { if ($start) { Add-Run $log $start $time 'completed'; $start = $null } }
                'turn_aborted' { if ($start) { Add-Run $log $start $time 'failed'; $start = $null } }
                'item_completed' {
                    $i = $p['item']
                    if ($i['type'] -eq 'Reasoning') { Step-Clock $log $time 'Planning' }
                    elseif ($i['type'] -eq 'AgentMessage') { Step-Clock $log $time 'Writing replies' }
                    elseif ($i['type'] -in 'CommandExecution', 'FileChange') {
                        $phase = if ($i['type'] -eq 'FileChange') { 'Coding' } else { Get-Phase 'Bash' (@($i['command'])[-1]) }
                        $retry = [bool]$log.Failed[$i['type']]
                        $ok = $i['status'] -eq 'completed'
                        $log.Failed[$i['type']] = -not $ok
                        $from = if ($log.Last) { $log.Last } else { $time }
                        Step-Clock $log $time $(if ($retry) { 'Retries' } else { $phase })
                        Add-Call $log $i['type'] $phase $ok $retry ([math]::Max(0, ($time - $from).TotalSeconds)) $time
                    }
                }
            }
        }
    } finally { $reader.Dispose() }
    if ($start) { Add-Run $log $start $log.Last $(if ($live) { 'running' } else { 'failed' }) }
    if ($total[0] -gt $base[0]) {
        $read = $total[1] - $base[1]
        Add-Usage $log $model ($total[0] - $base[0] - $read) $read 0 ($total[2] - $base[2]) (Get-Cost $model ($total[0] - $base[0] - $read) ($total[2] - $base[2]) $read 0 0 $false)
    }
    $log
}

function Read-GeminiLog($file, $since) {
    $log = New-Log 'gemini' 'gemini' '' ($file.FullName.Substring($GeminiRoot.Length).TrimStart('\').Split('\')[0])
    $start = $null; $final = $false; $lastError = $false
    $waiting = New-Object Collections.Queue
    $reader = Open-Log $file.FullName
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            try { $row = $json.DeserializeObject($line) } catch { continue }
            if (-not $row['created_at']) { continue }
            $time = ConvertTo-Time $row['created_at']
            if ($time -lt $since) { continue }
            if ($row['model']) { $log.Agent = $row['model'] }
            $lastError = $row['status'] -eq 'ERROR'
            if ($row['type'] -eq 'USER_INPUT') { $start = $time; $final = $false; Step-Clock $log $time $null; continue }
            if ($row['type'] -eq 'PLANNER_RESPONSE') {
                Step-Clock $log $time 'Planning'
                Add-Usage $log $row['model'] ([long]$row['input_tokens']) ([long]$row['cache_read_tokens']) 0 ([long]$row['output_tokens']) (Get-Cost $row['model'] $row['input_tokens'] $row['output_tokens'] $row['cache_read_tokens'] 0 0 $false)
                foreach ($c in $row['tool_calls']) { if ($c) { $waiting.Enqueue($c) } }
                $final = -not $row['tool_calls'] -and [bool]$row['content']
            } elseif ($waiting.Count) {
                $c = $waiting.Dequeue(); $tool = $c['name']
                $phase = if ($tool -eq 'run_command') { Get-Phase 'Bash' ([string]$c['args']['CommandLine']).Trim('"') } else { Get-Phase $tool '' }
                $m = [regex]::Match([string]$row['content'], 'Created At: (\S+)\s+Completed At: (\S+)')
                $end = if ($m.Success) { ConvertTo-Time $m.Groups[2].Value } else { $time }
                $retry = [bool]$log.Failed[$tool]
                $log.Failed[$tool] = $lastError
                Step-Clock $log $end $(if ($retry) { 'Retries' } else { $phase })
                Add-Call $log $tool $phase (-not $lastError) $retry ($end - $time).TotalSeconds $time
            }
        }
    } finally { $reader.Dispose() }
    if ($start) {
        # The log has the time when the answer began; the file was last written when it ended.
        if ($final) { Step-Clock $log $file.LastWriteTimeUtc 'Writing replies' }
        $silent = ([datetime]::UtcNow - $file.LastWriteTimeUtc).TotalMinutes
        Add-Run $log $start $log.Last $(if ($final) { 'completed' } elseif ($silent -lt $(if ($lastError) { 5 } else { 10 })) { 'running' } else { 'failed' })
    }
    $log
}

$cache = @{}
function Get-Metrics {
    $since = [datetime]::UtcNow.AddDays(-$Days)
    $logs = foreach ($src in @(@{ Root = $ClaudeRoot; Kind = 'claude'; Filter = '*.jsonl' }, @{ Root = $CodexRoot; Kind = 'codex'; Filter = '*.jsonl' }, @{ Root = $GeminiRoot; Kind = 'gemini'; Filter = 'transcript.jsonl' })) {
        if (-not (Test-Path -LiteralPath $src.Root)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $src.Root -Recurse -Filter $src.Filter -File) {
            if ($f.LastWriteTimeUtc -lt $since) { continue }
            $hit = $cache[$f.FullName]
            # "running" turns into "failed" by age alone, so those files are read again even when they did not grow.
            if (-not $hit -or $hit.Length -ne $f.Length -or @($hit.Log.Runs | Where-Object Outcome -eq 'running').Count) {
                $log = switch ($src.Kind) { 'claude' { Read-ClaudeLog $f $since } 'codex' { Read-CodexLog $f $since } 'gemini' { Read-GeminiLog $f $since } }
                $hit = $cache[$f.FullName] = @{ Length = $f.Length; Log = $log }
            }
            if ($hit.Log.Project -like "*$Project*") { $hit.Log }
        }
    }
    $logs = @($logs)
    # The parent's notification knows about killed and failed subagents; the subagent's own file does not.
    $notices = @{}
    foreach ($l in $logs) { foreach ($k in $l.Notices.Keys) { $notices[$k] = $l.Notices[$k] } }
    $phases = @{}
    foreach ($l in $logs) { foreach ($k in $l.Phases.Keys) { $phases[$k] += $l.Phases[$k] } }
    $runs = @($logs | ForEach-Object { $_.Runs })
    foreach ($r in $runs) {
        if ($r.PSObject.Properties['ToolUseId'] -and $r.ToolUseId -and $notices[$r.ToolUseId] -in 'failed', 'killed') { $r.Outcome = 'failed' }
    }
    [pscustomobject]@{
        Since = $since.ToLocalTime(); Runs = $runs; Phases = $phases
        Calls = @($logs | ForEach-Object { $_.Calls }); Usage = @($logs | ForEach-Object { $_.Usage })
        Quotas = @(Get-Quotas $CodexRoot)
    }
}

function Format-Span($s) {
    if ($null -eq $s) { return '-' }
    if ($s -lt 60) { return '{0:0.0}s' -f $s }
    if ($s -lt 3600) { return '{0}m {1:00}s' -f [math]::Floor($s / 60), [math]::Floor($s % 60) }
    '{0}h {1:00}m' -f [math]::Floor($s / 3600), [math]::Floor($s % 3600 / 60)
}
function Format-Count($n) { if ($n -ge 1e6) { '{0:0.0}M' -f ($n / 1e6) } elseif ($n -ge 1e3) { '{0:0.0}k' -f ($n / 1e3) } else { "$n" } }
function Format-Rate($part, $whole) { if ($whole) { '{0:0.0}%' -f (100 * $part / $whole) } else { '-' } }
function Get-Quantile($values, $q) {
    $v = @($values | Sort-Object)
    if ($v.Count) { $v[[math]::Max(0, [math]::Ceiling($q * $v.Count) - 1)] }
}
function Get-Sum($rows, $name) { [double]($rows | Measure-Object $name -Sum).Sum }
function Show-Table($title, $rows) {
    Write-Host "`n$title" -ForegroundColor Cyan
    if ($rows) { ($rows | Format-Table -AutoSize | Out-String -Width 160).Trim("`r", "`n") | Write-Host } else { Write-Host 'none' }
}

function Show-Metrics($m) {
    $done = @($m.Runs | Where-Object Outcome -eq 'completed').Count
    $failed = @($m.Runs | Where-Object Outcome -eq 'failed').Count
    $running = @($m.Runs | Where-Object Outcome -eq 'running').Count
    $badCalls = @($m.Calls | Where-Object { -not $_.Ok }).Count
    $retries = @($m.Calls | Where-Object Retry)
    $recovered = @($retries | Where-Object Ok).Count
    $ended = @($m.Runs | Where-Object Outcome -ne 'running' | ForEach-Object Seconds)
    Write-Host ("AGENT OBSERVABILITY  since {0:yyyy-MM-dd HH:mm}{1}" -f $m.Since, $(if ($Project) { "  project *$Project*" })) -ForegroundColor Yellow
    Write-Host ("Runs        {0} completed, {1} failed, {2} running" -f $done, $failed, $running)
    Write-Host ("Success     {0}    Failure {1}" -f (Format-Rate $done ($done + $failed)), (Format-Rate $failed ($done + $failed)))
    Write-Host ("Latency     median {0}, p95 {1} per run" -f (Format-Span (Get-Quantile $ended 0.5)), (Format-Span (Get-Quantile $ended 0.95)))
    Write-Host ("Tool calls  {0}, {1} failed" -f $m.Calls.Count, (Format-Rate $badCalls $m.Calls.Count))
    Write-Host ("Retries     {0} of calls, {1} of retries worked" -f (Format-Rate $retries.Count $m.Calls.Count), (Format-Rate $recovered $retries.Count))
    $tones = @{ dim = 'DarkGray'; good = 'Green'; low = 'Yellow'; out = 'Red'; claude = 'DarkYellow'; codex = 'Green'; gemini = 'Magenta' }
    foreach ($p in Get-QuotaLine $m.Quotas $true) { Write-Host $p.Text -NoNewline -ForegroundColor $tones[$p.Tone] }
    Write-Host ''

    $all = ($m.Phases.Values | Measure-Object -Sum).Sum
    Show-Table 'WHERE THE TIME GOES (all agents added together)' @($m.Phases.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object {
        [pscustomobject]@{ Phase = $_.Key; Time = Format-Span $_.Value; Share = Format-Rate $_.Value $all; Bar = '#' * [math]::Round(30 * $_.Value / $all) } })

    Show-Table 'AGENTS' @($m.Runs | Group-Object Agent | Sort-Object Count -Descending | ForEach-Object {
        $name = $_.Name; $r = $_.Group
        $calls = @($m.Calls | Where-Object Agent -eq $name); $use = @($m.Usage | Where-Object Agent -eq $name)
        $ok = @($r | Where-Object Outcome -eq 'completed').Count; $no = @($r | Where-Object Outcome -eq 'failed').Count
        [pscustomobject]@{ Agent = $name; Runs = $r.Count; Success = Format-Rate $ok ($ok + $no)
            Median = Format-Span (Get-Quantile $r.Seconds 0.5); Calls = $calls.Count
            CallsFailed = Format-Rate @($calls | Where-Object { -not $_.Ok }).Count $calls.Count
            Retries = @($calls | Where-Object Retry).Count; Output = Format-Count (Get-Sum $use Output)
            USD = $(if (@($use | Where-Object { $null -ne $_.Cost }).Count) { '{0:0.00}' -f (Get-Sum $use Cost) } else { '-' }) } })

    Show-Table 'TOOLS (top 12)' @($m.Calls | Group-Object Tool | Sort-Object Count -Descending | Select-Object -First 12 | ForEach-Object {
        $g = $_.Group
        [pscustomobject]@{ Tool = $_.Name; Calls = $_.Count; Failed = Format-Rate @($g | Where-Object { -not $_.Ok }).Count $_.Count
            Retries = @($g | Where-Object Retry).Count; Median = Format-Span (Get-Quantile $g.Seconds 0.5); P95 = Format-Span (Get-Quantile $g.Seconds 0.95) } })

    Show-Table 'TOKENS (USD at API prices, not your subscription bill)' @($m.Usage | Where-Object Model -ne '<synthetic>' | Group-Object Model | Sort-Object { Get-Sum $_.Group Cost } -Descending | ForEach-Object {
        $g = $_.Group
        [pscustomobject]@{ Model = $_.Name; Input = Format-Count (Get-Sum $g Input); CacheRead = Format-Count (Get-Sum $g CacheRead)
            CacheWrite = Format-Count (Get-Sum $g CacheWrite); Output = Format-Count (Get-Sum $g Output)
            USD = $(if ($null -ne $g[0].Cost) { '{0:0.00}' -f (Get-Sum $g Cost) } else { '-' }) } })
}

if ($Raw) { Get-Metrics; return }
$asked = [datetime]::MinValue
do {
    if (([datetime]::UtcNow - $asked).TotalMinutes -ge 10) { Start-GeminiQuota; $asked = [datetime]::UtcNow }
    if ($script:geminiJob -and -not $Watch) { [void]$script:geminiJob.WaitForExit(15000) }
    $m = Get-Metrics
    if ($Watch) { Clear-Host }
    Show-Metrics $m
    if ($Watch) { Write-Host "`nRefresh every $Every s. Ctrl+C stops."; Start-Sleep $Every }
} while ($Watch)
