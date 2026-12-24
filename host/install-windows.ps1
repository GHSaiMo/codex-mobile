#requires -Version 5.1
[CmdletBinding()]
param([switch]$NoStart, [switch]$BuildOnly, [switch]$NoOpen)

$ErrorActionPreference = 'Stop'
# The release packager flips only this flag. A checkout always builds from source.
$prebuilt = $false
$package = @(Get-AppxPackage -Name OpenAI.Codex |
    Where-Object { $_.PackageFamilyName -eq 'OpenAI.Codex_2p2nqsd0c76g0' -and $_.Status -eq 'Ok' })
if ($package.Count -ne 1 -or !(Test-Path -LiteralPath (Join-Path $package[0].InstallLocation 'app\resources\codex.exe'))) {
    throw 'Install the official OpenAI.Codex desktop package for this user first.'
}
if (!$prebuilt -and ((& go env GOOS) -ne 'windows')) { throw 'A Windows Go toolchain is required.' }
$bin = Join-Path $HOME '.codex-mobile\bin'
$stage = Join-Path ([IO.Path]::GetTempPath()) ('modex-build-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $stage | Out-Null
Push-Location -LiteralPath $PSScriptRoot
try {
    $exe = Join-Path $stage 'cmgateway.exe'
    if ($prebuilt) {
        foreach ($name in @('cmgateway.exe','cm-desktop.exe','modex-agent.exe')) {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $stage
        }
    } else {
        & go build -trimpath -o $exe ./cmd/cmgateway
        if ($LASTEXITCODE) { throw 'Gateway build failed.' }
        & go build -trimpath -o (Join-Path $stage 'cm-desktop.exe') ./cmd/desktop
        if ($LASTEXITCODE) { throw 'Adapter build failed.' }
        & go build -trimpath -ldflags '-H=windowsgui' -o (Join-Path $stage 'modex-agent.exe') ./cmd/modex-agent
        if ($LASTEXITCODE) { throw 'Login agent build failed.' }
    }
    if ($BuildOnly) { Write-Output 'Windows build passed.'; return }

    if (!$NoStart -and [Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) { throw 'Use -NoStart for a noninteractive install.' }
    & $exe prepare
    if ($LASTEXITCODE) { throw 'Cannot prepare private storage.' }
    $busy = @(Get-Process -Name cmgateway,cm-desktop,modex,modex-agent -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and (Split-Path -Parent $_.Path) -eq $bin })
    if ($busy.Count) { throw 'Modex is in use. Finish current work and exit the shared desktop and gateway before updating.' }

    Copy-Item -LiteralPath $exe -Destination (Join-Path $stage 'modex.exe')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'start-windows.ps1') -Destination $stage
    $firstAgent = !(Test-Path -LiteralPath (Join-Path $bin 'modex-agent.exe'))
    foreach ($name in @('modex-agent.exe','cm-desktop.exe','cmgateway.exe','modex.exe','start-windows.ps1')) {
        $dest = Join-Path $bin $name
        if (Test-Path -LiteralPath $dest) {
            $item = Get-Item -LiteralPath $dest -Force
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Unexpected target at $dest"
            }
        }
    }
    foreach ($file in Get-ChildItem -LiteralPath $stage -File) {
        Copy-Item -LiteralPath $file.FullName -Destination $bin -Force
    }
} finally {
    Pop-Location
    Remove-Item -LiteralPath $stage -Recurse -Force
}
Write-Output "Modex installed under $bin"
if ($NoStart) { return }
$gateway = Join-Path $bin 'cmgateway.exe'
# Upgrade without reversing a deliberate opt-out.
if ($firstAgent) {
    & $gateway login enable
    if ($LASTEXITCODE) { throw 'Could not register the per-user login agent.' }
}
if (!(Test-Path -LiteralPath (Join-Path $HOME '.codex-mobile\state\shared-launch'))) {
    & $gateway shared-launch enable
    if ($LASTEXITCODE) { Write-Warning 'Default sharing unavailable. Existing settings preserved. Use one-time launch.' }
}
& (Join-Path $bin 'start-windows.ps1') -NoOpen:$NoOpen
