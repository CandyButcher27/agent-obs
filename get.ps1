# Installs or updates agent-obs without git:  irm https://raw.githubusercontent.com/CandyButcher27/agent-obs/main/get.ps1 | iex
& {
    $ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 'Tls12'
    $to = "$env:LOCALAPPDATA\agent-obs"
    $temp = Join-Path ([IO.Path]::GetTempPath()) "agent-obs-$PID"
    [void](New-Item -ItemType Directory -Force $temp, $to)
    try {
        Invoke-WebRequest -UseBasicParsing 'https://github.com/CandyButcher27/agent-obs/archive/refs/heads/main.zip' -OutFile "$temp\main.zip"
        Expand-Archive "$temp\main.zip" $temp
        Copy-Item "$temp\agent-obs-main\*" $to -Recurse -Force
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force }
    powershell -NoProfile -ExecutionPolicy Bypass -File "$to\install.ps1"
}
