# Prices, and what is left of each subscription limit. Loaded by obs.ps1 and obs-live.ps1.
# Claude: saved by statusline.js while a Claude Code session is open. Codex: its newest session log.
# Gemini: `agy usage`, which takes about 9 seconds, so it runs in the background and its answer is kept.
$ClaudeQuotaFile = "$HOME\.claude\usage-limits.json"
$GeminiQuotaFile = "$env:LOCALAPPDATA\obs\gemini-usage.txt"
$script:geminiJob = $null

# USD per million tokens: input, output, cache read. Claude cache writes are 1.25x input (5 min) and 2x (1 hour).
# From the pricing pages of Anthropic, OpenAI and Google, 2026-12-26. A model that is not listed shows tokens but no cost.
$Price = @{}
([IO.File]::ReadAllText("$PSScriptRoot\prices.json") | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $Price[$_.Name] = $_.Value }

function Get-Cost($model, $in, $out, $read, $write5m, $write1h, $fast) {
    $p = $Price[($model -replace '-\d{8}$' -replace '^(gemini-.+)-(low|medium|high|xhigh)$', '$1')]
    if (-not $p) { return $null }
    $k = 1
    if ($model -like 'claude-haiku-5-5*' -and ($in + $read + $write5m + $write1h) -gt 100000) { $k = 5 }
    if ($fast) { $k = 2 }
    $k * ($in * $p[0] + $out * $p[1] + $read * $p[2] + $write5m * $p[0] * 1.25 + $write1h * $p[0] * 2) / 1e6
}

# Cost of one Claude reply from its usage record.
function Get-ReplyCost($model, $u) {
    $w1h = if ($u['cache_creation']) { [long]$u['cache_creation']['ephemeral_1h_input_tokens'] } else { 0 }
    Get-Cost $model $u['input_tokens'] $u['output_tokens'] $u['cache_read_input_tokens'] ([long]$u['cache_creation_input_tokens'] - $w1h) $w1h ($u['speed'] -eq 'fast')
}

function Start-GeminiQuota {
    if ($script:geminiJob -and -not $script:geminiJob.HasExited) { return }
    if (-not (Get-Command agy -ErrorAction SilentlyContinue)) { return }
    [void](New-Item -ItemType Directory -Force (Split-Path $GeminiQuotaFile))
    # Moved into place only when complete, so a failed or running call never hides the last good answer.
    $command = "`$t = agy usage; if (`$t -match '\d+%') { `$t | Set-Content -Encoding utf8 '$GeminiQuotaFile.new'; Move-Item -Force '$GeminiQuotaFile.new' '$GeminiQuotaFile' }"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $script:geminiJob = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList '-NoProfile', '-EncodedCommand', $encoded
}

function New-Quota($agent, $window, $used, $resetsAt) {
    $left = 100 - [double]$used
    $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$resetsAt).UtcDateTime
    if ($reset -le [datetime]::UtcNow) { $left = 100; $reset = $null }   # that window is over and a new one is full
    [pscustomobject]@{ Agent = $agent; Window = $window; Left = [math]::Round([math]::Max(0, $left)); Resets = $reset }
}

function Get-CodexLimits($root) {
    if (-not (Test-Path -LiteralPath $root)) { return }
    foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -Filter *.jsonl -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 5) {
        $fs = New-Object IO.FileStream $f.FullName, 'Open', 'Read', 'ReadWrite,Delete'
        try {
            [void]$fs.Seek(-[math]::Min($fs.Length, 1MB), 'End')
            $lines = (New-Object IO.StreamReader $fs).ReadToEnd().Split("`n")
        } finally { $fs.Dispose() }
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            if (-not $lines[$i].Contains('"rate_limits":{')) { continue }
            try { $limits = ($lines[$i] | ConvertFrom-Json).payload.rate_limits } catch { continue }
            if ($limits.primary) { return $limits }
        }
    }
}

function Get-Quotas($codexRoot) {
    if (Test-Path -LiteralPath $ClaudeQuotaFile) {
        try { $c = [IO.File]::ReadAllText($ClaudeQuotaFile) | ConvertFrom-Json } catch { $c = $null }
        if ($c.five_hour) { New-Quota 'claude' '5h' $c.five_hour.used_percentage $c.five_hour.resets_at }
        if ($c.seven_day) { New-Quota 'claude' 'week' $c.seven_day.used_percentage $c.seven_day.resets_at }
    }
    $x = Get-CodexLimits $codexRoot
    foreach ($w in $x.primary, $x.secondary) {
        if ($w) { New-Quota 'codex' $(if ($w.window_minutes -ge 10080) { 'week' } else { "$([math]::Round($w.window_minutes / 60))h" }) $w.used_percent $w.resets_at }
    }
    if (Test-Path -LiteralPath $GeminiQuotaFile) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($GeminiQuotaFile), '(?m)(\w+) Limit Remaining\t(\d+)%\t(\S+)')) {
            $name = if ($m.Groups[1].Value -eq 'Weekly') { 'week' } else { $m.Groups[1].Value.ToLower() }
            New-Quota 'gemini' $name (100 - [int]$m.Groups[2].Value) ([DateTimeOffset]::Parse($m.Groups[3].Value).ToUnixTimeSeconds())
        }
    }
}

function Format-Reset($time) {
    if (-not $time) { return '' }
    $t = $time - [datetime]::UtcNow
    if ($t.TotalDays -ge 1) { '{0}d {1}h' -f $t.Days, $t.Hours } elseif ($t.TotalHours -ge 1) { '{0}h {1:00}m' -f $t.Hours, $t.Minutes } else { "$($t.Minutes)m" }
}

# Pieces of one status line: text plus 'good', 'low', 'out', 'dim' or the name of the agent.
function Get-QuotaLine($quotas, [bool]$withReset) {
    foreach ($agent in 'claude', 'codex', 'gemini') {
        if ($agent -ne 'claude') { @{ Text = '| '; Tone = 'dim' } }
        @{ Text = "$agent "; Tone = $agent }
        $mine = @($quotas | Where-Object Agent -eq $agent)
        if (-not $mine) { @{ Text = 'unknown '; Tone = 'dim' } }
        foreach ($q in $mine) {
            @{ Text = "$($q.Window) "; Tone = 'dim' }
            @{ Text = "$($q.Left)% "; Tone = $(if ($q.Left -gt 50) { 'good' } elseif ($q.Left -ge 20) { 'low' } else { 'out' }) }
            if ($withReset -and $q.Resets) { @{ Text = "($(Format-Reset $q.Resets)) "; Tone = 'dim' } }
        }
    }
}
