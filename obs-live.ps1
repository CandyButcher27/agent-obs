#requires -Version 5.1 -PSEdition Desktop
# obs-live.ps1 [-Project name] [-Session id] [-Follow id] [-Linger 5] [-Keep 30] [-AllRuns] [-Once]      r refreshes, q quits
# Live map of one Claude Code session: every agent with its own log around the orchestrator, usage limits and a clock.
# Reads the logs that Claude Code, Codex and Gemini (agy) already write, and asks `agy usage` for the Gemini limit.
# Without -Session it moves to the newest session once the shown one has been silent for a minute.
param(
    [string]$Project = '',
    [string]$Session = '',
    [string]$Follow = '',                        # id of a session that is just starting; obs-start.ps1 uses it
    [ValidateRange(1, 100000)][int]$Keep = 30,   # minutes to look back for agents
    [switch]$AllRuns,                            # also Codex and Gemini runs that this session did not start
    [switch]$Refreshed,                          # set by the r key: tells the waiting first process to start the next one
    [switch]$Once,                               # print one plain frame and stop
    [ValidateRange(70, 400)][int]$Width = 120,   # -Once only; the live view uses the window size
    [int]$Linger = 5,           # seconds that a finished agent stays on the screen
    [ValidateRange(12, 200)][int]$Height = 36,
    [string]$ClaudeRoot = "$HOME\.claude\projects",
    [string]$CodexRoot = "$HOME\.codex\sessions",
    [string]$GeminiRoot = "$HOME\.gemini\antigravity-cli\brain"
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
# The screen is redrawn several times a second. These loops cost a full CPU core in plain PowerShell.
if (-not ('ObsScreen' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
public class ObsScreen {
    readonly int w, h; readonly char[] cells; readonly int[] colors;
    public ObsScreen(int width, int height) {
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
            if (colors[i] != last) { last = colors[i]; int bg = last >> 8;
                sb.Append("\u001b[38;5;").Append(last & 255).Append(bg > 0 ? ";48;5;" + bg + "m" : ";49m"); }
            sb.Append(cells[i]);
        }
        return sb.ToString();
    }
}
public static class ObsTime {
    // The seconds in which a log got a message. Reads the whole file, unlike Read-NewLines.
    public static void Read(Stream log, SortedSet<long> seconds, HashSet<long> prompts) {
        const string key = "\"timestamp\":\"";
        using (var r = new StreamReader(log)) {
            string line; DateTimeOffset t;
            while ((line = r.ReadLine()) != null) {
                if (line.IndexOf("\"type\":\"user\"", StringComparison.Ordinal) < 0 && line.IndexOf("\"type\":\"assistant\"", StringComparison.Ordinal) < 0) continue;
                int at = line.IndexOf(key, StringComparison.Ordinal);
                if (at < 0) continue;
                at += key.Length;
                int end = line.IndexOf('"', at);
                if (end > 0 && DateTimeOffset.TryParse(line.Substring(at, end - at), System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.AssumeUniversal, out t))
                    Add(t.UtcDateTime, line, seconds, prompts);
            }
        }
    }
    public static void Add(DateTime time, string line, SortedSet<long> seconds, HashSet<long> prompts) {
        long s = time.Ticks / TimeSpan.TicksPerSecond;
        if (seconds.Add(s) && !line.Contains("\"type\":\"assistant\"") && line.Contains("\"type\":\"user\"")
            && !line.Contains("\"type\":\"tool_result\"") && !line.Contains("[Request interrupted")) prompts.Add(s);
    }
    public static long Worked(SortedSet<long> seconds, HashSet<long> prompts, long maxGap, bool working) {
        long sum = 0, last = long.MinValue / 2;
        foreach (long s in seconds) { if (s - last <= maxGap && !prompts.Contains(s)) sum += s - last; last = s; }
        long gap = DateTime.UtcNow.Ticks / TimeSpan.TicksPerSecond - last;
        if (working && gap > 0 && gap <= maxGap) sum += gap;
        return sum;
    }
}
// Windows Terminal cannot drag the line between two panes (microsoft/terminal#992). A drag on the last row of the live view
// presses its resize keys instead, Alt+Shift+Up and Down. Each press moves the line 5% of the tab.
public static class ObsInput {
    [StructLayout(LayoutKind.Explicit, Size = 20)] struct Record {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(4)] public int KeyDown; [FieldOffset(14)] public char Char;
        [FieldOffset(4)] public short Column; [FieldOffset(6)] public short Row; [FieldOffset(8)] public uint Buttons; [FieldOffset(16)] public uint Flags;
    }
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr h, out uint mode);
    [DllImport("kernel32.dll")] static extern bool SetConsoleMode(IntPtr h, uint mode);
    [DllImport("kernel32.dll")] static extern bool GetNumberOfConsoleInputEvents(IntPtr h, out uint n);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "ReadConsoleInputW")] static extern bool ReadConsoleInput(IntPtr h, out Record r, uint size, out uint n);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out Rect r);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point p);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);

    public static int Right;   // width of the drawn line; the last row ends with "[r refresh]  [q quit]"
    static IntPtr input, window; static uint oldMode; static bool dragging; static int from, moved;

    public static void Start(bool mouse) {
        input = GetStdHandle(-10);
        if (!GetConsoleMode(input, out oldMode)) throw new InvalidOperationException("The live view needs a terminal.");
        if (mouse) SetConsoleMode(input, (oldMode | 0x90) & ~0x40u);   // mouse input on, text selection by mouse off
    }
    public static void Stop() { SetConsoleMode(input, oldMode); }

    static void Press(byte arrow, bool shift) {
        keybd_event(0x12, 0, 0, UIntPtr.Zero); if (shift) keybd_event(0x10, 0, 0, UIntPtr.Zero);
        keybd_event(arrow, 0, 1, UIntPtr.Zero); keybd_event(arrow, 0, 3, UIntPtr.Zero);
        if (shift) keybd_event(0x10, 0, 2, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
    }

    static bool InTerminal() {
        window = GetForegroundWindow();
        var name = new StringBuilder(64); GetClassName(window, name, 64);
        return name.ToString() == "CASCADIA_HOSTING_WINDOW_CLASS";
    }

    // Waits, but returns early to redraw after a step of a drag. Returns q or r when that key was pressed or clicked.
    public static char Wait(int ms) {
        var clock = System.Diagnostics.Stopwatch.StartNew(); Point p; Rect r; uint n;
        do {
            while (GetNumberOfConsoleInputEvents(input, out n) && n > 0) {
                Record e;
                if (!ReadConsoleInput(input, out e, 1, out n)) break;
                if (e.Type == 1 && e.KeyDown != 0 && (e.Char == 'q' || e.Char == 'Q' || e.Char == 'r' || e.Char == 'R')) return char.ToLower(e.Char);
                if (e.Type != 2 || dragging || e.Flags != 0 || (e.Buttons & 1) == 0 || e.Row < Console.WindowTop + Console.WindowHeight - 1) continue;
                int left = Right - e.Column;
                char button = left > 0 && left <= 8 ? 'q' : left > 10 && left <= 21 ? 'r' : ' ';
                if (button != ' ') {
                    for (int i = 0; i < 50 && (GetAsyncKeyState(1) < 0 || GetAsyncKeyState(2) < 0); i++) System.Threading.Thread.Sleep(20);
                    if (button == 'r' && InTerminal()) Press(0x28, false);   // the click moved the keyboard here: back to Claude
                    return button;
                }
                if (!InTerminal() || !GetCursorPos(out p)) continue;
                dragging = true; from = p.Y; moved = 0;
            }
            if (dragging) {
                if (GetForegroundWindow() != window) dragging = false;   // never press keys in another program
                else if (GetAsyncKeyState(1) >= 0 && GetAsyncKeyState(2) >= 0) {   // 2: swapped mouse buttons
                    dragging = false;
                    Press(0x28, false);   // Alt+Down: back to Claude, or the next "q" typed there would end the live view
                } else if (GetCursorPos(out p) && GetWindowRect(window, out r)) {
                    int height = r.Bottom - r.Top, y = Math.Min(p.Y, r.Bottom - (int)(height * 0.15));   // leaves room for Claude
                    int want = (int)Math.Round((y - from) / (height * 0.047));   // 5% of the window without its title bar
                    if (want > moved) { moved++; Press(0x28, true); System.Threading.Thread.Sleep(40); return ' '; }
                    if (want < moved && Console.WindowHeight >= 14) { moved--; Press(0x26, true); System.Threading.Thread.Sleep(40); return ' '; }
                }
            }
            System.Threading.Thread.Sleep(20);
        } while (clock.ElapsedMilliseconds < ms);
        return ' ';
    }
}
'@
}
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue
$json.RecursionLimit = 1000
. "$PSScriptRoot\quota.ps1"

