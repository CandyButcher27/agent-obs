# Makes "obs" work in Win+R and in every terminal. Run it again after moving this folder.
#   -LookOnly    only the look; npm and Scoop add the "obs" command themselves
#   -StatusLine  only make statusline.js the status line of Claude Code
#   -Uninstall   take everything back, except this folder
param([switch]$LookOnly, [switch]$StatusLine, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$folder = "$env:LOCALAPPDATA\Microsoft\Windows Terminal\Fragments\obs"
$node = Get-Command node -ErrorAction SilentlyContinue
if ($Uninstall) {
    foreach ($file in "$HOME\.local\bin\obs.cmd", "$env:LOCALAPPDATA\Microsoft\WindowsApps\obs.cmd") {
        if ((Test-Path -LiteralPath $file) -and (Select-String -LiteralPath $file -SimpleMatch "$PSScriptRoot\obs" -Quiet)) { Remove-Item -LiteralPath $file; "Removed $file" }
    }
    if ($node) { node "$PSScriptRoot\statusline.js" --uninstall }
    foreach ($path in $folder, "$env:LOCALAPPDATA\obs", "$HOME\.claude\usage-limits.json") {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse; "Removed $path" }
    }
    if ($PSScriptRoot -like '*\node_modules\*') { 'Last step: npm uninstall -g obs-agents' } else { "You can now delete $PSScriptRoot" }
    return
}
if ($StatusLine) {
    if (-not $node) { throw 'The status line needs Node.js: https://nodejs.org' }
    node "$PSScriptRoot\statusline.js" --install
    return
}
if (-not $LookOnly) {
    $onPath = $env:Path -split ';' | ForEach-Object { $_.TrimEnd('\') }
    $bin = "$HOME\.local\bin", "$env:LOCALAPPDATA\Microsoft\WindowsApps" | Where-Object { $_ -in $onPath -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $bin) { throw "Neither ~\.local\bin nor WindowsApps is on your PATH. Add this folder to PATH instead: $PSScriptRoot" }
    $file = Join-Path $bin 'obs.cmd'
    if ((Test-Path -LiteralPath $file) -and -not (Select-String -LiteralPath $file -Pattern 'obs-start\.ps1|obs\.cmd' -Quiet)) { throw "Another program already uses $file" }
    [IO.File]::WriteAllText($file, "@`"$PSScriptRoot\obs.cmd`" %*`r`n", [Text.Encoding]::Default)
    "Installed $file"
}
# The look: Windows Terminal reads extra profiles from this folder, so the user's own settings stay as they are.
$base = @{ colorScheme = 'obs night'; backgroundImageOpacity = 1.0; backgroundImageStretchMode = 'uniformToFill'; tabColor = '#0B1222' }
$look = @{
    profiles = @(
        ($base + @{ name = 'obs'; backgroundImage = "$PSScriptRoot\look\sky.jpg"; backgroundImageAlignment = 'center'; startingDirectory = '%USERPROFILE%'
            commandline = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\obs-start.ps1`"" }),
        ($base + @{ name = 'obs claude'; hidden = $true; backgroundImage = "$PSScriptRoot\look\hill.jpg"; backgroundImageAlignment = 'bottomRight' })
    )
    schemes = @(@{ name = 'obs night'; background = '#080D1A'; foreground = '#DCE3F0'; cursorColor = '#FFB454'; selectionBackground = '#2B4066'
        black = '#1B2436'; red = '#F2777A'; green = '#8FD18A'; yellow = '#FFC777'; blue = '#7AA8F0'; purple = '#B9A0EE'; cyan = '#82D4E6'; white = '#C6CFDF'
        brightBlack = '#66738C'; brightRed = '#FF9A98'; brightGreen = '#AEE5A6'; brightYellow = '#FFD99B'; brightBlue = '#A3C5FF'; brightPurple = '#D2C0FF'; brightCyan = '#A9E8F5'; brightWhite = '#FFFFFF' })
}
[void](New-Item -ItemType Directory -Force $folder)
[IO.File]::WriteAllText("$folder\obs.json", (ConvertTo-Json $look -Depth 5))
'Installed the look. Close all Windows Terminal windows once to load it.'
foreach ($tool in 'wt', 'claude') { if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Write-Warning "'$tool' was not found. obs needs it." } }
