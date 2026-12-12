# One-time setup: checks prerequisites, picks the Omarchy disk, writes
# config.json, installs the QEMU runtime and creates a no-UAC launcher
# (an elevated scheduled task plus a desktop shortcut).

$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from an elevated PowerShell 7 (pwsh) window.'
}

$Root       = Split-Path $PSScriptRoot -Parent
$ConfigFile = Join-Path $Root 'config.json'
$TaskName   = 'Omarchy VM'

# --- Prerequisites ------------------------------------------------------------
Write-Host '== Checking prerequisites'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7+ is required (winget install Microsoft.PowerShell).' }

# Get-WindowsOptionalFeature fails under pwsh 7 on some builds ("Class not registered"); CIM and dism.exe don't.
$whp = (Get-CimInstance Win32_OptionalFeature -Filter "Name='HypervisorPlatform'").InstallState   # 1 = enabled
if ($whp -ne 1) {
    Write-Host 'Enabling Windows Hypervisor Platform ...'
    dism.exe /online /enable-feature /featurename:HypervisorPlatform /all /norestart | Out-Null
    Write-Warning 'Windows Hypervisor Platform was enabled. Reboot Windows, then run this script again.'
    exit 1
}
Write-Host 'Windows Hypervisor Platform: enabled'

if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) { throw 'WSL is required (wsl --install).' }
$distros = (wsl -l -q) -replace "`0", '' | Where-Object { $_.Trim() }
if (-not $distros) { throw 'WSL has no distribution installed (wsl --install -d Ubuntu).' }
Write-Host "WSL distributions: $($distros -join ', ')"

# --- Pick the Omarchy disk ----------------------------------------------------
Write-Host "`n== Disks that look like Linux installs (EFI partition + Linux partition)"
$espType   = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
$linuxTypes = @(
    '{4f68bce3-e8cd-4db1-96e7-fbcaf984b709}',   # Linux root (x86-64)
    '{0fc63daf-8483-4772-8e79-3d69d8477de4}',   # Linux filesystem
    '{ca7d7ccb-63ed-4c53-861c-1742536059cc}'    # LUKS
)
$candidates = foreach ($d in Get-Disk | Where-Object { -not $_.IsBoot -and -not $_.IsSystem -and $_.PartitionStyle -eq 'GPT' }) {
    $parts = Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue
    if (($parts.GptType -contains $espType) -and ($parts | Where-Object { $linuxTypes -contains $_.GptType })) { $d }
}
if (-not $candidates) { throw 'No disk with an EFI partition and a Linux partition was found (the Windows system disk is never offered).' }
$candidates | Format-Table Number, FriendlyName, @{ n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB) } }, UniqueId -AutoSize | Out-Host

$pick = if (@($candidates).Count -eq 1) { $candidates[0].Number } else { Read-Host 'Disk number of your Omarchy install' }
$disk = $candidates | Where-Object Number -eq ([int]$pick)
if (-not $disk) { throw "Disk $pick is not one of the candidates." }
Write-Host "Using disk $($disk.Number): $($disk.FriendlyName)"

# --- Config -------------------------------------------------------------------
$logical = [Environment]::ProcessorCount
$ramGB   = [math]::Floor((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
$config = [ordered]@{
    DiskUniqueId     = $disk.UniqueId
    Cpus             = [math]::Max(2, [math]::Floor($logical / 2))
    Memory           = "$([math]::Max(4, [math]::Min(32, [math]::Floor($ramGB / 3))))G"
    GpuMemory        = '8G'
    Width            = 2560
    Height           = 1440
    WslDistro        = ''        # empty = default WSL distribution
    RememberPassword = $true     # save the LUKS password (DPAPI) after the first successful unlock
    SerialPort       = 47123
    SshPort          = 2222
}
if (Test-Path $ConfigFile) {
    # Keep the user's tuning; only refresh the disk.
    $old = Get-Content $ConfigFile -Raw | ConvertFrom-Json
    foreach ($p in $old.PSObject.Properties) { if ($p.Name -ne 'DiskUniqueId') { $config[$p.Name] = $p.Value } }
}
$config | ConvertTo-Json | Set-Content $ConfigFile
Write-Host "Wrote $ConfigFile (CPUs $($config.Cpus), RAM $($config.Memory), GPU $($config.GpuMemory), $($config.Width)x$($config.Height))"

# --- Runtime ------------------------------------------------------------------
if (-not (Test-Path (Join-Path $Root 'runtime\bin\qemu-system-x86_64w.exe'))) {
    Write-Host "`n== Installing the QEMU runtime"
    & (Join-Path $PSScriptRoot 'Install-Runtime.ps1')
}

# --- Launcher -----------------------------------------------------------------
Write-Host "`n== Creating the launcher"
$pwsh   = (Get-Command pwsh).Source
$start  = Join-Path $PSScriptRoot 'Start-Omarchy.ps1'
$action = New-ScheduledTaskAction -Execute $pwsh -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$start`"" -WorkingDirectory $Root
$princ  = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
$set    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 0 -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $princ -Settings $set -Force | Out-Null

$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Omarchy.lnk'
$sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sc.TargetPath = "$env:WINDIR\System32\schtasks.exe"
$sc.Arguments = "/run /tn `"$TaskName`""
$sc.WorkingDirectory = $Root   # CreateShortcut reuses an existing .lnk, so set every field
$sc.WindowStyle = 7
$sc.IconLocation = (Join-Path $Root 'runtime\bin\qemu-system-x86_64w.exe') + ',0'
$sc.Save()
Write-Host "Scheduled task '$TaskName' and shortcut $lnk created."
Write-Host "`nDone. Double-click 'Omarchy' on the desktop. The first boot asks for your LUKS password."
