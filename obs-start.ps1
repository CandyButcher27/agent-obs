# obs-start.ps1 [folder]: one window with the live view on top and Claude Code below, both on the same new session.
param([string]$Folder = '')
$ErrorActionPreference = 'Stop'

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

if (-not $Folder) {
    $here = (Get-Location).Path
    # Win+R starts in the user folder, which is no project.
    if ($here -ne $HOME -and $here -notlike "$env:windir*") { $Folder = $here }
    else {
        $recent = @(Get-RecentFolders)
        Write-Host "`nOpen Claude in which project?`n" -ForegroundColor Cyan
        for ($i = 0; $i -lt $recent.Count; $i++) { Write-Host "  $($i + 1)  $($recent[$i])" }
        $answer = (Read-Host "`nNumber or folder path (Enter = 1)").Trim('" ')
        if (-not $answer) { $answer = '1' }
        $Folder = if ($answer -match '^[1-9]$' -and [int]$answer -le $recent.Count) { $recent[[int]$answer - 1] } else { $answer }
    }
}
if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "No such folder: $Folder" }
$Folder = (Resolve-Path -LiteralPath $Folder).ProviderPath.TrimEnd('\')
$id = [guid]::NewGuid()
# In a wt command line, ";" starts the next pane.
Start-Process wt -ArgumentList ("-w new --maximized -d `"$Folder`" --title obs powershell -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\obs-live.ps1`" -Follow $id " +
    "; split-pane -H --size 0.35 -d `"$Folder`" claude --session-id $id")
