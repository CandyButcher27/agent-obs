#requires -Version 5.1 -PSEdition Desktop
# obs-live.ps1 [-Project name] [-Session id] [-Keep 30] [-AllRuns] [-Once]      q quits
# Live map of one Claude Code session: orchestrator in the middle, its agents around it, their messages below.
# Reads the logs that Claude Code, Codex and Gemini (agy) already write, and asks `agy usage` for the Gemini limit.
# Without -Session it moves to the newest session once the shown one has been silent for a minute.
param(
    [string]$Project = '',
    [string]$Session = '',
    [ValidateRange(1, 100000)][int]$Keep = 30,   # minutes that a finished agent stays on screen
    [switch]$AllRuns,                            # also Codex and Gemini runs that this session did not start
    [switch]$Once,                               # print one plain frame and stop
    [ValidateRange(70, 400)][int]$Width = 120,   # -Once only; the live view uses the window size
    [ValidateRange(26, 200)][int]$Height = 36,
    [string]$ClaudeRoot = "$HOME\.claude\projects",
    [string]$CodexRoot = "$HOME\.codex\sessions",
    [string]$GeminiRoot = "$HOME\.gemini\antigravity-cli\brain"
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
# The screen is redrawn several times a second. These loops cost a full CPU core in plain PowerShell.
if (-not ('ObsCanvas' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
public class ObsCanvas {
    readonly int w, h; readonly char[] cells; readonly int[] colors;
    public ObsCanvas(int width, int height) {
        w = width; h = height; cells = new string(' ', w * h).ToCharArray(); colors = new int[w * h];
    }
    public void Put(int x, int y, string s, int color, int max) {
        if (max <= 0 || y < 0 || y >= h) return;
        if (s.Length > max) s = s.Substring(0, max - 1) + "\u2026";
        for (int i = 0; i < s.Length && x + i < w; i++) {
            if (x + i < 0) continue;
            cells[y * w + x + i] = s[i]; colors[y * w + x + i] = color;
        }
    }
    public string Plain(int y) { return new string(cells, y * w, w).TrimEnd(); }
    public string Ansi(int y) {
        var sb = new StringBuilder(); int last = -1;
        for (int i = y * w; i < (y + 1) * w; i++) {
            if (colors[i] != last) { last = colors[i]; sb.Append("\u001b[38;5;").Append(last).Append('m'); }
            sb.Append(cells[i]);
        }
        return sb.ToString();
    }
}
'@
}
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue
$json.RecursionLimit = 1000
. "$PSScriptRoot\quota.ps1"

$Esc = [string][char]27
$Cyan = 117; $Dim = 240; $Grey = 247; $Green = 114; $Yellow = 221; $Red = 203; $White = 255
# One color per kind of agent: bright while it works, darker afterwards.
$Bright = @{ claude = 216; codex = 114; gemini = 141 }
$Dark = @{ claude = 137; codex = 65; gemini = 97 }
# Symbols by code point, so that Windows PowerShell reads this file correctly without a BOM.
$G = @{ H = [char]0x2500; V = [char]0x2502; TL = [char]0x250C; TR = [char]0x2510; BL = [char]0x2514; BR = [char]0x2518
    Dot = [char]0x25CF; Path = [char]0x00B7; Star = [char]0x2731; Hub = [char]0x25C6; Ok = [char]0x2713; Bad = [char]0x2717
    To = [char]0x2192; Pause = [char]0x25CB }
$Spin = 0x280B, 0x2819, 0x2839, 0x2838, 0x283C, 0x2834, 0x2826, 0x2827, 0x2807, 0x280F | ForEach-Object { [char]$_ }

# ---------- reading ----------
$rxTime = [regex]'"(?:timestamp|created_at)":\s*"([^"]+)"'
$rxResult = [regex]'"tool_use_id":"([^"]+)"'
$rxNotice = [regex]'<tool-use-id>(\w+)</tool-use-id>.*?<status>(\w+)</status>'

# Log text can hold escape codes and line breaks that would break the screen.
function Format-Text($s) { ([string]$s -replace '[\p{C}\s]+', ' ' -replace '[*`#]+', '').Trim() }
function ConvertTo-Time([string]$s) { [datetime]::Parse($s, [cultureinfo]::InvariantCulture, 'AdjustToUniversal') }

function Open-Shared($path) { New-Object IO.FileStream $path, 'Open', 'Read', 'ReadWrite,Delete' }

# Only the lines added since the last call. A first read of a big file starts near its end.
function Read-NewLines($log) {
    $fs = Open-Shared $log.Path
    try {
        if ($fs.Length -eq $log.Pos) { return }
        $skipPartial = $false
        if ($log.Pos -eq 0 -and $fs.Length -gt 8MB) { $log.Pos = $fs.Length - 8MB; $skipPartial = $true }
        [void]$fs.Seek($log.Pos, 'Begin')
        $buffer = New-Object byte[] ($fs.Length - $log.Pos)
        $n = $fs.Read($buffer, 0, $buffer.Length)
    } finally { $fs.Dispose() }
    if ($n -le 0) { return }
    $end = [Array]::LastIndexOf($buffer, [byte]10, $n - 1)
    if ($end -lt 0) { return }
    $log.Pos += $end + 1
    $lines = [Text.Encoding]::UTF8.GetString($buffer, 0, $end).Split("`n")
    if ($skipPartial) { $lines | Select-Object -Skip 1 } else { $lines }
}

function Get-FirstTime($path) {
    $r = New-Object IO.StreamReader (Open-Shared $path)
    try {
        for ($i = 0; $i -lt 20 -and $null -ne ($line = $r.ReadLine()); $i++) {
            $m = $rxTime.Match($line)
            if ($m.Success) { return ConvertTo-Time $m.Groups[1].Value }
        }
    } finally { $r.Dispose() }
    (Get-Item -LiteralPath $path).CreationTimeUtc
}

$script:firstTimes = @{}

# Kind: msg (agent to agent), act (tool use), bad (failure)
function Add-Event($time, $from, $to, $text, $kind, $worker, $outward) {
    [void]$script:batch.Add([pscustomobject]@{ Time = $time; From = $from; To = $to; Text = Format-Text $text; Kind = $kind })
    if ($kind -eq 'msg') { $script:sent++ }
    if ($worker -and $script:loaded -and $kind -eq 'msg') { $worker.Pulse = @{ At = [datetime]::UtcNow; Out = $outward } }
}

function Get-CallText($name, $in) {
    $detail = foreach ($k in 'description', 'command', 'file_path', 'pattern', 'query', 'url', 'skill') { if ($in[$k]) { $in[$k]; break } }
    if ($in['file_path']) { $detail = Split-Path $in['file_path'] -Leaf }
    if ($detail) { "${name}: $detail" } else { $name }
}

function Find-Worker($id) { foreach ($w in $script:workers.Values) { if ($w.Id -eq $id -or $w.Name -eq $id) { return $w } } }

function Read-ClaudeLines($log, $worker) {
    $me = if ($worker) { $worker.Name } else { 'orchestrator' }
    foreach ($line in Read-NewLines $log) {
        if (-not $worker -and $line.Contains('<task-notification>')) {
            foreach ($m in $rxNotice.Matches($line)) { $script:notices[$m.Groups[1].Value] = $m.Groups[2].Value }
        }
        $isAssistant = $line.Contains('"type":"assistant"')
        if (-not $isAssistant -and -not $line.Contains('"type":"user"')) { continue }
        if (-not $isAssistant -and $line.Contains('"type":"tool_result"')) {
            $time = ConvertTo-Time $rxTime.Match($line).Groups[1].Value
            $log.Last = $time
            $tool = $log.Calls[$rxResult.Match($line).Groups[1].Value]
            if ($tool -and $line.Contains('"is_error":true')) { Add-Event $time $me '' "$tool failed" 'bad' $worker $false }
            continue
        }
        try { $row = $json.DeserializeObject($line) } catch { continue }
        if ($row['type'] -notin 'assistant', 'user' -or -not $row['timestamp']) { continue }
        $time = ConvertTo-Time $row['timestamp']
        $log.Last = $time
        $content = $row['message']['content']
        if ($row['type'] -eq 'user') {
            if ($worker -or $row['isMeta'] -or ($row['origin'] -and $row['origin']['kind'] -ne 'human')) { continue }
            $text = if ($content -is [string]) { $content } else { ($content | ForEach-Object { $_['text'] }) -join ' ' }
            if ($text -match '^\s*<') { continue }
            $log.Idle = $text.StartsWith('[Request interrupted')
            Add-Event $time 'you' 'orchestrator' $text 'msg' $null $false
            continue
        }
        $log.Idle = $row['message']['stop_reason'] -eq 'end_turn'
        foreach ($b in $content) {
            if ($b['type'] -ne 'tool_use') { continue }
            $in = $b['input']
            $log.Calls[$b['id']] = $b['name']
            foreach ($k in @{ codex = '\bcodex\b|agents\.sh'; gemini = '\bagy\b|agents\.sh' }.GetEnumerator()) {
                if ($in['command'] -match $k.Value) { [void]$script:launches.Add(@{ Kind = $k.Key; Time = $time }) }
            }
            switch ($b['name']) {
                'Agent' { $log.Doing = "launching $($in['description'])" }   # the bus line comes from the agent's own file
                'SendMessage' {
                    $to = Find-Worker $in['to']
                    $text = if ($in['summary']) { $in['summary'] } else { $in['message'] }
                    $target = if ($to) { $to.Name } elseif ($in['to'] -in 'main', 'parent') { 'orchestrator' } else { [string]$in['to'] }
                    Add-Event $time $me $target $text 'msg' $(if ($worker) { $worker } else { $to }) (-not $worker)
                    if ($to -and $to.State -eq 'done') { $to.State = 'running'; $to.Resumed = $true }
                }
                'SubagentHandback' {
                    if ($worker) { $worker.State = 'done'; $worker.Resumed = $false; $worker.Reported = $true }
                    Add-Event $time $me 'orchestrator' $in['message'] 'msg' $worker $false
                }
                default {
                    $log.Doing = Format-Text (Get-CallText $b['name'] $in)
                    Add-Event $time $me '' $log.Doing 'act' $worker $false
                }
            }
        }
    }
}

function Read-CodexLines($log, $worker) {
    foreach ($line in Read-NewLines $log) {
        if ($line -notmatch '"type":"(turn_context|task_started|task_complete|turn_aborted|item_completed)"') { continue }
        try { $row = $json.DeserializeObject($line) } catch { continue }
        $p = $row['payload']
        $time = ConvertTo-Time $row['timestamp']
        $log.Last = $time
        if ($row['type'] -eq 'turn_context') { $worker.Role = "$($p['model']) $($p['effort'])"; continue }
        switch ($p['type']) {
            'task_started' { $worker.State = 'running'; $worker.Reported = $false }
            'task_complete' {
                $worker.State = 'done'; $worker.Reported = $true
                Add-Event $time $worker.Name 'orchestrator' $p['last_agent_message'] 'msg' $worker $false
            }
            'turn_aborted' { $worker.State = 'failed' }
            'item_completed' {
                $i = $p['item']
                if ($i['type'] -eq 'CommandExecution') { $log.Doing = Format-Text "Shell: $(@($i['command'])[-1])" }
                elseif ($i['type'] -eq 'FileChange') { $log.Doing = "Edit: $((@($i['changes'].Keys) | ForEach-Object { Split-Path $_ -Leaf }) -join ', ')" }
                elseif ($i['type'] -eq 'UserMessage' -and -not $worker.Task) {
                    $worker.Task = Format-Text ((@($i['content']) | ForEach-Object { $_['text'] }) -join ' ')
                    continue
                } else { continue }
                Add-Event $time $worker.Name '' $log.Doing $(if ($i['status'] -eq 'failed') { 'bad' } else { 'act' }) $worker $false
            }
        }
    }
}

function Read-GeminiLines($log, $worker) {
    foreach ($line in Read-NewLines $log) {
        try { $row = $json.DeserializeObject($line) } catch { continue }
        if (-not $row['created_at']) { continue }
        $time = ConvertTo-Time $row['created_at']
        $log.Last = $time
        $log.Error = $row['status'] -eq 'ERROR'
        if ($row['model']) { $worker.Role = $row['model'] }
        if ($row['type'] -eq 'USER_INPUT') {
            $worker.State = 'running'; $worker.Reported = $false
            if (-not $worker.Task) { $worker.Task = Format-Text ($row['content'] -replace '</?USER_REQUEST>' -replace '^\s*/plan\b') }
        } elseif ($log.Error) {
            Add-Event $time $worker.Name '' $row['error'] 'bad' $worker $false
        } elseif ($row['type'] -eq 'PLANNER_RESPONSE' -and $row['tool_calls']) {
            foreach ($c in $row['tool_calls']) {
                $detail = foreach ($k in 'Path', 'CommandLine', 'toolSummary') { if ($c['args'][$k]) { ([string]$c['args'][$k]).Trim('"'); break } }
                if ($c['args']['Path']) { $detail = Split-Path $detail -Leaf }
                $log.Doing = Format-Text "$($c['name']): $detail"
                Add-Event $time $worker.Name '' $log.Doing 'act' $worker $false
            }
        } elseif ($row['type'] -eq 'PLANNER_RESPONSE' -and $row['content']) {
            # The log has the time when the answer began; the file was last written when it ended.
            $log.Last = (Get-Item -LiteralPath $log.Path).LastWriteTimeUtc
            $worker.State = 'done'; $worker.Reported = $true
            Add-Event $log.Last $worker.Name 'orchestrator' $row['content'] 'msg' $worker $false
        }
    }
    # agy writes no line when it gives up or is stopped, only the error before it.
    if ($log.Error -and $worker.State -eq 'running' -and ([datetime]::UtcNow - $log.Last).TotalMinutes -gt 5) {
        $worker.State = 'failed'
        Add-Event $log.Last $worker.Name 'orchestrator' 'ended after an error, no answer' 'bad' $worker $false
    }
}

function New-Reader($path) { @{ Path = $path; Pos = [long]0; Calls = @{}; Last = $null; Doing = ''; Idle = $false; Error = $false } }

function Find-Session {
    $files = Get-ChildItem -LiteralPath $ClaudeRoot -Directory | Where-Object Name -like "*$Project*" |
        ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter "$Session*.jsonl" -File }
    # While agents work, the main log can be quiet, so the agents' files count too.
    $files | Sort-Object {
        $sub = Join-Path ($_.FullName -replace '\.jsonl$', '') 'subagents'
        $times = @($_.LastWriteTimeUtc)
        if (Test-Path -LiteralPath $sub) { $times += @(Get-ChildItem -LiteralPath $sub -Recurse -Filter *.jsonl | ForEach-Object LastWriteTimeUtc) }
        ($times | Measure-Object -Maximum).Maximum
    } -Descending | Select-Object -First 1
}

function Find-NewWorkers {
    $now = if ($Session) { $script:mainFile.LastWriteTimeUtc } else { [datetime]::UtcNow }
    $since = $now.AddMinutes(-$Keep)
    $found = @()
    if (Test-Path -LiteralPath $script:subDir) {
        $found += Get-ChildItem -LiteralPath $script:subDir -Recurse -Filter agent-*.jsonl -File | ForEach-Object { @{ File = $_; Kind = 'claude' } }
    }
    # ponytail: Codex and Gemini logs do not name the Claude session that started them. A run belongs to this session
    # when one of its shell calls named the tool at most 2 minutes earlier. -AllRuns shows the others too.
    if (Test-Path -LiteralPath $CodexRoot) {
        $found += Get-ChildItem -LiteralPath $CodexRoot -Recurse -Filter *.jsonl -File |
            Where-Object { $_.LastWriteTimeUtc -le $now.AddMinutes($Keep) } | ForEach-Object { @{ File = $_; Kind = 'codex' } }
    }
    if (Test-Path -LiteralPath $GeminiRoot) {
        $found += Get-ChildItem -Path "$GeminiRoot\*\.system_generated\logs\transcript.jsonl" -File |
            Where-Object { $_.LastWriteTimeUtc -le $now.AddMinutes($Keep) } | ForEach-Object { @{ File = $_; Kind = 'gemini' } }
    }
    $new = @($found | Where-Object { $_.File.LastWriteTimeUtc -ge $since -and -not $script:workers.Contains($_.File.FullName) } |
        ForEach-Object {
            $path = $_.File.FullName
            if (-not $script:firstTimes[$path]) { $script:firstTimes[$path] = Get-FirstTime $path }
            $_.Start = $script:firstTimes[$path]; $_
        } | Where-Object {
            $start = $_.Start; $kind = $_.Kind
            $kind -eq 'claude' -or $AllRuns -or @($script:launches | Where-Object { $_.Kind -eq $kind -and ($start - $_.Time).TotalSeconds -ge -1 -and ($start - $_.Time).TotalSeconds -le 120 }).Count   # Gemini logs whole seconds
        } | Sort-Object { $_.Start })
    foreach ($f in $new) {
        $script:counts[$f.Kind]++
        $w = @{ Name = "$($f.Kind)-$($script:counts[$f.Kind])"; Kind = $f.Kind; Id = $f.File.BaseName -replace '^agent-', ''
            Role = $f.Kind; Task = ''; State = 'running'; Start = $f.Start; Pulse = $null; ToolUseId = $null
            MetaPath = $f.File.FullName -replace '\.jsonl$', '.meta.json'; Log = New-Reader $f.File.FullName
            Reported = $false; Resumed = $false; Announced = $false }
        $script:workers[$f.File.FullName] = $w
    }
}

function Update-Worker($w) {
    if ($w.Kind -eq 'claude' -and $w.State -eq 'running' -and (Test-Path -LiteralPath $w.MetaPath)) {
        try { $meta = $json.DeserializeObject([IO.File]::ReadAllText($w.MetaPath)) } catch { $meta = $null }   # half written
        if ($meta) {
            $w.Role = [string]$meta['agentType']; $w.Task = Format-Text $meta['description']; $w.ToolUseId = $meta['toolUseId']
            if ($meta['finished'] -and -not $w.Resumed) { $w.State = 'done' }
        }
    }
    switch ($w.Kind) { 'claude' { Read-ClaudeLines $w.Log $w } 'codex' { Read-CodexLines $w.Log $w } 'gemini' { Read-GeminiLines $w.Log $w } }
    if (-not $w.Announced) {
        $w.Announced = $true
        Add-Event $w.Start.AddMilliseconds(-1) 'orchestrator' $w.Name $(if ($w.Task) { $w.Task } else { 'started' }) 'msg' $w $true
    }
    if ($w.ToolUseId -and $script:notices[$w.ToolUseId] -in 'failed', 'killed' -and $w.State -ne 'failed') {
        $w.State = 'failed'
        Add-Event $w.Log.Last $w.Name 'orchestrator' "ended: $($script:notices[$w.ToolUseId])" 'bad' $w $false
    }
    if ($w.State -eq 'done' -and -not $w.Reported) {
        $w.Reported = $true
        Add-Event $w.Log.Last $w.Name 'orchestrator' 'finished' 'msg' $w $false
    }
}

function Get-State($w) {
    if ($w.State -eq 'running' -and $w.Log.Last -and ([datetime]::UtcNow - $w.Log.Last).TotalMinutes -gt 10) { return 'quiet' }
    $w.State
}

function Update-Slots {
    $all = @($script:workers.Values)
    $order = @($all | Where-Object { (Get-State $_) -eq 'running' } | Sort-Object { $_.Start }) +
             @($all | Where-Object { (Get-State $_) -ne 'running' } | Sort-Object { $_.Log.Last } -Descending)
    foreach ($w in $order) {
        if (@($script:slots | Where-Object { $_ -and $_.Name -eq $w.Name }).Count) { continue }
        $free = -1
        for ($i = 0; $i -lt 6; $i++) { if (-not $script:slots[$i]) { $free = $i; break } }
        # Only a working agent may push out one that is done, so the others keep their place.
        if ($free -lt 0 -and (Get-State $w) -eq 'running') {
            $old = 0..5 | Where-Object { (Get-State $script:slots[$_]) -ne 'running' } | Sort-Object { $script:slots[$_].Log.Last } | Select-Object -First 1
            if ($null -ne $old) { $free = $old }
        }
        if ($free -ge 0) { $script:slots[$free] = $w }
    }
}

function Update-All {
    Find-NewWorkers
    Read-ClaudeLines $script:main $null
    foreach ($w in @($script:workers.Values)) { Update-Worker $w }
    if ($script:batch.Count) {
        $script:bus = @(@($script:bus) + @($script:batch) | Sort-Object Time | Select-Object -Last 300)
        $script:batch.Clear()
    }
    Update-Slots
    $script:loaded = $true
}

function Open-Session($file) {
    $script:workers = [ordered]@{}   # path -> worker
    $script:bus = @(); $script:batch = New-Object Collections.ArrayList; $script:sent = 0
    $script:slots = @($null) * 6; $script:counts = @{ claude = 0; codex = 0; gemini = 0 }
    $script:notices = @{}; $script:launches = New-Object Collections.ArrayList; $script:loaded = $false
    $script:mainFile = $file
    $script:main = New-Reader $file.FullName
    $script:subDir = Join-Path ($file.FullName -replace '\.jsonl$', '') 'subagents'
    $script:projectName = (($file.Directory.Name -split '-') | Select-Object -Last 2) -join '-'
    Update-All
    Update-All   # Codex and Gemini runs are matched against the shell calls that the first pass read
}

function Switch-Session {
    $last = @($script:main.Last) + @($script:workers.Values | ForEach-Object { $_.Log.Last }) | Where-Object { $_ } | Sort-Object | Select-Object -Last 1
    if ($last -and ([datetime]::UtcNow - $last).TotalSeconds -lt 60) { return }
    $newest = Find-Session
    if ($newest.FullName -ne $script:mainFile.FullName) { Open-Session $newest }
}

# ---------- drawing ----------
function Set-Text($x, $y, [string]$s, $color, $max) { $script:canvas.Put($x, $y, $s, $color, $max) }

function Show-Box($x, $y, $w, $icon, $title, $color, $rows) {
    $line = [string]$G.H
    Set-Text $x $y ($G.TL + $line * ($w - 2) + $G.TR) $color $w
    Set-Text ($x + 2) $y " $icon $title " $color ($w - 4)
    for ($i = 1; $i -le 3; $i++) {
        Set-Text $x ($y + $i) ($G.V + ' ' * ($w - 2) + $G.V) $color $w
        if ($rows[$i - 1]) { Set-Text ($x + 2) ($y + $i) $rows[$i - 1].Text $rows[$i - 1].Color ($w - 4) }
    }
    Set-Text $x ($y + 4) ($G.BL + $line * ($w - 2) + $G.BR) $color $w
}

function Format-Age($span) {
    if ($span.TotalHours -ge 1) { '{0}h{1:00}m' -f [math]::Floor($span.TotalHours), $span.Minutes } else { '{0}m{1:00}s' -f $span.Minutes, $span.Seconds }
}

function Show-Link($x1, $y1, $x2, $y2, $worker) {
    $n = [math]::Max([math]::Abs($x2 - $x1), [math]::Abs($y2 - $y1))
    if ($n -lt 1) { return }
    $at = -1
    if ($worker.Pulse) {
        $f = ([datetime]::UtcNow - $worker.Pulse.At).TotalSeconds / 1.5
        if ($f -gt 1) { $worker.Pulse = $null } else { $at = [math]::Round($n * $(if ($worker.Pulse.Out) { $f } else { 1 - $f })) }
    }
    for ($i = 0; $i -le $n; $i++) {
        $x = [int][math]::Round($x1 + ($x2 - $x1) * $i / $n); $y = [int][math]::Round($y1 + ($y2 - $y1) * $i / $n)
        if ($i -eq $at) { Set-Text $x $y $G.Dot $(if ($worker.Pulse.Out) { $Cyan } else { $Bright[$worker.Kind] }) 1 }
        elseif ($i % 2 -eq 0) { Set-Text $x $y $G.Path $Dim 1 }
    }
}

function Get-NameColor($name) {
    $kind = $name -replace '-\d+$', ''
    if ($name -eq 'orchestrator') { $Cyan } elseif ($Bright[$kind]) { $Bright[$kind] } else { $White }
}

function Update-Frame($width, $height, $tick) {
    $script:canvas = New-Object ObsCanvas $width, $height
    if ($width -lt 70 -or $height -lt 26) { Set-Text 0 0 'Make the window at least 71 x 26.' $White $width; return }

    $bw = [math]::Min(38, [math]::Floor(($width - 12) / 3))
    $gap = [math]::Min(4, [math]::Floor(($height - 24) / 2) + 1)
    $midY = 5 + $gap; $lowY = $midY + 5 + $gap
    $cx = [math]::Floor($width / 2); $hubX = $cx - [math]::Floor($bw / 2)
    $sideX = [math]::Floor($width / 5)
    $leftX = [math]::Max(1, $sideX - [math]::Floor($bw / 4)); $rightX = $width - $leftX - $bw
    $places = @(@($leftX, 0), @($rightX, 0), @(($width - $bw - 1), $midY), @($rightX, $lowY), @($leftX, $lowY), @(1, $midY))

    for ($i = 0; $i -lt 6; $i++) {
        $w = $script:slots[$i]
        if (-not $w) { continue }
        $x, $y = $places[$i]
        $middle = $x + [math]::Floor($bw / 2)
        switch ($i) {
            { $_ -in 0, 1 } { Show-Link $(if ($i) { $cx + 6 } else { $cx - 6 }) ($midY - 1) $middle 5 $w }
            { $_ -in 3, 4 } { Show-Link $(if ($i -eq 3) { $cx + 6 } else { $cx - 6 }) ($midY + 5) $middle ($lowY - 1) $w }
            2 { Show-Link ($hubX + $bw) ($midY + 2) ($x - 1) ($midY + 2) $w }
            5 { Show-Link ($hubX - 1) ($midY + 2) ($x + $bw) ($midY + 2) $w }
        }
        $state = Get-State $w
        $end = if ($state -eq 'running') { [datetime]::UtcNow } elseif ($w.Log.Last) { $w.Log.Last } else { $w.Start }
        $mark, $color = switch ($state) {
            'running' { $Spin[$tick % $Spin.Count], $Bright[$w.Kind] }
            'done' { $G.Ok, $Green }
            'failed' { $G.Bad, $Red }
            'quiet' { $G.Pause, $Dim }
        }
        $tone = switch ($state) { 'running' { $Bright[$w.Kind] } 'failed' { $Red } default { $Dark[$w.Kind] } }
        $status = "$mark $(Format-Age ($end - $w.Start))"
        $doing = switch ($state) { 'done' { 'done' } 'failed' { 'failed' } 'quiet' { 'no activity for 10+ min' } default { if ($w.Log.Doing) { $w.Log.Doing } else { 'thinking' } } }
        Show-Box $x $y $bw $G.Star $w.Name $tone @(
            $null, @{ Text = $w.Task; Color = $White }, @{ Text = $doing; Color = $color })
        Set-Text ($x + 2) ($y + 1) $w.Role $tone ($bw - 5 - $status.Length)
        Set-Text ($x + $bw - 2 - $status.Length) ($y + 1) $status $color $status.Length
    }

    $running = @($script:workers.Values | Where-Object { (Get-State $_) -eq 'running' }).Count
    $hubDoing = if ($running -and $script:main.Idle) { 'waiting for agents' } elseif ($script:main.Idle) { 'idle, waiting for you' } elseif ($script:main.Doing) { $script:main.Doing } else { 'thinking' }
    Show-Box $hubX $midY $bw $G.Hub 'orchestrator' $Cyan @(
        @{ Text = "$running working, $($script:workers.Count) agents"; Color = $White }, @{ Text = $script:projectName; Color = $Grey }, @{ Text = $hubDoing; Color = $Cyan })

    $busY = $lowY + 5
    Set-Text 0 $busY ([string]$G.H * $width) $Dim $width
    Set-Text 2 $busY ' message bus ' $Grey 20
    $room = $height - $busY - 3
    $rows = @($script:bus | Select-Object -Last $room)
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $e = $rows[$i]; $y = $busY + 1 + $i
        Set-Text 1 $y $e.Time.ToLocalTime().ToString('HH:mm:ss') $Dim 8
        Set-Text 11 $y $e.From.PadLeft(12) (Get-NameColor $e.From) 12
        if ($e.To) {
            Set-Text 24 $y $G.To $Dim 1
            Set-Text 26 $y $e.To (Get-NameColor $e.To) 12
        }
        Set-Text 40 $y $e.Text $(switch ($e.Kind) { 'msg' { $White } 'bad' { $Red } default { $Dim } }) ($width - 41)
    }

    $tones = @{ dim = $Grey; good = $Green; low = $Yellow; out = $Red; claude = $Bright.claude; codex = $Bright.codex; gemini = $Bright.gemini }
    $parts = @(Get-QuotaLine $script:quotas $true)
    if ((($parts | ForEach-Object { $_.Text }) -join '').Length -gt $width - 2) { $parts = @(Get-QuotaLine $script:quotas $false) }
    $x = 1
    foreach ($p in $parts) { Set-Text $x ($height - 2) $p.Text $tones[$p.Tone] ($width - $x); $x += $p.Text.Length }

    $hidden = $running - @($script:slots | Where-Object { $_ -and (Get-State $_) -eq 'running' }).Count
    $status = " $($G.Dot) $running working   $($script:sent) messages"
    if ($hidden -gt 0) { $status += "   $hidden more working, not shown" }
    Set-Text 0 ($height - 1) $status $White $width
    Set-Text ($width - 8) ($height - 1) 'q quits' $Dim 8
}

