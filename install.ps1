# Makes "obs" work in Win+R and in every terminal. Run it again after moving this folder.
$ErrorActionPreference = 'Stop'
$onPath = $env:Path -split ';' | ForEach-Object { $_.TrimEnd('\') }
$bin = "$HOME\.local\bin", "$env:LOCALAPPDATA\Microsoft\WindowsApps" | Where-Object { $_ -in $onPath -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $bin) { throw "Neither ~\.local\bin nor WindowsApps is on your PATH. Add this folder to PATH instead: $PSScriptRoot" }
$file = Join-Path $bin 'obs.cmd'
if ((Test-Path -LiteralPath $file) -and -not (Select-String -LiteralPath $file -Pattern 'obs-start\.ps1|obs\.cmd' -Quiet)) { throw "Another program already uses $file" }
[IO.File]::WriteAllText($file, "@`"$PSScriptRoot\obs.cmd`" %*`r`n", [Text.Encoding]::Default)
"Installed $file"
foreach ($tool in 'wt', 'claude') { if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Write-Warning "'$tool' was not found. obs needs it." } }
