# Omarchy-Boot-Windows

**English** | [简体中文](README.zh-CN.md)

Boot **the Omarchy install that already lives on your disk** from inside Windows. You don't reboot, reinstall or copy an image.

Omarchy runs in a window on the same physical disk your PC boots natively. It's the same system, the same files and the same config. Shut the window down, reboot into native Omarchy, and everything is exactly where you left it.

- Graphics go through VirGL to your host GPU (an RTX 4090, say) instead of CPU software rendering.
- LUKS full-disk encryption works. You type the password once and later boots unlock automatically.
- Kernel updates need nothing from you, because the kernel is read fresh from the disk on every boot.
- You start it by double-clicking a desktop icon. There's no console window and no UAC prompt.

> This project reuses the [WINQ-EMU](https://github.com/cmspam/winq-emu) runtime (QEMU + patched WHPX + VirGL) that [Try Omarchy for Windows](https://github.com/omacom/try-omarchy-windows) ships. The difference is what gets booted: the official app runs its own trial image, and this project runs **your own Omarchy disk**.

---

## Contents

1. [How it works](#how-it-works)
2. [Requirements](#requirements)
3. [Quick start](#quick-start)
4. [Everyday use](#everyday-use)
5. [Configuration](#configuration)
6. [Notes for the Omarchy side](#notes-for-the-omarchy-side)
7. [Performance tuning](#performance-tuning)
8. [Troubleshooting](#troubleshooting)
9. [Security](#security)
10. [Uninstall](#uninstall)
11. [Credits](#credits)

---

## How it works

```
┌────────────────────── Windows ──────────────────────┐
│                                                     │
│  Start-Omarchy.ps1                                  │
│   1. wsl --mount the disk → mount the EFI partition │
│      read-only, follow limine.conf's default entry  │
│      and copy that kernel                           │
│   2. Kernel + initramfs + cmdline as they are, or   │
│      split a UKI (a PE file) into the same three    │
│   3. Rewrite cmdline (drop hibernation resume,      │
│      boot splash, ...)                              │
│   4. Take the disk offline so Windows leaves it     │
│      alone                                          │
│   5. Start QEMU:                                    │
│        -accel whpx   -cpu host                      │
│        -kernel/-initrd   direct kernel boot         │
│        -drive \\.\PhysicalDriveN   whole-disk       │
│        virtio-vga-gl   VirGL → host GPU             │
│   6. Answer the LUKS prompt over the serial console │
│   7. VM powers off → bring the disk back online     │
│                                                     │
└─────────────────────────────────────────────────────┘
```

**Why not boot Limine through UEFI?**

- The WINQ-EMU author measured that EFI boot badly hurts Vulkan performance. Direct kernel boot (`-kernel`) is faster.
- The kernel is read fresh on every boot from whatever **Limine's default entry** points to. Omarchy has shipped two layouts and both work: a UKI (Unified Kernel Image: kernel, initramfs and command line in one `.efi`, which the script splits) and a separate `vmlinuz` + `initramfs` with the command line in `limine.conf`. Updating Omarchy, including inside the VM, needs no change on the Windows side.

**Why doesn't Omarchy need changes?**

- Omarchy's (Arch's) kernel has `virtio_blk`, `virtio_pci`, `ahci`, the PS/2 keyboard and `simpledrm` **built in**. Even with an initramfs trimmed by `autodetect` to your real hardware, the VM still finds its disk.
- Omarchy's Hyprland config loads its NVIDIA environment variables **only when an NVIDIA GPU is detected**, so they stay off inside the VM.

---

## Requirements

| Item | Requirement |
| --- | --- |
| OS | Windows 10/11 x64 that can enable **Windows Hypervisor Platform** (Pro or higher is easiest) |
| CPU | Hardware virtualization (VT-x / AMD-V) enabled in firmware |
| PowerShell | **PowerShell 7+** (`winget install Microsoft.PowerShell`) |
| WSL | WSL2 with any distribution (only `mount`, `cp` and `wslpath` are used) |
| Omarchy | Installed on its **own physical disk** (GPT + EFI partition + Limine). LUKS encryption is fine |
| GPU | A discrete GPU is recommended. It works without one, only slower |

> ⚠️ Omarchy must **not** share a disk with Windows. The script hands the whole disk to the VM and refuses to touch the Windows system disk.

---

## Quick start

In an **elevated** PowerShell 7 (`pwsh`):

```powershell
git clone https://github.com/Raiden-MeixElysia/Omarchy-Boot-Windows
cd Omarchy-Boot-Windows
.\scripts\Setup-Omarchy.ps1
```

`Setup-Omarchy.ps1` does the following in order:

1. Checks Windows Hypervisor Platform. If it's off, the script turns it on and asks you to **reboot Windows and run it again**.
2. Checks WSL.
3. Lists the disks that have an EFI partition and a Linux partition, and lets you pick your Omarchy disk.
4. Writes `config.json` sized to your machine. The defaults are half your logical CPUs, a third of your RAM capped at 32G, 8G of GPU memory and 2560×1440.
5. Downloads the WINQ-EMU runtime and verifies its SHA-256 (`scripts\Install-Runtime.ps1`).
6. Registers an elevated scheduled task `Omarchy VM` and puts an `Omarchy` shortcut on your desktop.

Then **double-click `Omarchy` on the desktop**. The first boot asks for your LUKS password. Once it unlocks, the password is saved encrypted with Windows DPAPI and later boots unlock on their own.

---

## Everyday use

- **Start:** double-click `Omarchy` on the desktop.
- **Shut down:** shut down from inside Omarchy (`Super + Esc` → Shutdown). The window's X button is **disabled on purpose**, because closing the window would be like pulling the power cord. When the VM powers off, the script brings the disk back online.
- **Reboot:** choosing reboot inside Omarchy exits the VM (in-guest reboot wedges WHPX). Double-click the icon again.
- **Go back to native Omarchy:** shut the VM down, then reboot your PC into Omarchy as usual.
- **Mouse stuck in the window:** press `Ctrl + Alt + G`.

Logs are in `logs\`:

| File | Contents |
| --- | --- |
| `serial.log` | Kernel and systemd serial output (check this first for boot problems) |
| `qemu-stderr.log` | QEMU errors |
| `kernel.log` | Which kernel this boot used and its layout |

---

## Configuration

`config.json` is written by setup. You can edit it at any time and the change takes effect on the next boot. See [`config.example.json`](config.example.json).

| Key | Default | Meaning |
| --- | --- | --- |
| `DiskUniqueId` | chosen at setup | The disk's UniqueId, which stays the same when disk numbers change |
| `Cpus` | half your logical CPUs | Virtual CPUs |
| `Memory` | a third of RAM, at most 32G | Guest RAM |
| `GpuMemory` | `8G` | VirGL shared memory (`hostmem`) |
| `Width` / `Height` | `2560` / `1440` | Resolution at boot. Resizing the window still changes it |
| `WslDistro` | `""` | WSL distribution used to mount the EFI partition. Empty means the default distribution |
| `RememberPassword` | `true` | Save the LUKS password (DPAPI) |
| `SerialPort` | `47123` | Local port of the serial console, bound to 127.0.0.1 only |
| `SshPort` | `2222` | Local port forwarded to the VM's port 22 |

---

## Notes for the Omarchy side

**1. Don't switch while hibernated.** Never boot the VM while native Omarchy is hibernated, and don't hibernate inside the VM. The script already strips `resume=` from the VM's command line, but mixing the two lets two different system states write to the same filesystem, which can corrupt it.

**2. A black screen during boot is normal.** The initramfs has no virtio display driver, so nothing appears on screen while LUKS is being unlocked (QEMU shows "Display output is not active"). The script types the password over the serial console for you. Once root is unlocked, `virtio_gpu` loads and the picture appears.

**3. The first minute or two after boot is slow.** Every service that starts on your real machine also starts in the VM: Docker/containerd, CI runners, autostart apps. VM disk reads are slower than native, so they pile up. You can keep heavy services to bare metal only:

```bash
# Inside Omarchy, for each service you don't want in the VM (containerd as an example)
sudo systemctl edit containerd.service
# add:
# [Unit]
# ConditionVirtualization=no
```

**4. SSH into the VM.** The VM's port 22 is forwarded to `127.0.0.1:2222` on Windows. Omarchy ships with ufw enabled, which drops that connection, so allow it inside Omarchy:

```bash
sudo ufw allow from 10.0.2.2 to any port 22 proto tcp
```

Then `ssh -p 2222 your-user@127.0.0.1` works.

**5. Vulkan (Venus).** Install it inside Omarchy with `sudo pacman -S vulkan-virtio`, then add `,venus=on` after the `virtio-vga-gl` options in `Start-Omarchy.ps1`. OpenGL (VirGL) needs nothing extra.

---

## Performance tuning

To compare settings, show a frame-rate overlay in the top-left corner of Hyprland:

```bash
hyprctl eval 'hl.config({ debug = { overlay = true } })'
```

| What | Effect |
| --- | --- |
| **Lower the resolution** | The biggest win. VirGL copies every frame between the GPU and the window, and at 4K that hurts. The 2560×1440 default is a good balance |
| **Turn off animations** | `hyprctl eval 'hl.config({ animations = { enabled = false } })'` |
| **More CPUs / RAM** | Edit `config.json`. If the guest CPU is idle, this won't help |
| **Keep heavy services off the VM** | See note 3 above |
| **Plug the monitor into the discrete GPU** | If QEMU renders on the dGPU but the monitor is on the iGPU, every frame crosses adapters |

---

## Troubleshooting

<details>
<summary><b>The QEMU window stays gray or black</b></summary>

Check `logs\serial.log`:

- If the last line is `A password is required to access the root volume:`, the VM is waiting for the password. Make sure the password dialog isn't hidden behind another window.
- If you can see `login:`, the system is up and the picture should follow shortly. If you only see a mouse cursor, try `Super + Enter` to open a terminal.
</details>

<details>
<summary><b><code>AIO is not supported on Windows host devices</code></b></summary>

Raw physical disks on Windows can't use `aio=native`. The script uses `aio=threads` with a dedicated iothread. If you changed the disk options yourself, change them back.
</details>

<details>
<summary><b>No network inside WSL (apt fails although DNS resolves)</b></summary>

This is a common WSL problem in NAT mode. Add this to `%USERPROFILE%\.wslconfig`:

```ini
[wsl2]
networkingMode=mirrored
```

Then run `wsl --shutdown`. This project doesn't need WSL networking; you only hit this when installing packages into WSL yourself.
</details>

<details>
<summary><b>Wrong password, or you changed your LUKS password</b></summary>

If the saved password fails, a password dialog appears, and the correct password replaces the old one. You can also delete `luks.dat` in the repository root.
</details>

<details>
<summary><b>The script failed and the disk is stuck offline</b></summary>

Run `Set-Disk -Number <n> -IsOffline $false` as administrator, or right-click the disk in Disk Management and choose Online.
</details>

<details>
<summary><b>My Omarchy isn't encrypted</b></summary>

That works too. There's no password prompt and the system boots straight away.
</details>

<details>
<summary><b>WHPX: Failed to enable nested virtualization</b></summary>

This happens on some machines with the full Hyper-V feature set. In `Start-Omarchy.ps1`, change `q35,accel=whpx` to `q35,accel=whpx,kernel-irqchip=off`.
</details>

---

## Security

- **The LUKS password** is stored in `luks.dat`, encrypted with Windows DPAPI so that only the same Windows account can decrypt it. That means **anyone who can sign in to your Windows account can unlock your Omarchy disk**. If that's not acceptable, set `RememberPassword` to `false` in `config.json` and delete `luks.dat`.
- The serial console (`47123`) and the SSH forward (`2222`) listen on `127.0.0.1` only, so other devices on your network can't reach them. Any local process can still connect to the serial console and see the login prompt while the VM is booting.
- The disk is offline in Windows while the VM runs, so Windows never writes to it at the same time. **Don't** bring it back online by hand while the VM is running.
- `config.json`, `luks.dat`, `runtime/`, `boot/` and `logs/` are in `.gitignore` and never get committed.

---

## Uninstall

```powershell
.\scripts\Uninstall-Omarchy.ps1
```

This removes the scheduled task, the desktop shortcut, the saved password, the config, the runtime and the logs. It **never touches the Omarchy disk**. If you enabled Windows Hypervisor Platform only for this project and want it off, run `Disable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform`.

---

## Credits

- [Omarchy](https://omarchy.org)
- [Try Omarchy for Windows](https://github.com/omacom/try-omarchy-windows). The approach and many QEMU options come from here, and its `docs/FINDINGS.md` is well worth reading.
- [WINQ-EMU](https://github.com/cmspam/winq-emu), QEMU for Windows with VirGL/Venus
- [Chainfire's Windows GPU work](https://github.com/Chainfire/omarchy-windows-hyperv-gpu)

The scripts are released under the [MIT](LICENSE) license. The WINQ-EMU runtime (QEMU, virglrenderer and others) keeps its own licenses, which are in the runtime's `LICENSES/` folder.
