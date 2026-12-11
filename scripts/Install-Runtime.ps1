# Downloads the WINQ-EMU portable runtime (QEMU for Windows with patched WHPX
# and VirGL/Venus) that Try Omarchy for Windows ships, verifies its SHA-256
# against the release's SHA256SUMS, and unpacks it into runtime\.

param(
    [string]$Release = 'https://github.com/omacom/try-omarchy-windows/releases/download/v0.18.0',
    [string]$Asset   = 'winq-emu-alpha10-portable.zip'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Root    = Split-Path $PSScriptRoot -Parent
$Runtime = Join-Path $Root 'runtime'
$Temp    = Join-Path ([IO.Path]::GetTempPath()) "omarchy-runtime-$PID"
New-Item -ItemType Directory -Force $Temp | Out-Null

try {
    Write-Host "Downloading $Asset ..."
    Invoke-WebRequest "$Release/SHA256SUMS" -OutFile (Join-Path $Temp 'SHA256SUMS')
    Invoke-WebRequest "$Release/$Asset" -OutFile (Join-Path $Temp $Asset)

    $line = Select-String -Path (Join-Path $Temp 'SHA256SUMS') -Pattern ([regex]::Escape($Asset)) | Select-Object -First 1
    if (-not $line) { throw "$Asset is not listed in SHA256SUMS." }
    $expected = ($line.Line -split '\s+')[0].ToLower()
    $actual = (Get-FileHash (Join-Path $Temp $Asset) -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) { throw "Checksum mismatch for $Asset`n expected $expected`n got      $actual" }
    Write-Host "Checksum OK ($actual)"

    if (Test-Path $Runtime) { Remove-Item $Runtime -Recurse -Force }
    Expand-Archive (Join-Path $Temp $Asset) $Runtime
    $qemu = Join-Path $Runtime 'bin\qemu-system-x86_64w.exe'
    if (-not (Test-Path $qemu)) { throw "Unexpected archive layout: $qemu not found." }
    Write-Host "Runtime installed: $Runtime"
} finally {
    Remove-Item $Temp -Recurse -Force -ErrorAction SilentlyContinue
}