$Esc = [string][char]27
$Cyan = 117; $Dim = 240; $Grey = 247; $Green = 114; $Yellow = 221; $Blue = 75; $Red = 203; $White = 255
$Added = 157 + 256 * 22; $Removed = 217 + 256 * 52   # text color + 256 * background color
# One color per kind of agent: bright while it works, darker afterwards.
$Bright = @{ claude = 216; codex = 114; gemini = 141 }
$Dark = @{ claude = 137; codex = 65; gemini = 97 }
# Symbols by code point, so that Windows PowerShell reads this file correctly without a BOM.
$G = @{ H = [char]0x2500; V = [char]0x2502; TL = [char]0x250C; TR = [char]0x2510; BL = [char]0x2514; BR = [char]0x2518
    Dot = [char]0x25CF; Path = [char]0x00B7; Star = [char]0x2731; Hub = [char]0x25C6; Ok = [char]0x2713; Bad = [char]0x2717
    Pause = [char]0x25CB
    Out = [char]0x2514; Down = [char]0x2193; Prompt = [char]0x276F }
# Double lines: a background command, not an agent.
$Double = @{ H = [char]0x2550; V = [char]0x2551; TL = [char]0x2554; TR = [char]0x2557; BL = [char]0x255A; BR = [char]0x255D }
# Thick lines: an MCP server or connector.
$Thick = @{ H = [char]0x2501; V = [char]0x2503; TL = [char]0x250F; TR = [char]0x2513; BL = [char]0x2517; BR = [char]0x251B; Icon = [char]0x21C4 }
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
            if ($line.Contains('"type":"attachment"')) { continue }   # can carry a time from before the agent began
            $m = $rxTime.Match($line)
            if ($m.Success) { return ConvertTo-Time $m.Groups[1].Value }
        }
    } finally { $r.Dispose() }
    (Get-Item -LiteralPath $path).CreationTimeUtc
}

$script:firstTimes = @{}
$script:room = 6   # how many agents fit on the screen; Update-Frame sets it

# A message between the orchestrator and an agent sends a dot along the agent's link.
function Send-Pulse($worker, $outward) {
    if ($worker -and $script:loaded) { $worker.Pulse = @{ At = [datetime]::UtcNow; Out = $outward } }
}

function Add-Log($log, $tone, $text) {
    $text = [string]$text
    if ($text.Length -gt 400) { $text = $text.Substring(0, 400) }
    $text = $text -replace '\t', '  ' -replace '\p{C}', ''
    [void]$log.Lines.Add(@{ Tone = $tone; Text = $text })
    if ($log.Lines.Count -gt 200) { $log.Lines.RemoveRange(0, 50) }
}

function Add-Call($log, $name, $detail) {
    $log.CallCount++
    $log.Doing = Format-Text $(if ($detail) { "${name}: $detail" } else { $name })
    Add-Log $log 'call' $(if ($detail) { "$name($(Format-Text $detail))" } else { $name })
}

# Shell output: its last line says how it went. Other tools: how much came back.
function Add-Output($log, $tool, $text, $bad) {
    $lines = @(([string]$text).Split("`n") | Where-Object { $_.Trim() })
    if ($bad) { $lines | Select-Object -First 2 | ForEach-Object { Add-Log $log 'bad' $_ } }
    elseif (-not $lines) { Add-Log $log 'out' 'done' }
    elseif ($tool -in 'Bash', 'PowerShell', 'Shell' -or $lines.Count -eq 1) { Add-Log $log 'out' $lines[-1].Trim() }
    else { Add-Log $log 'out' "$($lines.Count) lines" }
}

function Add-Diff($log, $lines) {
    $log.Added += @($lines | Where-Object { $_[0] -eq '+' }).Count
    $log.Removed += @($lines | Where-Object { $_[0] -eq '-' }).Count
    foreach ($l in $lines | Select-Object -First 12) { Add-Log $log $(if ($l[0] -eq '+') { 'add' } else { 'del' }) ($l.Substring(0, 1) + ' ' + $l.Substring(1)) }
    if (@($lines).Count -gt 12) { Add-Log $log 'out' "$(@($lines).Count - 12) more changed lines" }
}

# The changed lines between two texts: what is left after the equal start and the equal end.
function Get-Diff([string]$old, [string]$new) {
    $a = @($old -split '\r?\n'); $b = @($new -split '\r?\n')
    $i = 0
    while ($i -lt $a.Count -and $i -lt $b.Count -and $a[$i] -ceq $b[$i]) { $i++ }
    $j = 0
    while ($j -lt $a.Count - $i -and $j -lt $b.Count - $i -and $a[$a.Count - 1 - $j] -ceq $b[$b.Count - 1 - $j]) { $j++ }
    for ($k = $i; $k -lt $a.Count - $j; $k++) { "-$($a[$k])" }
    for ($k = $i; $k -lt $b.Count - $j; $k++) { "+$($b[$k])" }
}

function Get-CallDetail($in) {
    $detail = foreach ($k in 'description', 'command', 'file_path', 'pattern', 'query', 'url', 'skill') { if ($in[$k]) { $in[$k]; break } }
    if ($in['file_path']) { $detail = Split-Path $in['file_path'] -Leaf }
    $detail
}

function Find-Worker($id) { foreach ($w in $script:workers.Values) { if ($w.Id -eq $id -or $w.Name -eq $id) { return $w } } }

# "mcp__claude_ai_Gmail__search_threads" is server "Gmail", action "search threads".
function Split-McpName([string]$name) {
    if ($name -notmatch '^mcp__(.+?)__(.+)$') { return }
    $server = $Matches[1]; $action = $Matches[2] -replace '[_-]+', ' '
    $server = if ($server -eq 'claude-in-chrome') { 'Chrome' }
        elseif ($server -match '^([0-9a-f]{8})-[0-9a-f]{4}-') { $Matches[1] }   # some connectors have only an id
        else { $server -replace '^(claude_ai|plugin)_', '' -replace '_', ' ' }
    @{ Server = $server; Action = $action }
}

function Start-McpCall($id, $mcp, $time, $worker) {
    if (-not $script:servers.Contains($mcp.Server)) { $script:servers[$mcp.Server] = @{ Name = $mcp.Server; Calls = 0; Errors = 0; Open = @{}; Last = $null } }
    $server = $script:servers[$mcp.Server]
    $server.Calls++
    $server.Open[$id] = @{ Action = $mcp.Action; Start = $time; End = $null; State = 'running'; Worker = $worker }
}

function Stop-McpCall($server, $id, $time, $state) {
    $call = $server.Open[$id]
    if (-not $call) { return }
    $server.Open.Remove($id)
    $call.State = $state; $call.End = $time
    if ($state -eq 'failed') { $server.Errors++ }
    if (-not $server.Last -or $time -ge $server.Last.End) { $server.Last = $call }
}

