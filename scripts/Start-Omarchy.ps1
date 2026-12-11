# Boots a physical Omarchy disk in a QEMU/WHPX window with VirGL GPU acceleration.
#
# Flow: copy the UKI off the disk's EFI partition (via WSL) -> split it into
#       kernel / initramfs / cmdline -> take the disk offline in Windows ->
#       run QEMU on the raw disk -> answer the LUKS prompt over the serial
#       console -> bring the disk back online when the VM powers off.
#
# Shut Omarchy down from inside: the window's X button is disabled on purpose.
# Never boot this VM while native Omarchy is hibernated, and vice versa.

$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process pwsh -Verb RunAs -WindowStyle Hidden -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`""
    exit
}

$Root       = Split-Path $PSScriptRoot -Parent
$ConfigFile = Join-Path $Root 'config.json'
if (-not (Test-Path $ConfigFile)) { throw "Missing $ConfigFile. Run scripts\Setup-Omarchy.ps1 first." }
$Config = Get-Content $ConfigFile -Raw | ConvertFrom-Json

$Qemu       = Join-Path $Root 'runtime\bin\qemu-system-x86_64w.exe'
$Boot       = Join-Path $Root 'boot'
$Logs       = Join-Path $Root 'logs'
$PassFile   = Join-Path $Root 'luks.dat'   # DPAPI-encrypted, this Windows user only; delete to be asked again
$SerialPort = $Config.SerialPort

if (-not (Test-Path $Qemu)) { throw "QEMU runtime missing. Run scripts\Install-Runtime.ps1." }
if (Get-Process qemu-system-x86_64w -ErrorAction SilentlyContinue) { throw 'An Omarchy VM is already running.' }
New-Item -ItemType Directory -Force $Boot, $Logs | Out-Null

function Show-PasswordDialog([string]$prompt) {
    Add-Type -AssemblyName System.Windows.Forms
    $f = [Windows.Forms.Form]@{ Text = 'Omarchy'; Width = 360; Height = 150; StartPosition = 'CenterScreen'; TopMost = $true; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false }
    $l = [Windows.Forms.Label]@{ Text = $prompt; Left = 12; Top = 12; Width = 320 }
    $t = [Windows.Forms.TextBox]@{ Left = 12; Top = 38; Width = 320; UseSystemPasswordChar = $true }
    $ok = [Windows.Forms.Button]@{ Text = 'Unlock'; Left = 252; Top = 72; Width = 80; DialogResult = 'OK' }
    $f.Controls.AddRange(@($l, $t, $ok)); $f.AcceptButton = $ok
    if ($f.ShowDialog() -ne 'OK' -or -not $t.Text) { return $null }
    ConvertTo-SecureString $t.Text -AsPlainText -Force
}

# The Omarchy initramfs has no virtio display driver, so the LUKS prompt only
# exists on the serial console. Answer it from here: saved password first, then
# a dialog. Saves the password that worked. Returns once the root is unlocked.
function Send-LuksPassword($proc) {
    $client = $null
    for ($i = 0; $i -lt 50 -and -not $client; $i++) {
        try { $client = [Net.Sockets.TcpClient]::new('127.0.0.1', $SerialPort) } catch { Start-Sleep -Milliseconds 200 }
    }
    if (-not $client) { throw 'Could not connect to the VM serial console.' }
    $stream = $client.GetStream()
    $buf = [byte[]]::new(4096); $text = ''; $attempt = 0; $sent = $null
    $deadline = (Get-Date).AddMinutes(3)
    try {
        while (-not $proc.HasExited -and (Get-Date) -lt $deadline) {
            if ($stream.DataAvailable) {
                $text += [Text.Encoding]::UTF8.GetString($buf, 0, $stream.Read($buf, 0, $buf.Length))
            } else { Start-Sleep -Milliseconds 100; continue }
            # The encrypt hook prints "A password is required ...:" and cryptsetup may
            # follow with "Enter passphrase for /dev/vdaN:". Wait for the console to go
            # quiet so the pair is answered once, whichever of them ends up last.
            if ($text -match '(password is required[^\n]*|Enter passphrase for [^\n]*):\s*$') {
                Start-Sleep -Milliseconds 1000
                while ($stream.DataAvailable) {
                    $text += [Text.Encoding]::UTF8.GetString($buf, 0, $stream.Read($buf, 0, $buf.Length))
                    Start-Sleep -Milliseconds 300
                }
                if ($text -notmatch '(password is required[^\n]*|Enter passphrase for [^\n]*):\s*$') { continue }
                $text = ''
                $attempt++
                $secure = if ($attempt -eq 1 -and (Test-Path $PassFile)) {
                    Get-Content $PassFile | ConvertTo-SecureString
                } else {
                    Show-PasswordDialog ($(if ($attempt -gt 1) { 'Wrong password. ' } else { '' }) + 'Omarchy LUKS password:')
                }
                if (-not $secure) { Stop-Process -Id $proc.Id -Force; return }   # cancelled; the disk is still locked
                $plain = [Net.NetworkCredential]::new('', $secure).Password
                $bytes = [Text.Encoding]::UTF8.GetBytes($plain + "`n")
                $stream.Write($bytes, 0, $bytes.Length)
                $plain = $null
                $sent = $secure
            } elseif ($text -match 'running hook \[(filesystems|btrfs|resume)|Switching root|Welcome to') {
                if ($sent -and $Config.RememberPassword) { $sent | ConvertFrom-SecureString | Set-Content $PassFile }
                return
            }
        }
    } finally { $client.Close() }
}

