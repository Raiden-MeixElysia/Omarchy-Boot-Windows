# Omarchy-Boot-Windows

[English](README.md) | **简体中文**

在 Windows 上**直接启动你硬盘上已经装好的 Omarchy**，不用重启，不用重装，也不用复制系统镜像。

Omarchy 在一个窗口里运行，用的就是你实体机那块盘：同一个系统、同一份文件、同一套配置。关掉之后重启进原生 Omarchy，一切照旧。

- 图形走 VirGL，由宿主机的独立显卡加速（例如 RTX 4090），不是 CPU 软件渲染
- 支持 LUKS 全盘加密：首次输入一次密码，之后自动解锁
- Omarchy 升级内核后无需任何操作，每次启动都会从盘上重新读取内核
- 双击桌面图标即可启动，没有黑窗口，也没有 UAC 弹窗

> 本项目借用了 [Try Omarchy for Windows](https://github.com/omacom/try-omarchy-windows) 使用的 [WINQ-EMU](https://github.com/cmspam/winq-emu) 运行时（QEMU + 打过补丁的 WHPX + VirGL）。区别在于：官方项目运行的是它自带的试用镜像，本项目运行的是**你自己硬盘上的 Omarchy**。

---

## 目录

1. [原理](#原理)
2. [前提条件](#前提条件)
3. [快速开始](#快速开始)
4. [日常使用](#日常使用)
5. [配置项](#配置项)
6. [Omarchy 这边要知道的事](#omarchy-这边要知道的事)
7. [性能调优](#性能调优)
8. [常见问题](#常见问题)
9. [安全须知](#安全须知)
10. [卸载](#卸载)
11. [致谢](#致谢)

---

## 原理

```
┌────────────────────── Windows ──────────────────────┐
│                                                     │
│  Start-Omarchy.ps1                                  │
│   1. wsl --mount 物理盘 → 只读挂载 EFI 分区          │
│      按 limine.conf 的默认启动项复制内核             │
│   2. 得到 vmlinuz / initrd / cmdline                 │
│      （如果是 UKI，就先拆开它）                      │
│   3. 改写 cmdline（去掉休眠恢复、启动动画等）         │
│   4. 把磁盘设为“脱机”，Windows 不再碰它              │
│   5. 启动 QEMU：                                     │
│        -accel whpx   -cpu host                       │
│        -kernel/-initrd   直接加载内核                │
│        -drive \\.\PhysicalDriveN   整盘直通          │
│        virtio-vga-gl   VirGL → 宿主机显卡            │
│   6. 通过串口回答 LUKS 密码提示                      │
│   7. VM 关机 → 把磁盘恢复“联机”                      │
│                                                     │
└─────────────────────────────────────────────────────┘
```

为什么不直接用 UEFI 从盘上启动 Limine？

- WINQ-EMU 的作者实测过：用 EFI 启动会让 Vulkan 性能大幅下降。直接加载内核（`-kernel`）更快。
- 每次启动都按 **Limine 的默认启动项**重新读取内核。Omarchy 用过两种格式，脚本都支持：一种是 UKI（Unified Kernel Image，内核、initramfs 和启动参数打包在一个 `.efi` 文件里，脚本会把它拆开）；另一种是 `vmlinuz` 和 `initramfs` 分开存放，启动参数写在 `limine.conf` 里。所以升级 Omarchy（包括在 VM 里升级）之后，Windows 这边什么都不用改。

为什么不需要修改 Omarchy？

- Omarchy（Arch 的内核）把 `virtio_blk`、`virtio_pci`、`ahci`、PS/2 键盘、`simpledrm` 等驱动都**编译进了内核**，所以即使 initramfs 经过 `autodetect` 只保留了实体机的驱动，VM 里照样能找到磁盘。
- Omarchy 的 Hyprland 配置只在**检测到 NVIDIA 显卡时**才加载 NVIDIA 相关环境变量，VM 里不会误加载。

---

## 前提条件

| 项目 | 要求 |
| --- | --- |
| 系统 | Windows 10/11 x64，需要能开启 **Windows Hypervisor Platform**（Pro 及以上版本最省事） |
| CPU | 支持硬件虚拟化，BIOS 里已开启 VT-x / AMD-V |
| PowerShell | **PowerShell 7+**（`winget install Microsoft.PowerShell`） |
| WSL | WSL2，装有任意一个发行版（只用到 `mount`、`cp`、`wslpath`） |
| Omarchy | 装在一块**独立的物理盘**上（GPT + EFI 分区 + Limine），可以是 LUKS 加密的 |
| 显卡 | 推荐独立显卡。没有也能跑，只是会慢 |

> ⚠️ Omarchy **不能**和 Windows 装在同一块盘上。脚本会把整块盘交给虚拟机，并拒绝处理 Windows 系统盘。

---

## 快速开始

用**管理员身份**打开 PowerShell 7（`pwsh`）：

```powershell
git clone https://github.com/Raiden-MeixElysia/Omarchy-Boot-Windows
cd Omarchy-Boot-Windows
.\scripts\Setup-Omarchy.ps1
```

`Setup-Omarchy.ps1` 会依次完成：

1. 检查 Windows Hypervisor Platform。如果还没开启，它会帮你开启，然后提示你**重启 Windows，再运行一次**这个脚本。
2. 检查 WSL。
3. 列出所有“EFI 分区 + Linux 分区”的硬盘，让你选择 Omarchy 所在的那块。
4. 根据本机配置生成 `config.json`：CPU 核数默认取一半，内存取总量的三分之一且不超过 32G，GPU 显存 8G，分辨率 2560×1440。
5. 下载 WINQ-EMU 运行时并校验 SHA-256（`scripts\Install-Runtime.ps1`）。
6. 创建一个以最高权限运行的计划任务 `Omarchy VM`，并在桌面放一个 `Omarchy` 快捷方式。

然后**双击桌面上的 `Omarchy`**。第一次启动会弹出密码框，输入 LUKS 密码即可。解锁成功后，密码会用 Windows DPAPI 加密保存，以后启动自动解锁。

---

## 日常使用

- **启动**：双击桌面上的 `Omarchy`。
- **关机**：在 Omarchy 里面正常关机（`Super + Esc` → Shutdown）。窗口右上角的 X 被**故意禁用**了，直接关窗口等于拔电源。VM 关机后，脚本会自动把磁盘恢复联机。
- **重启**：在 Omarchy 里选重启会直接退出 VM（WHPX 的虚拟机内重启有 bug），双击图标再开一次就行。
- **切回原生 Omarchy**：VM 关机后，正常重启电脑进入 Omarchy 即可。
- **鼠标被窗口抓住时**：按 `Ctrl + Alt + G` 释放。

日志在 `logs\` 目录下：

| 文件 | 内容 |
| --- | --- |
| `serial.log` | 内核和 systemd 的串口输出（启动问题先看这个） |
| `qemu-stderr.log` | QEMU 报错 |
| `kernel.log` | 这次启动用的是哪个内核、哪种格式 |

---

## 配置项

`config.json` 由安装脚本生成，可以随时手动修改，下次启动生效。示例见 [`config.example.json`](config.example.json)。

| 键 | 默认值 | 说明 |
| --- | --- | --- |
| `DiskUniqueId` | 安装时选择 | 磁盘的 UniqueId，不受盘号变化影响 |
| `Cpus` | 逻辑核心数的一半 | 虚拟 CPU 数 |
| `Memory` | 内存的 1/3，最多 32G | 虚拟机内存 |
| `GpuMemory` | `8G` | VirGL 共享显存（`hostmem`） |
| `Width` / `Height` | `2560` / `1440` | 开机时的默认分辨率。拖动窗口改变大小后，分辨率也会跟着变 |
| `WslDistro` | `""` | 用哪个 WSL 发行版挂载 EFI 分区，留空表示默认发行版 |
| `RememberPassword` | `true` | 是否保存 LUKS 密码（DPAPI 加密） |
| `SerialPort` | `47123` | 串口在本机监听的端口，仅限 127.0.0.1 |
| `SshPort` | `2222` | 转发到 VM 22 端口的本机端口 |

---

## Omarchy 这边要知道的事

**1. 不要在休眠之后切换。** 如果原生 Omarchy 处于休眠状态，就不要启动这个 VM；VM 运行时也不要让它休眠。脚本已经从 VM 的启动参数里去掉了 `resume=`，但如果两边混用，同一个文件系统会被两套状态同时修改，可能导致数据损坏。

**2. 启动时屏幕是黑的，这是正常现象。** initramfs 里没有 virtio 显卡驱动，所以解锁 LUKS 这一步屏幕上没有任何显示（QEMU 会显示 “Display output is not active”）。密码由脚本通过串口自动输入。根分区解锁后加载 `virtio_gpu`，画面就出来了。

**3. 开机后的前一两分钟会比较慢。** 实体机上开机自启的服务（Docker/containerd、CI runner、各种自启应用）在 VM 里也都会启动，而 VM 的磁盘读取比原生慢。可以让这些服务只在实体机上运行：

```bash
# 在 Omarchy 里，对不需要在 VM 里跑的服务执行（以 containerd 为例）
sudo systemctl edit containerd.service
# 写入：
# [Unit]
# ConditionVirtualization=no
```

**4. SSH 进 VM。** VM 的 22 端口已经转发到 Windows 的 `127.0.0.1:2222`。但 Omarchy 默认开启了 ufw，会挡掉这个连接，需要在 Omarchy 里放行：

```bash
sudo ufw allow from 10.0.2.2 to any port 22 proto tcp
```

之后就能 `ssh -p 2222 你的用户名@127.0.0.1`。

**5. 想要 Vulkan 加速（Venus）的话**，在 Omarchy 里执行 `sudo pacman -S vulkan-virtio`，然后在 `Start-Omarchy.ps1` 的 `virtio-vga-gl` 参数后面加上 `,venus=on`。OpenGL（VirGL）不需要额外安装。

---

## 性能调优

用下面这个命令可以在 Hyprland 左上角显示帧率，方便对比效果：

```bash
hyprctl eval 'hl.config({ debug = { overlay = true } })'
```

| 方法 | 效果 |
| --- | --- |
| **降低分辨率** | 最有效。VirGL 每一帧都要在显卡和窗口之间来回拷贝，4K 下会明显吃力。默认的 2560×1440 是比较均衡的选择 |
| **关闭动画** | `hyprctl eval 'hl.config({ animations = { enabled = false } })'` |
| **加 CPU 和内存** | 修改 `config.json`。如果 VM 里 CPU 并不忙，加了也没什么用 |
| **只在实体机启动重服务** | 见上一节第 3 条 |
| **显示器接在独显上** | 如果 QEMU 用独显渲染、显示器却接在核显上，每一帧都要跨显卡拷贝一次 |

---

## 常见问题

<details>
<summary><b>QEMU 窗口一直是灰色或黑色，没有反应</b></summary>

先看 `logs\serial.log`：

- 最后一行是 `A password is required to access the root volume:`：说明在等密码。检查一下密码框是不是被其他窗口挡住了。
- 已经出现 `login:`：说明系统已经启动成功，画面应该很快会出来。如果只看到鼠标，按 `Super + Enter` 试试能不能打开终端。
</details>

<details>
<summary><b><code>AIO is not supported on Windows host devices</code></b></summary>

Windows 上直接读写物理盘时不能用 `aio=native`，脚本里用的是 `aio=threads` 加独立的 iothread。如果你自己改了磁盘参数，请改回来。
</details>

<details>
<summary><b>WSL 里没有网络（apt 下载失败，但 DNS 能解析）</b></summary>

这是 WSL 在 NAT 模式下的常见问题。在 `%USERPROFILE%\.wslconfig` 里加上：

```ini
[wsl2]
networkingMode=mirrored
```

然后执行 `wsl --shutdown`。本项目本身不需要 WSL 联网，只有在你手动往 WSL 里装软件时才会遇到这个问题。
</details>

<details>
<summary><b>密码输错，或者改了 LUKS 密码</b></summary>

如果保存的密码解锁失败，脚本会自动弹出密码框，输对后会覆盖旧密码。也可以直接删除仓库根目录下的 `luks.dat`。
</details>

<details>
<summary><b>脚本中途出错，磁盘一直处于“脱机”状态</b></summary>

用管理员身份运行 `Set-Disk -Number <盘号> -IsOffline $false`，或者在“磁盘管理”里右键该磁盘，选择“联机”。
</details>

<details>
<summary><b>我的 Omarchy 没有用 LUKS 加密</b></summary>

也能用。不会出现密码提示，脚本会直接启动系统。
</details>

<details>
<summary><b>WHPX: Failed to enable nested virtualization</b></summary>

这个错误出现在部分开启了完整 Hyper-V 功能的机器上。可以在 `Start-Omarchy.ps1` 里把 `q35,accel=whpx` 改成 `q35,accel=whpx,kernel-irqchip=off`。
</details>

---

## 安全须知

- **LUKS 密码**用 Windows DPAPI 加密后保存在 `luks.dat`，只有同一个 Windows 账号才能解密。也就是说，**能登录你 Windows 账号的人，就能解锁 Omarchy 盘**。如果不能接受，把 `config.json` 里的 `RememberPassword` 设为 `false`，然后删除 `luks.dat`。
- 串口（`47123`）和 SSH 转发（`2222`）都只监听 `127.0.0.1`，局域网里的其他设备访问不到。不过本机任何进程都可以连接串口，在 VM 启动阶段看到登录提示。
- 磁盘在 VM 运行期间处于“脱机”状态，Windows 不会同时写入。**不要**在 VM 运行时手动把它改回联机。
- `config.json`、`luks.dat`、`runtime/`、`boot/`、`logs/` 都已经写进 `.gitignore`，不会被提交到 Git。

---

## 卸载

```powershell
.\scripts\Uninstall-Omarchy.ps1
```

会删除计划任务、桌面快捷方式、保存的密码、配置文件、运行时和日志，**不会动 Omarchy 盘**。如果之前为了这个项目开启过 Windows Hypervisor Platform，想关掉的话可以执行 `Disable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform`。

---

## 致谢

- [Omarchy](https://omarchy.org)
- [Try Omarchy for Windows](https://github.com/omacom/try-omarchy-windows)：本项目的思路和许多 QEMU 参数都来自这里，`docs/FINDINGS.md` 非常值得一读
- [WINQ-EMU](https://github.com/cmspam/winq-emu)：带 VirGL/Venus 的 Windows QEMU
- [Chainfire 的 Windows GPU 研究](https://github.com/Chainfire/omarchy-windows-hyperv-gpu)

脚本以 [MIT](LICENSE) 协议发布。WINQ-EMU 运行时（QEMU、virglrenderer 等）各自遵循其原有的许可证，许可证文件在运行时的 `LICENSES/` 目录里。