function Set-TaskNotice($id) {
    $task = $script:tasks[$id]
    $notice = $script:notices[$id]
    if ($task.State -eq 'running' -and $notice.Status -in 'completed', 'failed', 'killed') {
        $task.State = @{ completed = 'done'; failed = 'failed'; killed = 'stopped' }[$notice.Status]
        $task.End = $notice.Time
    }
}

function Read-ClaudeLines($log, $worker) {
    foreach ($line in Read-NewLines $log) {
        if (-not $worker -and $line.Contains('<task-notification>') -and $rxTime.IsMatch($line)) {   # copies in api-request-blob rows have no time
            foreach ($m in $rxNotice.Matches($line)) {
                $id = $m.Groups[1].Value
                $script:notices[$id] = @{ Status = $m.Groups[2].Value; Time = ConvertTo-Time $rxTime.Match($line).Groups[1].Value }
                Set-TaskNotice $id
            }
        }
        $isAssistant = $line.Contains('"type":"assistant"')
        if (-not $isAssistant -and -not $line.Contains('"type":"user"')) { continue }
        if (-not $isAssistant -and $line.Contains('"type":"tool_result"')) {
            $time = ConvertTo-Time $rxTime.Match($line).Groups[1].Value
            $log.Last = $time
            [ObsTime]::Add($time, $line, $script:active, $script:prompts)
            $id = $rxResult.Match($line).Groups[1].Value
            $call = $log.Calls[$id]
            if (-not $call) { continue }
            $log.Calls.Remove($id)
            if (-not $worker -and $call['name'] -in 'Bash', 'PowerShell' -and $line.Contains('"backgroundTaskId"')) {
                try { $result = $json.DeserializeObject($line)['toolUseResult'] } catch { continue }
                if ($result -and $result['backgroundTaskId']) {
                    $name = Format-Text $call['input']['description']
                    if (-not $name) { $name = Format-Text $call['input']['command'] }
                    $script:tasks[$id] = @{ Id = $result['backgroundTaskId']; Path = $result['backgroundOutputPath']
                        Name = $name; Start = $call['start']; Result = $time
                        State = 'running'; End = $null; ReadAt = [datetime]::MinValue }
                    Set-TaskNotice $id
                }
            }
            $bad = $line.Contains('"is_error":true')
            $mcp = Split-McpName $call['name']
            if ($mcp) { Stop-McpCall $script:servers[$mcp.Server] $id $time $(if ($bad) { 'failed' } else { 'done' }) }
            if (-not $bad -and $call['name'] -eq 'Edit') { Add-Diff $log @(Get-Diff $call['input']['old_string'] $call['input']['new_string']); continue }
            if (-not $bad -and $call['name'] -eq 'Write') {
                $n = @(([string]$call['input']['content']).TrimEnd() -split '\n').Count
                $log.Added += $n; Add-Log $log 'out' "wrote $n lines"; continue
            }
            if ($line.Length -gt 1MB) { Add-Log $log 'out' 'large result'; continue }   # mostly pictures
            try { $c = $json.DeserializeObject($line)['message']['content'][0]['content'] } catch { continue }
            Add-Output $log $call['name'] $(if ($c -is [string]) { $c } else { ($c | ForEach-Object { $_['text'] }) -join "`n" }) $bad
            continue
        }
        try { $row = $json.DeserializeObject($line) } catch { continue }
        if ($row['type'] -notin 'assistant', 'user' -or -not $row['timestamp']) { continue }
        $time = ConvertTo-Time $row['timestamp']
        $log.Last = $time
        [ObsTime]::Add($time, $line, $script:active, $script:prompts)
        $content = $row['message']['content']
        if ($row['type'] -eq 'user') {
            if ($worker -or $row['isMeta'] -or ($row['origin'] -and $row['origin']['kind'] -ne 'human')) { continue }
            $text = if ($content -is [string]) { $content } else { ($content | ForEach-Object { $_['text'] }) -join ' ' }
            if ($text -match '^\s*<') { continue }
            $log.Idle = $text.StartsWith('[Request interrupted')
            $script:cleared = $time
            if ($log.Idle) { $script:stopped = $time } else { $script:prompt = Format-Text $text }
            Send-Pulse $null $false
            continue
        }
        $log.Idle = $row['message']['stop_reason'] -eq 'end_turn'
        $use = $row['message']['usage']
        if ($use -and $log.LastReply -ne $row['message']['id']) { $log.LastReply = $row['message']['id']; $log.Tokens += $use['output_tokens'] }
        # What the model read for its last answer. Claude Code's own error messages have only zeros.
        $read = if ($use) { [long]$use['input_tokens'] + [long]$use['cache_read_input_tokens'] + [long]$use['cache_creation_input_tokens'] }
        if ($read) { $log.Context = $read }
        foreach ($b in $content) {
            if ($b['type'] -eq 'text' -and $b['text'].Trim()) { Add-Log $log 'say' (Format-Text $b['text']) }
            if ($b['type'] -ne 'tool_use') { continue }
            $in = $b['input']
            if (-not $worker -and $b['name'] -in 'Bash', 'PowerShell') { $b['start'] = $time }
            if ($b['name'] -ne 'SubagentHandback') {
                $log.Calls[$b['id']] = $b
                $mcp = Split-McpName $b['name']
                if ($mcp) { Start-McpCall $b['id'] $mcp $time $worker }
                Add-Call $log $(if ($mcp) { "$($mcp.Server): $($mcp.Action)" } else { $b['name'] }) (Get-CallDetail $in)
            }
            foreach ($k in @{ codex = '\bcodex\b|agents\.sh'; gemini = '\bagy\b|agents\.sh' }.GetEnumerator()) {
                if ($in['command'] -match $k.Value) { [void]$script:launches.Add(@{ Kind = $k.Key; Time = $time }) }
            }
            switch ($b['name']) {
                'TaskStop' {
                    if (-not $worker) {
                        foreach ($task in $script:tasks.Values) {
                            if ($task.Id -eq $in['task_id'] -and $task.State -eq 'running') {
                                $task.State = 'stopped'; $task.End = $time
                            }
                        }
                    }
                }
                'SendMessage' {
                    $to = Find-Worker $in['to']
                    Send-Pulse $(if ($worker) { $worker } else { $to }) (-not $worker)
                    if ($to -and $to.State -eq 'done') { $to.State = 'running'; $to.Resumed = $true }
                }
                'SubagentHandback' {
                    if ($worker) { $worker.State = 'done'; $worker.Resumed = $false; $worker.Reported = $true }
                    Send-Pulse $worker $false
                }
            }
        }
    }
}