# Splits a Unified Kernel Image (a PE file) into its .linux / .initrd / .cmdline sections.
function Export-UkiSections([string]$uki, [string]$dir) {
    $d = [IO.File]::ReadAllBytes($uki)
    $pe = [BitConverter]::ToInt32($d, 0x3c)
    $count = [BitConverter]::ToUInt16($d, $pe + 6)
    $sec = $pe + 24 + [BitConverter]::ToUInt16($d, $pe + 20)
    $want = @{ '.linux' = 'vmlinuz'; '.initrd' = 'initrd.img'; '.cmdline' = 'cmdline' }
    $found = 0
    for ($i = 0; $i -lt $count; $i++) {
        if ($i -gt 0) { $sec += 40 }
        $name = [Text.Encoding]::ASCII.GetString($d, $sec, 8).TrimEnd([char]0)
        if (-not $want.ContainsKey($name)) { continue }
        $vsize = [BitConverter]::ToUInt32($d, $sec + 8)
        $rsize = [BitConverter]::ToUInt32($d, $sec + 16)
        $raw   = [BitConverter]::ToUInt32($d, $sec + 20)
        $len = [Math]::Min($vsize, $rsize)
        $out = [IO.File]::Create((Join-Path $dir $want[$name]))
        try { $out.Write($d, $raw, $len) } finally { $out.Close() }
        $found++
    }
    if ($found -ne 3) { throw "$uki is not a complete UKI (found $found of 3 sections)." }
}

function Invoke-Wsl([string[]]$cmd) {
    if ($Config.WslDistro) { & wsl -d $Config.WslDistro -u root -- @cmd } else { & wsl -u root -- @cmd }
}

$disk = Get-Disk | Where-Object UniqueId -eq $Config.DiskUniqueId
if (-not $disk) { throw "Omarchy disk $($Config.DiskUniqueId) not found." }
if ($disk.IsBoot -or $disk.IsSystem) { throw "Disk $($disk.Number) is the Windows system disk. Refusing." }
$n = $disk.Number
if ($disk.IsOffline) { Set-Disk -Number $n -IsOffline $false }

$esp = Get-Partition -DiskNumber $n | Where-Object GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
if (-not $esp) { throw "No EFI partition on disk $n." }
$espPartUuid = $esp.Guid.Trim('{}').ToLower()

