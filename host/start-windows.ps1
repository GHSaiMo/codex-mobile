#requires -Version 5.1
[CmdletBinding()]
param([switch]$NoOpen)

$ErrorActionPreference = 'Stop'
$base = Join-Path $HOME '.codex-mobile'
$exe = Join-Path $base 'bin\cmgateway.exe'
$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
if ($session -eq 0 -and !$NoOpen) { throw 'Run from an interactive Windows desktop.' }
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Run install-windows.ps1 first.' }
$gateway = @(Get-Process -Name cmgateway -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $exe })
if (!$gateway.Count) {
    if (!$session) { throw 'Start the gateway from an interactive Windows desktop.' }
    $gateway = @(Start-Process -FilePath $exe -WorkingDirectory $base -WindowStyle Hidden -PassThru)
} elseif ($gateway.Count -ne 1 -or ($session -and $session -ne $gateway[0].SessionId)) {
    throw 'Gateway already running in another session.'
}

# Never expose the control URL to the console or send it to another process.
$ready = $false
$path = Join-Path $base 'state\panel-url'
for ($i = 0; $i -lt 30; $i++) {
    if ($gateway[0].HasExited) { throw 'Gateway exited during startup. Check port 47357 and directory permissions.' }
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $url = [IO.File]::ReadAllText($path)
        if ($url -match '^http://127\.0\.0\.1:(\d+)/[A-Za-z0-9_-]+$') {
            $listener = Get-NetTCPConnection -State Listen -LocalPort ([int]$Matches[1]) -LocalAddress 127.0.0.1 -OwningProcess $gateway[0].Id -ErrorAction SilentlyContinue
            if ($listener) { $ready = $true; break }
        }
    }
    Start-Sleep -Milliseconds 250
}
if (!$ready) { throw 'Gateway panel is not ready.' }
if (!$NoOpen) {
    & $exe open
    if ($LASTEXITCODE) { throw 'Could not open the local panel.' }
}
Write-Output 'Modex Gateway is running.'