function Read-CodexLines($log, $worker) {
    foreach ($line in Read-NewLines $log) {
        if ($line -notmatch '"type":"(turn_context|task_started|task_complete|turn_aborted|item_completed|token_count)"') { continue }
        try { $row = $json.DeserializeObject($line) } catch { continue }
        $p = $row['payload']
        $time = ConvertTo-Time $row['timestamp']
        $log.Last = $time
        if ($row['type'] -eq 'turn_context') { $worker.Role = "$($p['model']) $($p['effort'])"; continue }
        switch ($p['type']) {
            'task_started' { $worker.State = 'running'; $worker.Asked = $time; $worker.Reported = $false }
            'task_complete' {
                $worker.State = 'done'; $worker.Reported = $true
                Send-Pulse $worker $false
            }
            'token_count' {
                if ($p['info']) { $log.Tokens = $p['info']['total_token_usage']['output_tokens'] }
            }
            'turn_aborted' { $worker.State = 'failed' }
            'item_completed' {
                $i = $p['item']
                switch ($i['type']) {
                    'CommandExecution' {
                        Add-Call $log 'Shell' (@($i['command'])[-1])
                        Add-Output $log 'Shell' $i['aggregated_output'] ($i['status'] -eq 'failed')
                    }
                    'FileChange' {
                        Add-Call $log 'Edit' ((@($i['changes'].Keys) | ForEach-Object { Split-Path $_ -Leaf }) -join ', ')
                        foreach ($c in $i['changes'].Values) {
                            if ($c['unified_diff']) { Add-Diff $log @($c['unified_diff'] -split '\r?\n' | Where-Object { $_ -match '^[+-]' -and $_ -notmatch '^(\+\+\+|---) ' }) }
                            elseif ($c['content']) { $n = @($c['content'].TrimEnd() -split '\n').Count; $log.Added += $n; Add-Log $log 'out' "wrote $n lines" }
                        }
                    }
                    'AgentMessage' { Add-Log $log 'say' (Format-Text ((@($i['content']) | ForEach-Object { $_['text'] }) -join ' ')) }
                    'UserMessage' { if (-not $worker.Task) { $worker.Task = Format-Text ((@($i['content']) | ForEach-Object { $_['text'] }) -join ' ') } }
                }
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
        if ($row['model']) { $worker.Role = $row['model']; $log.Tokens += $row['output_tokens'] }
        if ($row['type'] -eq 'USER_INPUT') {
            $worker.State = 'running'; $worker.Asked = $time; $worker.Reported = $false
            if (-not $worker.Task) { $worker.Task = Format-Text ($row['content'] -replace '</?USER_REQUEST>' -replace '^\s*/plan\b') }
        } elseif ($row['status'] -eq 'ERROR') {
            Add-Log $log 'bad' $row['error']
        } elseif ($row['type'] -eq 'PLANNER_RESPONSE' -and $row['tool_calls']) {
            foreach ($c in $row['tool_calls']) {
                $detail = foreach ($k in 'Path', 'CommandLine', 'toolSummary') { if ($c['args'][$k]) { ([string]$c['args'][$k]).Trim('"'); break } }
                if ($c['args']['Path']) { $detail = Split-Path $detail -Leaf }
                Add-Call $log $c['name'] $detail
            }
        } elseif ($row['type'] -eq 'PLANNER_RESPONSE' -and $row['content']) {
            # The log has the time when the answer began; the file was last written when it ended.
            $log.Last = (Get-Item -LiteralPath $log.Path).LastWriteTimeUtc
            $worker.State = 'done'; $worker.Reported = $true
            Add-Log $log 'say' (Format-Text $row['content'])
            Send-Pulse $worker $false
        }
    }
}

function New-Reader($path) { @{ Path = $path; Pos = [long]0; Calls = @{}; Last = $null; Doing = ''; Idle = $false
    Lines = New-Object Collections.ArrayList; CallCount = 0; Tokens = 0; Context = 0; Added = 0; Removed = 0; LastReply = '' } }

function Find-Session {
    if ($Follow -and -not $script:mainFile) { return Get-ChildItem -Path "$ClaudeRoot\*\$Follow.jsonl" -File }
    $files = Get-ChildItem -LiteralPath $ClaudeRoot -Directory | Where-Object { $_.Name -like "*$Project*" -and (-not $Follow -or $_.FullName -eq $script:mainFile.DirectoryName) } |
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
            Role = $f.Kind; Task = ''; State = 'running'; Start = $f.Start; Asked = $f.Start; Pulse = $null; ToolUseId = $null
            MetaPath = $f.File.FullName -replace '\.jsonl$', '.meta.json'; Log = New-Reader $f.File.FullName
            Reported = $false; Resumed = $false; Announced = $false }
        $script:workers[$f.File.FullName] = $w
    }
}

# Codex and Gemini write no last line when they are stopped or out of quota. A run needs a process that is older than its prompt.
function Test-Process($w) {
    $name = if ($w.Kind -eq 'gemini') { 'agy' } else { 'codex' }
    foreach ($p in Get-Process $name -ErrorAction Ignore) {
        if (-not $AllRuns -and $p.Path -like '*\WindowsApps\*') { continue }   # the Codex desktop app
        if (-not $p.StartTime -or $p.StartTime.ToUniversalTime() -le $w.Asked.AddSeconds(10)) { return $true }
    }
    $false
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
    if ($w.Kind -ne 'claude' -and $w.State -eq 'running' -and ([datetime]::UtcNow - $w.Log.Last).TotalSeconds -gt 15 -and -not (Test-Process $w)) {
        $w.State = 'failed'
        Add-Log $w.Log 'bad' 'stopped without an answer'
    }
    if (-not $w.Announced) {
        $w.Announced = $true
        Send-Pulse $w $true
    }
    if ($w.ToolUseId -and $script:notices[$w.ToolUseId].Status -in 'failed', 'killed' -and $w.State -ne 'failed') {
        $w.State = 'failed'
    }
    if ($w.State -eq 'done' -and -not $w.Reported) {
        $w.Reported = $true
        Send-Pulse $w $false
    }
}

function Get-State($w) {
    if ($w.State -eq 'running' -and $w.Log.Last -and ([datetime]::UtcNow - $w.Log.Last).TotalMinutes -gt 10) { return 'quiet' }
    # A stopped agent may write nothing about it. One that still works writes again and comes back.
    if ($w.State -eq 'running' -and $w.Log.Last -lt $script:stopped -and ([datetime]::UtcNow - $script:stopped).TotalSeconds -gt 60) { return 'quiet' }
    $w.State
}

# An agent leaves the screen a few seconds after it is done. A failed or silent one stays until your next message or a stop.
function Get-Visible {
    $limit = [datetime]::UtcNow.AddSeconds(-$Linger)
    $script:workers.Values | Where-Object {
        $state = Get-State $_
        $state -eq 'running' -or -not $_.Log.Last -or ($_.Log.Last -ge $script:cleared -and ($state -ne 'done' -or $_.Log.Last -ge $limit))
    }
}

function Update-Slots {
    $all = @(Get-Visible)
    $order = @($all | Where-Object { (Get-State $_) -eq 'running' } | Sort-Object { $_.Start }) +
             @($all | Where-Object { (Get-State $_) -ne 'running' } | Sort-Object { $_.Log.Last } -Descending)
    $fit = @($order | Select-Object -First $script:room | ForEach-Object { $_.Name })
    # Agents already on the screen keep their order.
    $old = @($script:slots | Where-Object { $_.Name -in $fit })
    $names = @($old | ForEach-Object { $_.Name })
    $script:slots = $old + @($order | Where-Object { $_.Name -in $fit -and $_.Name -notin $names })
}

function Get-ClaudeStart {
    if (-not $script:claudeFile) { return }
    $proc = Get-Process -Id ([IO.Path]::GetFileNameWithoutExtension($script:claudeFile)) -ErrorAction Ignore
    if ($proc.StartTime) { $proc.StartTime.ToUniversalTime() }
}

# A server stays for a minute after its last call, because most calls take only seconds.
function Update-Servers {
    $started = Get-ClaudeStart
    foreach ($server in $script:servers.Values) {
        foreach ($id in @($server.Open.Keys)) {
            $call = $server.Open[$id]
            # A stop or a crash can leave a call without a result.
            $alive = if ($call.Worker) { (Get-State $call.Worker) -eq 'running' } else { -not $script:main.Idle -and $call.Start -ge $script:stopped }
            if (-not $alive -or ($started -and $call.Start -lt $started)) { Stop-McpCall $server $id $call.Start 'stopped' }
        }
    }
    $limit = [datetime]::UtcNow.AddSeconds(-[math]::Max(60, $Linger))
    $script:visibleServers = @($script:servers.Values | Where-Object { $_.Open.Count -or $_.Last.End -ge $limit })
}