# --- 1. Copy the kernel off the EFI partition (every boot, so kernel updates just work).
# Follows limine.conf's first kernel entry, which Omarchy keeps pointing at the
# current kernel. Two layouts exist:
#   protocol: efi    -> a UKI (kernel + initramfs + cmdline in one PE file)
#   protocol: linux  -> separate kernel (path) + initramfs (module_path) + cmdline
# Without limine.conf, fall back to the newest EFI/Linux/*.efi UKI.
Get-ChildItem $Boot -File | Remove-Item
$wslBoot = (Invoke-Wsl @('wslpath', '-a', $Boot.Replace('\', '/'))).Trim()
$copy = @"
set -e
dev=/dev/disk/by-partuuid/$espPartUuid
for i in `$(seq 40); do [ -e `$dev ] && break; sleep 0.5; done
mnt=`$(mktemp -d)
mount -o ro `$dev `$mnt
trap 'umount `$mnt; rmdir `$mnt' EXIT
out=$wslBoot
conf=`$mnt/limine.conf
esp_path() { p=`${1#boot():}; echo "`$mnt`${p%%#*}"; }
if [ -f "`$conf" ]; then
  awk '
    /^[ \t]*\/\/[^\/]/ { if (seen) exit; seen = 1; next }
    seen && /^[ \t]*\/\// { exit }
    seen { sub(/^[ \t]+/, ""); k = `$1; sub(/:`$/, "", k); sub(/^[^:]*:[ \t]*/, ""); if (!(k in v)) v[k] = `$0 }
    END { for (k in v) print k "\t" v[k] }
  ' "`$conf" > `$out/entry.tsv
  proto=`$(awk -F'\t' '`$1=="protocol"{print `$2}' `$out/entry.tsv)
  path=`$(awk -F'\t' '`$1=="path"{print `$2}' `$out/entry.tsv)
  mod=`$(awk -F'\t' '`$1=="module_path"{print `$2}' `$out/entry.tsv)
  awk -F'\t' '`$1=="cmdline"{print `$2}' `$out/entry.tsv > `$out/cmdline
fi
if [ "`$proto" = linux ]; then
  echo "layout: kernel + initramfs (`$path)"
  cp "`$(esp_path "`$path")" `$out/vmlinuz
  cp "`$(esp_path "`$mod")" `$out/initrd.img
elif [ "`$proto" = efi ]; then
  echo "layout: UKI (`$path)"
  cp "`$(esp_path "`$path")" `$out/uki.efi
else
  uki=`$(ls -t `$mnt/EFI/Linux/*.efi | head -1)
  echo "layout: UKI fallback (`$uki)"
  cp "`$uki" `$out/uki.efi
fi
"@ -replace "`r", ''

wsl --mount "\\.\PhysicalDrive$n" --bare | Out-Null
try {
    [IO.File]::WriteAllText((Join-Path $Boot 'copy-kernel.sh'), $copy)   # LF only: piping text into wsl adds CRs
    Invoke-Wsl @('bash', "$wslBoot/copy-kernel.sh") 2>&1 | Out-File (Join-Path $Logs 'kernel.log')
    if ($LASTEXITCODE -ne 0) { throw "Copying the kernel failed (exit $LASTEXITCODE). See $Logs\kernel.log." }
} finally {
    wsl --unmount "\\.\PhysicalDrive$n" | Out-Null
}
$uki = Join-Path $Boot 'uki.efi'
if (Test-Path $uki) {
    $limineCmdline = if (Test-Path (Join-Path $Boot 'cmdline')) { Get-Content (Join-Path $Boot 'cmdline') -Raw }
    Export-UkiSections $uki $Boot
    Remove-Item $uki
    # Limine's cmdline line overrides the one embedded in the UKI.
    if ($limineCmdline -and $limineCmdline.Trim()) { Set-Content (Join-Path $Boot 'cmdline') $limineCmdline -NoNewline }
}
foreach ($f in 'vmlinuz', 'initrd.img', 'cmdline') {
    if (-not (Test-Path (Join-Path $Boot $f))) { throw "No $f after reading the EFI partition. See $Logs\kernel.log." }
}

# --- 2. Adapt the kernel command line to the VM
$cmdline = (Get-Content (Join-Path $Boot 'cmdline') -Raw).Trim([char]0, ' ', "`n", "`r")
# resume*: a native hibernation image must never be resumed on VM hardware.
# quiet/splash/...: Plymouth has no display in the initramfs and would hide the LUKS prompt.
$drop = '^(resume(_offset)?=|quiet$|splash$|loglevel=|systemd\.show_status=|rd\.udev\.log_level=|vt\.global_cursor_default=)'
# ttyS0 last makes it /dev/console, which is where the LUKS prompt is printed.
$cmdline = (($cmdline -split '\s+' | Where-Object { $_ -notmatch $drop }) + 'plymouth.enable=0', 'console=tty0', 'console=ttyS0') -join ' '

# --- 3. Hand the whole disk to QEMU
Set-Disk -Number $n -IsOffline $true
try {
    $qemuArgs = @(
        '-machine', 'q35,accel=whpx', '-cpu', 'host', '-smp', "$($Config.Cpus)", '-m', $Config.Memory,
        '-device', "virtio-vga-gl,blob=on,hostmem=$($Config.GpuMemory),xres=$($Config.Width),yres=$($Config.Height)",
        '-display', 'sdl,gl=on,show-cursor=off,window-close=off',
        # aio=native is refused for Windows host devices; use the thread pool on its own iothread.
        '-object', 'iothread,id=io0',
        '-drive', "id=disk0,file=\\.\PhysicalDrive$n,format=raw,if=none,cache=none,aio=threads,werror=stop",
        '-device', 'virtio-blk-pci,drive=disk0,iothread=io0,num-queues=8',
        '-kernel', (Join-Path $Boot 'vmlinuz'),
        '-initrd', (Join-Path $Boot 'initrd.img'),
        '-append', "`"$cmdline`"",
        '-device', 'virtio-tablet-pci',
        '-netdev', "user,id=n0,hostfwd=tcp:127.0.0.1:$($Config.SshPort)-:22", '-device', 'virtio-net-pci,netdev=n0,romfile=',
        '-device', 'virtio-rng-pci',
        '-audiodev', 'sdl,id=snd', '-device', 'virtio-sound-pci,audiodev=snd',
        # No S3/S4: a suspended VM leaves a frozen window with no way back.
        '-global', 'ICH9-LPC.disable_s3=1', '-global', 'ICH9-LPC.disable_s4=1',
        '-chardev', "socket,id=ser0,host=127.0.0.1,port=$SerialPort,server=on,wait=off,logfile=$Logs\serial.log",
        '-serial', 'chardev:ser0',
        '-no-reboot', '-name', 'Omarchy'
    )
    $p = Start-Process $Qemu -ArgumentList $qemuArgs -PassThru -RedirectStandardError (Join-Path $Logs 'qemu-stderr.log')
    Send-LuksPassword $p
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { Write-Warning "QEMU exited with $($p.ExitCode); see $Logs\qemu-stderr.log" }
} finally {
    Set-Disk -Number $n -IsOffline $false
}
