#requires -Version 5.1
[CmdletBinding()]
param([switch]$NoStart, [switch]$BuildOnly)

$ErrorActionPreference = 'Stop'
$package = @(Get-AppxPackage -Name OpenAI.Codex |
    Where-Object { $_.PackageFamilyName -eq 'OpenAI.Codex_2p2nqsd0c76g0' -and $_.Status -eq 'Ok' })
if ($package.Count -ne 1 -or !(Test-Path -LiteralPath (Join-Path $package[0].InstallLocation 'app\resources\codex.exe'))) {
    throw 'Install the official OpenAI.Codex desktop package for this user first.'
}
if ((& go env GOOS) -ne 'windows') { throw 'A Windows Go toolchain is required.' }
$bin = Join-Path $HOME '.codex-mobile\bin'
$stage = Join-Path ([IO.Path]::GetTempPath()) ('modex-build-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $stage | Out-Null
Push-Location -LiteralPath $PSScriptRoot
try {
    $exe = Join-Path $stage 'cmgateway.exe'
    & go build -trimpath -o $exe ./cmd/cmgateway
    if ($LASTEXITCODE) { throw 'Gateway build failed.' }
    & go build -trimpath -o (Join-Path $stage 'cm-desktop.exe') ./cmd/desktop
    if ($LASTEXITCODE) { throw 'Adapter build failed.' }
    if ($BuildOnly) { Write-Output 'Windows build passed.'; return }

    & $exe prepare
    if ($LASTEXITCODE) { throw 'Cannot prepare private storage.' }
    $busy = @(Get-Process -Name cmgateway,cm-desktop,modex -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and (Split-Path -Parent $_.Path) -eq $bin })
    if ($busy.Count) { throw 'Modex is in use. Finish current work and exit the shared desktop and gateway before updating.' }

    Copy-Item -LiteralPath $exe -Destination (Join-Path $stage 'modex.exe')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'start-windows.ps1') -Destination $stage
    foreach ($name in @('cm-desktop.exe','cmgateway.exe','modex.exe','start-windows.ps1')) {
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
if (!$NoStart) { & (Join-Path $bin 'start-windows.ps1') }