function Update-Tasks {
    $now = [datetime]::UtcNow
    $started = Get-ClaudeStart
    $outputs = @{}
    foreach ($task in $script:tasks.Values) {
        if (-not $task.Final -and ($now - $task.ReadAt).TotalSeconds -ge 1) {
            $task.ReadAt = $now
            $path = [string]$task.Path
            if (-not $outputs.ContainsKey($path)) { $outputs[$path] = Get-TaskOutput $path }
            $output = $outputs[$path]
            if ($output) {
                $task.Output = $output.Line; $task.Recent = $output.Recent
                if ($task.State -eq 'running' -and $output.State) {
                    $task.State = $output.State; $task.End = $output.End
                }
                $task.Final = $task.State -ne 'running'
            }
        }
        if ($task.State -eq 'running' -and $started -and $task.Result -lt $started) {
            $task.State = 'stopped'; $task.End = $task.Result
            $task.Final = $task.ContainsKey('Output')
        }
    }
    $script:visibleTasks = @($script:tasks.Values | Where-Object {
        $_.State -eq 'running' -or ($_.State -eq 'failed' -and $_.End -ge $script:cleared) -or
            ($_.State -ne 'failed' -and $_.End -ge $now.AddSeconds(-$Linger))
    } | Sort-Object { $_.State -eq 'running' }, { $_.Start } -Descending)
}

function Update-All {
    if (-not $script:mainFile) { return }
    Find-NewWorkers
    Read-ClaudeLines $script:main $null
    foreach ($w in @($script:workers.Values)) { Update-Worker $w }
    if ($script:tasks.Count) { Update-Tasks }
    if ($script:servers.Count) { Update-Servers }
    $working = -not $script:main.Idle
    foreach ($w in $script:workers.Values) {
        if ($w.Kind -eq 'claude' -and (Get-State $w) -eq 'running') { $working = $true; break }
    }
    $script:worked = [timespan]::FromSeconds([ObsTime]::Worked($script:active, $script:prompts, 600, $working))
    Update-Slots
    $script:loaded = $true
}

function Reset-View {
    $script:workers = [ordered]@{}   # path -> worker
    $script:slots = @(); $script:cleared = $script:stopped = [datetime]::MinValue; $script:counts = @{ claude = 0; codex = 0; gemini = 0 }
    $script:notices = @{}; $script:launches = New-Object Collections.ArrayList; $script:loaded = $false
    $script:mainFile = $null; $script:main = New-Reader ''; $script:projectName = ''; $script:prompt = ''
    $script:tasks = @{}; $script:visibleTasks = @()
    $script:servers = [ordered]@{}; $script:visibleServers = @()
    $script:active = New-Object 'Collections.Generic.SortedSet[long]'; $script:worked = [timespan]::Zero
    $script:prompts = New-Object 'Collections.Generic.HashSet[long]'
}

function Open-Session($file) {
    Reset-View
    $script:mainFile = $file
    $script:main = New-Reader $file.FullName
    $script:subDir = Join-Path ($file.FullName -replace '\.jsonl$', '') 'subagents'
    $script:projectName = (($file.Directory.Name -split '-') | Select-Object -Last 2) -join '-'
    [ObsTime]::Read((Open-Shared $file.FullName), $script:active, $script:prompts)
    if (Test-Path -LiteralPath $script:subDir) {
        Get-ChildItem -LiteralPath $script:subDir -Recurse -Filter agent-*.jsonl -File | ForEach-Object { [ObsTime]::Read((Open-Shared $_.FullName), $script:active, $script:prompts) }
    }
    Update-All
    Update-All   # Codex and Gemini runs are matched against the shell calls that the first pass read
}

