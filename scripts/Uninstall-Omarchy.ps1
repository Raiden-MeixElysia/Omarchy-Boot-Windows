# Removes the launcher (scheduled task + desktop shortcut), the saved LUKS
# password and the downloaded/derived files. Never touches the Omarchy disk.

$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent

Unregister-ScheduledTask -TaskName 'Omarchy VM' -Confirm:$false -ErrorAction SilentlyContinue
Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Omarchy.lnk') -ErrorAction SilentlyContinue
foreach ($p in 'luks.dat', 'config.json', 'runtime', 'boot', 'logs') {
    Remove-Item (Join-Path $Root $p) -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'Removed the launcher, saved password, config, runtime, boot files and logs.'
