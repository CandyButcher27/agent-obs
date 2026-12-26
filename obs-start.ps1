# obs-start.ps1 [folder]: one tab in the obs window, with the live view on top and Claude Code below, both on the same new session.
# Without a folder, outside a project, it becomes a normal PowerShell prompt with one extra command, "open".
param([string]$Folder = '', [switch]$Choose)

function Get-RecentFolders {
    $seen = @{}
    $dirs = Get-ChildItem -LiteralPath "$HOME\.claude\projects" -Directory | ForEach-Object {
        Get-ChildItem -LiteralPath $_.FullName -Filter *.jsonl -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    } | Sort-Object LastWriteTime -Descending
    foreach ($f in $dirs) {
        # The folder name in .claude\projects has lost its separators; the log still has the real path.
        $line = Get-Content -LiteralPath $f.FullName -TotalCount 60 -Encoding UTF8 | Where-Object { $_ -match '"cwd":"((?:[^"\\]|\\.)+)"' } | Select-Object -First 1
        if (-not $line) { continue }
        [void]($line -match '"cwd":"((?:[^"\\]|\\.)+)"')
        $path = $Matches[1] -replace '\\\\', '\'
        if ($seen[$path] -or $path -like '*\AppData\Local\Temp\*' -or -not (Test-Path -LiteralPath $path)) { continue }
        $seen[$path] = $true; $path
        if ($seen.Count -ge 9) { return }
    }
}

function Open-Workspace([string]$path) {
    $path = (Resolve-Path -LiteralPath $path).ProviderPath.TrimEnd('\')
    if ($path -match '^[A-Za-z]:$') { $path += '\.' }   # "C:\" would escape the quote that follows it
    $id = [guid]::NewGuid()
    # The new window inherits these from the program that opened it, such as an AI agent's shell. Claude Code would then be all white.
    Remove-Item Env:NO_COLOR, Env:FORCE_COLOR -ErrorAction Ignore
    if ($env:TERM -eq 'dumb') { Remove-Item Env:TERM }
    # "obs" and "obs claude" are the look that install.ps1 adds. Without it, wt uses the default profile.
    # In a wt command line, ";" starts the next pane.
    Start-Process wt -ArgumentList ("-w obs --maximized -p obs -d `"$path`" --title obs powershell -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\obs-live.ps1`" -Follow $id " +
        "; split-pane -H -p `"obs claude`" --size 0.48 -d `"$path`" claude --session-id $id")
}

if ($Choose) {
    # This file runs in the scope of the prompt, so "open" and the list stay available there.
    $ObsRecent = @(Get-RecentFolders)
    function open([string]$Target = '.') {
        if ($Target -match '^\d+$' -and [int]$Target -ge 1 -and [int]$Target -le $ObsRecent.Count -and -not (Test-Path -LiteralPath $Target)) { $Target = $ObsRecent[[int]$Target - 1] }
        if (-not (Test-Path -LiteralPath $Target -PathType Container)) { Write-Host "No such folder: $Target" -ForegroundColor Red; return }
        Open-Workspace $Target
        exit
    }
    Write-Host "`nChoose a folder for Claude`n" -ForegroundColor Cyan
    for ($i = 0; $i -lt $ObsRecent.Count; $i++) { Write-Host "  $($i + 1)  $($ObsRecent[$i])" }
    Write-Host "`n  open 1      " -ForegroundColor Green -NoNewline; Write-Host 'a recent project from this list'
    Write-Host '  open        ' -ForegroundColor Green -NoNewline; Write-Host 'the folder you are in; move with cd, ls and Tab as usual'
    Write-Host '  open <path> ' -ForegroundColor Green -NoNewline; Write-Host "any folder`n"
    return
}

$ErrorActionPreference = 'Stop'
if (-not $Folder) {
    $here = (Get-Location).Path
    # Win+R starts in the user folder, which is no project.
    if ($here -eq $HOME -or $here -like "$env:windir*") {
        Set-Location $HOME
        powershell -NoLogo -NoExit -ExecutionPolicy Bypass -File $PSCommandPath -Choose
        exit 0
    }
    $Folder = $here
}
if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "No such folder: $Folder" }
Open-Workspace $Folder