# Claude Code keeps the current session of each window in sessions\<process id>.json, so /resume and /clear show there.
function Update-Follow {
    if (-not $Follow) { return }
    if (-not $script:claudeFile) {
        $script:claudeFile = Get-ChildItem -Path "$(Split-Path $ClaudeRoot)\sessions\*.json" -File -ErrorAction Ignore |
            Where-Object { try { [IO.File]::ReadAllText($_.FullName).Contains("`"sessionId`":`"$Follow`"") } catch { $false } } | Select-Object -First 1 -ExpandProperty FullName
    }
    if (-not $script:claudeFile) { return }
    try { $now = $json.DeserializeObject([IO.File]::ReadAllText($script:claudeFile))['sessionId'] } catch { return }   # half written, or Claude was closed
    if ($now -and $now -ne $Follow) { $script:Follow = $now; Reset-View; Switch-Session }
}

# The live view ends with its Claude, so the tab closes too. The file itself can stay behind after a crash; its name is the process id.
function Test-ClaudeClosed { $script:claudeFile -and -not (Get-Process -Id ([IO.Path]::GetFileNameWithoutExtension($script:claudeFile)) -ErrorAction Ignore) }

function Switch-Session {
    if (-not $script:mainFile) { $new = Find-Session; if ($new) { Open-Session $new }; return }
    if ($script:claudeFile) { return }
    $last = @($script:main.Last) + @($script:workers.Values | ForEach-Object { $_.Log.Last }) | Where-Object { $_ } | Sort-Object | Select-Object -Last 1
    if ($last -and ([datetime]::UtcNow - $last).TotalSeconds -lt 60) { return }
    $newest = Find-Session
    if ($newest.FullName -ne $script:mainFile.FullName) { Open-Session $newest }
}

# ---------- drawing ----------
function Set-Text($x, $y, [string]$s, $color, $max) { $script:canvas.Put($x, $y, $s, $color, $max) }

function Show-Border($x, $y, $w, $h, $icon, $title, $right, $color, $set = $G) {
    $line = [string]$set.H
    Set-Text $x $y ($set.TL + $line * ($w - 2) + $set.TR) $color $w
    for ($i = 1; $i -lt $h - 1; $i++) { Set-Text $x ($y + $i) ($set.V + ' ' * ($w - 2) + $set.V) $color $w }
    Set-Text $x ($y + $h - 1) ($set.BL + $line * ($w - 2) + $set.BR) $color $w
    $name = " $icon $title "
    Set-Text ($x + 2) $y $name $color ($w - 4)
    $space = $w - $name.Length - 6
    if ($right -and $space -gt 6) {
        if ($right.Length -gt $space) { $right = $right.Substring(0, $space) }
        Set-Text ($x + $w - $right.Length - 4) $y " $right " $Grey ($right.Length + 2)
    }
}

function Show-Log($x, $y, $w, $h, $log) {
    $lines = @($log.Lines | Select-Object -Last $h)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        switch ($l.Tone) {
            'call' { Set-Text $x ($y + $i) $G.Dot $Green 1; Set-Text ($x + 2) ($y + $i) $l.Text $White ($w - 2) }
            'say' { Set-Text $x ($y + $i) $G.Dot $Grey 1; Set-Text ($x + 2) ($y + $i) $l.Text $Grey ($w - 2) }
            'out' { Set-Text ($x + 2) ($y + $i) "$($G.Out) $($l.Text)" $Grey ($w - 2) }
            'bad' { Set-Text ($x + 2) ($y + $i) "$($G.Out) $($l.Text)" $Red ($w - 2) }
            'add' { Set-Text ($x + 2) ($y + $i) $l.Text.PadRight($w - 2) $Added ($w - 2) }
            'del' { Set-Text ($x + 2) ($y + $i) $l.Text.PadRight($w - 2) $Removed ($w - 2) }
        }
    }
}

function Format-Count($n) { if ($n -ge 1e6) { '{0:0.0}M' -f ($n / 1e6) } elseif ($n -ge 1e3) { '{0:0.0}k' -f ($n / 1e3) } else { "$n" } }

function Format-Age($span) {
    if ($span.TotalHours -ge 1) { '{0}h {1:00}m' -f [math]::Floor($span.TotalHours), $span.Minutes } else { '{0}m {1:00}s' -f $span.Minutes, $span.Seconds }
}

function Format-Minutes($span) { if ($span.TotalHours -ge 1) { '{0}h {1:00}m' -f [math]::Floor($span.TotalHours), $span.Minutes } else { "$($span.Minutes)m" } }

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

# Few agents: one large box on each side. More agents: more columns first, then lower boxes.
function Get-Grid($count, $sideW, $areaH) {
    $most = [math]::Max(1, [math]::Min(3, [math]::Floor($sideW / 28)))
    foreach ($least in 7, 5, 4, 3) {
        foreach ($columns in 1..$most) {
            $h = [math]::Floor($areaH / [math]::Max(1, [math]::Ceiling($count / (2 * $columns))))
            if ($h -ge $least) { return @{ Columns = $columns; H = $h; W = [math]::Floor($sideW / $columns) } }
        }
    }
    @{ Columns = $most; H = 3; W = [math]::Floor($sideW / $most) }
}

function Show-Agent($w, $x, $y, $width, $height, $tick) {
    $state = Get-State $w
    $end = if ($state -eq 'running') { [datetime]::UtcNow } elseif ($w.Log.Last) { $w.Log.Last } else { $w.Start }
    $mark, $color, $tone, $note = switch ($state) {
        'running' { $Spin[$tick % $Spin.Count], $Bright[$w.Kind], $Bright[$w.Kind], '' }
        'done' { $G.Ok, $Green, $Dark[$w.Kind], '' }
        'failed' { $G.Bad, $Red, $Red, 'failed ' }
        'quiet' { $G.Pause, $Dim, $Dark[$w.Kind], 'silent ' }
    }
    Show-Border $x $y $width $height $G.Star $w.Name $w.Role $tone
    $age = "$mark $note$(Format-Age ($end - $w.Start))"
    if ($height -lt 4) { Set-Text ($x + 2) ($y + 1) "$age  $($w.Task)" $color ($width - 4); return }
    Set-Text ($x + 2) ($y + 1) $w.Task $tone ($width - 4)
    if ($height -gt 4) { Show-Log ($x + 2) ($y + 2) ($width - 4) ($height - 4) $w.Log }
    Set-Text ($x + 2) ($y + $height - 2) "$age  $($G.Down) $(Format-Count $w.Log.Tokens)  $($w.Log.CallCount) calls" $color ($width - 4)
}

function Get-TaskOutput($path) {
    try {
        $fs = Open-Shared $path
        try {
            $n = [int][math]::Min([long]4096, $fs.Length); $whole = $n -eq $fs.Length
            [void]$fs.Seek(-$n, 'End')
            $bytes = New-Object byte[] $n
            $text = [Text.Encoding]::UTF8.GetString($bytes, 0, $fs.Read($bytes, 0, $n))
        } finally { $fs.Dispose() }
    } catch { return }
    $result = @{}
    $text = $text -replace '\x1b(?:\][^\x07\x1b]*(?:\x07|\x1b\\)|\[[0-?]*[ -/]*[@-~]|[ -/]*[@-Z\\-_])', ''
    $lines = @($text -split '[\r\n]' | ForEach-Object { ($_ -replace '\p{Cc}', '').Trim() } | Where-Object { $_ })
    if (($whole -or $lines.Count -gt 1) -and $lines[-1] -cmatch '^\[(killed|exited with code (-?\d+))\]$') {
        $result.State = if ($Matches[1] -eq 'killed') { 'stopped' } elseif ($Matches[2] -eq '0') { 'done' } else { 'failed' }
        $result.End = [IO.File]::GetLastWriteTimeUtc($path)
        $lines = @($lines | Select-Object -First ($lines.Count - 1))
    }
    if ($lines) { $result.Line = $lines[-1]; $result.Recent = @($lines | Select-Object -Last 3) }
    $result
}

function Show-TaskBox($task, $x, $y, $width, $height, $tick) {
    $mark, $color, $tone, $note = switch ($task.State) {
        'running' { $Spin[$tick % $Spin.Count], $Yellow, $Yellow, '' }
        'failed' { $G.Bad, $Red, $Red, 'failed ' }
        'stopped' { $G.Pause, $Dim, $Dim, 'stopped ' }
        default { $G.Ok, $Green, $Dim, '' }
    }
    Show-Border $x $y $width $height '>_' $task.Name 'background' $tone $Double
    $end = if ($task.End) { $task.End } else { [datetime]::UtcNow }
    $age = "$mark $note$(Format-Age ($end - $task.Start))"
    $lines = @(if ($task.Output) { $task.Recent | Select-Object -Last ([math]::Max(1, $height - 3)) } elseif ($task.State -eq 'running') { 'no output yet' } else { 'no output' })
    if ($height -lt 4) {
        Set-Text ($x + 2) ($y + 1) $age $color ($width - 4)
        Set-Text ($x + 4 + $age.Length) ($y + 1) $lines[-1] $Grey ($width - 6 - $age.Length)
        return
    }
    for ($i = 0; $i -lt $lines.Count; $i++) { Set-Text ($x + 2) ($y + 1 + $i) $lines[$i] $Grey ($width - 4) }
    Set-Text ($x + 2) ($y + $height - 2) $age $color ($width - 4)
}

function Show-ServerBox($server, $x, $y, $width, $height, $tick) {
    $call = if ($server.Open.Count) { $server.Open.Values | Sort-Object { $_.Start } -Descending | Select-Object -First 1 } else { $server.Last }
    $mark, $color, $tone, $note = switch ($call.State) {
        'running' { $Spin[$tick % $Spin.Count], $Blue, $Blue, '' }
        'failed' { $G.Bad, $Red, $Red, 'failed ' }
        'stopped' { $G.Pause, $Dim, $Dim, 'stopped ' }
        default { $G.Ok, $Green, $Blue, '' }
    }
    Show-Border $x $y $width $height $Thick.Icon $server.Name $(if ($call.Worker) { $call.Worker.Name }) $tone $Thick
    $end = if ($call.End) { $call.End } else { [datetime]::UtcNow }
    # Only the name of the action: its input can be private, such as a mail search.
    Set-Text ($x + 2) ($y + 1) "$mark $note$($call.Action)  $(Format-Age ($end - $call.Start))" $color ($width - 4)
    if ($height -lt 4) { return }
    $sums = "$($server.Calls) call$(if ($server.Calls -ne 1) { 's' })"
    if ($server.Open.Count -gt 1) { $sums += "  $($server.Open.Count) running" }
    if ($server.Errors) { $sums += "  $($server.Errors) error$(if ($server.Errors -ne 1) { 's' })" }
    Set-Text ($x + 2) ($y + $height - 2) $sums $Grey ($width - 4)
}

# One row for each task, for a window too low for boxes.
function Show-Tasks($width, $y, $count, $tick) {
    $now = [datetime]::UtcNow
    for ($i = 0; $i -lt $count; $i++) {
        $task = $script:visibleTasks[$i]
        $mark, $color = switch ($task.State) {
            'running' { $Spin[$tick % $Spin.Count], $Bright.claude }
            'failed' { $G.Bad, $Red }
            'stopped' { $G.Pause, $Dim }
            default { $G.Ok, $Green }
        }
        $end = if ($task.End) { $task.End } else { $now }
        $age = Format-Age ($end - $task.Start)
        $len = [math]::Min($task.Name.Length, [int]($width / 2))
        Set-Text 1 $y $mark $color 1
        Set-Text 3 $y $task.Name $White $len
        Set-Text ($len + 5) $y $age $Grey $age.Length
        $x = $len + 7 + $age.Length
        $line = if ($task.Output) { $task.Output } elseif ($task.State -eq 'running') { 'no output yet' } else { 'no output' }
        Set-Text $x $y $line $Grey ($width - $x)
        $y++
    }
}

function Format-Short($span) { if ($span.TotalSeconds -lt 60) { "$([math]::Max(0, [int][math]::Floor($span.TotalSeconds)))s" } else { Format-Minutes $span } }

# The bottom line answers one question: does anything need you? The most urgent message wins.
function Get-Attention($working) {
    if (-not $script:mainFile) { return '', $White }
    $now = [datetime]::UtcNow
    $failed = @(Get-Visible | Where-Object { (Get-State $_) -eq 'failed' } | ForEach-Object { @{ Name = $_.Name; End = $_.Log.Last } }) +
              @($script:visibleTasks | Where-Object { $_.State -eq 'failed' }) | Sort-Object { $_.End } -Descending
    $failed = @($failed)
    if ($failed) {
        $name = [string]$failed[0].Name
        if ($name.Length -gt 30) { $name = $name.Substring(0, 29) + [char]0x2026 }
        $more = if ($failed.Count -gt 1) { "  and $($failed.Count - 1) more" }
        return "$($G.Bad) $name failed  $(Format-Short ($now - $failed[0].End)) ago$more", $Red
    }
    if ($script:main.Calls.Values | Where-Object { $_['name'] -in 'AskUserQuestion', 'ExitPlanMode' }) { return "$($G.Prompt) Claude asks you something", $Yellow }
    if ($working) {
        $first = ($working | Sort-Object { $_.Start } | Select-Object -First 1).Start
        return "$($G.Dot) $($working.Count) agent$(if ($working.Count -ne 1) { 's' }) working  longest $(Format-Short ($now - $first))", $Green
    }
    $silent = if ($script:main.Last) { $now - $script:main.Last } else { [timespan]::Zero }
    if (-not $script:main.Idle) {
        if ($silent.TotalMinutes -ge 10) { return "$($G.Pause) Claude silent  $(Format-Short $silent)", $Grey }
        return "$($G.Dot) Claude working  $(Format-Short ($now - $script:cleared))", $Green
    }
    $tasks = @($script:visibleTasks | Where-Object { $_.State -eq 'running' })
    if ($tasks) {
        $first = ($tasks | Sort-Object { $_.Start } | Select-Object -First 1).Start
        return "$($G.Dot) $($tasks.Count) background command$(if ($tasks.Count -ne 1) { 's' }) running  longest $(Format-Short ($now - $first))", $Green
    }
    if ($silent.TotalMinutes -ge 10) { return "$($G.Pause) Idle  $(Format-Short $silent)", $Grey }
    "$($G.Prompt) Your turn  $(Format-Short $silent) ago", $Yellow
}

function Update-Frame($width, $height, $tick) {
    $script:canvas = New-Object ObsScreen $width, $height
    if ($width -lt 70 -or $height -lt 12) { Set-Text 0 0 'Make the window at least 71 x 12.' $White $width; return }

    $hiddenTasks = $hiddenServers = 0
    $areaH = $height - $(if ($script:inStatusLine) { 2 } else { 3 })
    $items = @($script:visibleTasks) + @($script:visibleServers)   # tasks first: they keep their place when space runs out
    if ($items.Count) {
        # More items: more boxes next to each other first, then more and lower rows. Agents keep about half of the height.
        $count = $items.Count; $taskCount = $script:visibleTasks.Count
        $free = [math]::Min($areaH - 9, [math]::Max(6, [math]::Floor($areaH / 2)))
        if ($free -ge 3) {
            $most = [math]::Floor($width / 28)
            $rows = [math]::Min([math]::Ceiling($count / $most), [math]::Floor($free / 3))
            $boxH = [math]::Min($(if ($taskCount) { 6 } else { 4 }), [math]::Floor($free / $rows))
            $fit = [math]::Min($count, $rows * $most)
            $columns = [math]::Ceiling($fit / $rows)
            $areaH -= $rows * $boxH
            for ($i = 0; $i -lt $fit; $i++) {
                $row = [math]::Floor($i / $columns)
                $boxW = [math]::Floor($width / [math]::Min($columns, $fit - $row * $columns))   # a shorter last row gets wider boxes
                $boxX = ($i % $columns) * $boxW; $boxY = $areaH + 1 + $row * $boxH
                if ($i -lt $taskCount) { Show-TaskBox $items[$i] $boxX $boxY $boxW $boxH $tick } else { Show-ServerBox $items[$i] $boxX $boxY $boxW $boxH $tick }
            }
        } else {
            $fit = [math]::Min($free, $taskCount)
            $areaH -= $fit
            if ($fit) { Show-Tasks $width ($areaH + 1) $fit $tick }
        }
        $hiddenTasks = [math]::Max(0, $taskCount - $fit)
        $hiddenServers = $count - $fit - $hiddenTasks
    }
    $middle = if ($width -ge 100) { 36 } else { 0 }
    $sideW = [math]::Floor(($width - $middle) / 2)
    $script:room = 2 * (Get-Grid 999 $sideW $areaH).Columns * [math]::Floor($areaH / 3)

    $clock = [datetime]::Now.ToString('h:mm tt', [cultureinfo]::InvariantCulture)
    $corner = "$($script:projectName)  $clock"
    Set-Text 1 0 "$($G.Prompt) $($script:prompt)" $White ($width - $corner.Length - 4)
    Set-Text ($width - $corner.Length - 1) 0 $corner $Green $corner.Length

    $working = @($script:workers.Values | Where-Object { (Get-State $_) -eq 'running' }); $running = $working.Count
    $hubDoing = if ($running -and $script:main.Idle) { 'waiting for agents' }
        elseif ($script:main.Idle -and $script:visibleTasks[0].State -eq 'running') { 'waiting for tasks' }
        elseif ($script:main.Idle) { 'waiting for you' } elseif ($script:main.Doing) { $script:main.Doing } else { 'thinking' }
    $agents = @($script:slots | Select-Object -First $script:room)
    if (-not $script:mainFile) {
        Show-Border 0 1 $width $areaH $G.Hub 'orchestrator' '' $Cyan
        Set-Text 3 3 'Type to Claude in the pane below.' $White ($width - 6)
        Set-Text 3 4 'Its work shows here after your first message, and every agent it starts gets a box.' $Grey ($width - 6)
    } elseif (-not $agents) {
        Show-Border 0 1 $width $areaH $G.Hub 'orchestrator' $hubDoing $Cyan
        Show-Log 2 2 ($width - 4) ($areaH - 2) $script:main
    } else {
        $grid = Get-Grid $agents.Count $sideW $areaH
        $hubX = $sideW + 6; $hubW = $width - 2 * $sideW - 12; $hubY = 1 + [math]::Floor(($areaH - 6) / 2)
        $places = for ($i = 0; $i -lt $agents.Count; $i++) {
            $place = $i % (2 * $grid.Columns); $depth = [math]::Floor($place / 2)   # 0 is next to the orchestrator
            @{ Agent = $agents[$i]; Right = $place % 2; Y = 1 + $grid.H * [math]::Floor($i / (2 * $grid.Columns))
                X = if ($place % 2) { $width - $sideW + $depth * $grid.W } else { $sideW - ($depth + 1) * $grid.W } }
        }
        # All links first, so that a link to an outer box passes behind the inner one.
        if ($middle) {
            foreach ($p in $places) {
                $from = $p.Y + [math]::Floor($grid.H / 2)
                $to = [math]::Max($hubY + 1, [math]::Min($hubY + 4, $from))
                if ($p.Right) { Show-Link ($hubX + $hubW) $to ($width - $sideW - 1) $from $p.Agent } else { Show-Link ($hubX - 1) $to $sideW $from $p.Agent }
            }
        }
        foreach ($p in $places) { Show-Agent $p.Agent $p.X $p.Y $grid.W $grid.H $tick }
        if ($middle) {
            Show-Border $hubX $hubY $hubW 6 $G.Hub 'orchestrator' '' $Cyan
            Set-Text ($hubX + 2) ($hubY + 1) "$running working" $White ($hubW - 4)
            Set-Text ($hubX + 2) ($hubY + 2) "$($script:workers.Count) agents in all" $Grey ($hubW - 4)
            Set-Text ($hubX + 2) ($hubY + 3) "$($G.Down) $(Format-Count $script:main.Tokens)  $($script:main.CallCount) calls" $Grey ($hubW - 4)
            Set-Text ($hubX + 2) ($hubY + 4) $hubDoing $Cyan ($hubW - 4)
        }
    }

    $tones = @{ dim = $Grey; good = $Green; low = $Yellow; out = $Red; claude = $Bright.claude; codex = $Bright.codex; gemini = $Bright.gemini }
    $parts = @(if (-not $script:inStatusLine) { Get-QuotaLine $script:quotas $true })
    if ((($parts | ForEach-Object { $_.Text }) -join '').Length -gt $width - 2) { $parts = @(Get-QuotaLine $script:quotas $false) }
    $x = 1
    foreach ($p in $parts) { Set-Text $x ($height - 2) $p.Text $tones[$p.Tone] ($width - $x); $x += $p.Text.Length }

    $logs = @($script:main) + @($script:workers.Values | ForEach-Object { $_.Log })
    $sum = @{}; foreach ($k in 'Added', 'Removed') { $sum[$k] = ($logs | ForEach-Object { $_[$k] } | Measure-Object -Sum).Sum }
    $message, $tone = Get-Attention $working
    $status = " $message"
    $hidden = @(Get-Visible).Count - $agents.Count
    if ($hidden -gt 0) { $status += "   $hidden more agents, not shown" }
    if ($hiddenTasks) { $status += "   $($script:visibleTasks.Count) background tasks, $hiddenTasks not shown" }
    if ($hiddenServers) { $status += "   $($script:visibleServers.Count) connectors, $hiddenServers not shown" }
    $plus = "+$($sum.Added)"; $minus = "-$($sum.Removed)"
    $keys = if ($Follow -and $width -ge 100) { "drag $([char]0x2195)  [r refresh]  [q quit]" } else { '[r refresh]  [q quit]' }
    $timers = if ($script:mainFile) { "worked $(Format-Minutes $script:worked)" } else { '' }
    $context = if ($script:main.Context) { "context $(Format-Count $script:main.Context)   " } else { '' }
    $timersAt = $width - $keys.Length - 8 - $minus.Length - $plus.Length - $timers.Length
    if ($status.Length + 2 -le $timersAt - $context.Length) { $timers = $context + $timers; $timersAt -= $context.Length }
    Set-Text 0 ($height - 1) $status $White $width
    Set-Text 1 ($height - 1) $message $tone $width
    if ($status.Length + 2 -le $timersAt) { Set-Text $timersAt ($height - 1) $timers $Grey $timers.Length }
    Set-Text ($width - $keys.Length - 5 - $minus.Length - $plus.Length) ($height - 1) $plus $Green $plus.Length
    Set-Text ($width - $keys.Length - 4 - $minus.Length) ($height - 1) $minus $Red $minus.Length
    Set-Text ($width - $keys.Length) ($height - 1) $keys $Dim $keys.Length
    Set-Text ($width - 21) ($height - 1) '[r refresh]  [q quit]' $Cyan 21
}

# ---------- run ----------
# Claude Code's own status line already shows the limits in the pane below.
$script:inStatusLine = $Follow -and $(try { ([IO.File]::ReadAllText("$(Split-Path $ClaudeRoot)\settings.json") | ConvertFrom-Json).statusLine.command.Replace('/', '\') -like "*$PSScriptRoot\statusline.js*" } catch { $false })
$script:claudeFile = $null
Reset-View
$first = Find-Session
if (-not $first -and -not $Follow) { throw "No Claude Code session found for project '*$Project*' and session '$Session*' in $ClaudeRoot." }
$script:quotas = @(Get-Quotas $CodexRoot)
if ($first) { Open-Session $first }
Update-Follow
if ($script:claudeFile -and $script:tasks.Count) { Update-Tasks }
if ($script:claudeFile -and $script:servers.Count) { Update-Servers }

if ($Once) {
    Update-Frame $Width $Height 0
    Update-Slots   # the first frame found out how many agents fit
    Update-Frame $Width $Height 0
    for ($y = 0; $y -lt $Height; $y++) { $script:canvas.Plain($y) }
    return
}

[ObsInput]::Start([bool]$Follow)   # only obs-start.ps1 puts a second pane below
$oldEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
[Console]::Write("$Esc[?1049h$Esc[?25l$Esc[2J")
try {
    $shown = @{}; $tick = 0; $size = ''; $read = [datetime]::UtcNow; $slow = $asked = [datetime]::MinValue
    while ($true) {
        if (([datetime]::UtcNow - $read).TotalSeconds -ge 1) { Update-Follow; if (Test-ClaudeClosed) { break }; if (-not $script:mainFile) { Switch-Session }; Update-All; $read = [datetime]::UtcNow }
        if (([datetime]::UtcNow - $asked).TotalMinutes -ge 10) { Start-GeminiQuota; $asked = [datetime]::UtcNow }
        if (([datetime]::UtcNow - $slow).TotalSeconds -ge 15) {
            $script:quotas = @(Get-Quotas $CodexRoot)
            if (-not $Session) { Switch-Session }
            $slow = [datetime]::UtcNow
        }
        $w = [Console]::WindowWidth - 1; $h = [Console]::WindowHeight
        if ("$w $h" -ne $size) { $size = "$w $h"; $shown = @{}; [Console]::Write("$Esc[0m$Esc[2J") }
        [ObsInput]::Right = $w
        Update-Frame $w $h $tick
        $out = New-Object Text.StringBuilder
        for ($y = 0; $y -lt $h; $y++) {
            $text = $script:canvas.Ansi($y)
            if ($shown[$y] -ne $text) { $shown[$y] = $text; [void]$out.Append("$Esc[$($y + 1);1H$text") }
        }
        [Console]::Write($out.ToString())
        $tick++
        # Fast frames only while a message travels, to keep CPU use low.
        $key = [ObsInput]::Wait($(if (@($script:slots | Where-Object { $_ -and $_.Pulse }).Count) { 100 } else { 500 }))
        if ($key -ne ' ') { break }
    }
} finally {
    [Console]::Write("$Esc[0m$Esc[?25h$Esc[?1049l")
    [Console]::OutputEncoding = $oldEncoding
    [ObsInput]::Stop()
}
# r: a new process, so that changed files are used too; loaded C# types cannot be replaced. Only the first process waits, however often r is pressed.
if ($key -eq 'r') {
    if ($Refreshed) { exit 10 }
    do {
        Update-Follow   # /resume may have moved the view to another session
        $again = @(foreach ($p in $PSBoundParameters.GetEnumerator()) {
            if ($p.Key -eq 'Follow' -or "$($p.Value)" -in '', 'False') { continue }
            "-$($p.Key)"; if ($p.Value -isnot [switch]) { "$($p.Value)" }
        })
        if ($Follow) { $again += '-Follow', $Follow }
        powershell -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @again -Refreshed
    } while ($LASTEXITCODE -eq 10)
    exit $LASTEXITCODE
}