# ---------- run ----------
$first = Find-Session
if (-not $first) { throw "No Claude Code session found for project '*$Project*' and session '$Session*' in $ClaudeRoot." }
$script:quotas = @(Get-Quotas $CodexRoot)
Open-Session $first

if ($Once) {
    Update-Frame $Width $Height 0
    for ($y = 0; $y -lt $Height; $y++) { $script:canvas.Plain($y) }
    return
}

$oldEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
[Console]::Write("$Esc[?1049h$Esc[?25l$Esc[2J")
try {
    $shown = @{}; $tick = 0; $size = ''; $read = [datetime]::UtcNow; $slow = $asked = [datetime]::MinValue
    while ($true) {
        if ([Console]::KeyAvailable -and [Console]::ReadKey($true).KeyChar -eq 'q') { break }
        if (([datetime]::UtcNow - $read).TotalSeconds -ge 1) { Update-All; $read = [datetime]::UtcNow }
        if (([datetime]::UtcNow - $asked).TotalMinutes -ge 10) { Start-GeminiQuota; $asked = [datetime]::UtcNow }
        if (([datetime]::UtcNow - $slow).TotalSeconds -ge 15) {
            $script:quotas = @(Get-Quotas $CodexRoot)
            if (-not $Session) { Switch-Session }
            $slow = [datetime]::UtcNow
        }
        $w = [Console]::WindowWidth - 1; $h = [Console]::WindowHeight
        if ("$w $h" -ne $size) { $size = "$w $h"; $shown = @{}; [Console]::Write("$Esc[0m$Esc[2J") }
        Update-Frame $w $h $tick
        $out = New-Object Text.StringBuilder
        for ($y = 0; $y -lt $h; $y++) {
            $text = $script:canvas.Ansi($y)
            if ($shown[$y] -ne $text) { $shown[$y] = $text; [void]$out.Append("$Esc[$($y + 1);1H$text") }
        }
        [Console]::Write($out.ToString())
        $tick++
        # Fast frames only while a message travels, to keep CPU use low.
        Start-Sleep -Milliseconds $(if (@($script:slots | Where-Object { $_ -and $_.Pulse }).Count) { 100 } else { 500 })
    }
} finally {
    [Console]::Write("$Esc[0m$Esc[?25h$Esc[?1049l")
    [Console]::OutputEncoding = $oldEncoding
}
