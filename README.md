# Ti486

在 **Ti60F225 DemoBoard V4** 上运行 ao486，搭配 STM32F429 扩展板、TF 硬盘镜像、USB 键鼠和 HDMI 显示器。已在实机启动 FreeDOS、Linux 2.2.20ext3 和 Windows 95b。

[扩展板原理图（PDF）](docs/SCH_Schematic1_2026-09-26.pdf) · [准备 TF 卡](artifacts/images/README.md) · [编译与接线](docs/build.md) · [文件校验](artifacts/SHA256SUMS) · [第三方来源](licenses/README.md)

## 选择一套系统

每行是经过实机验证的一组文件。卡根目录还需放置匹配的 `BIOS.BIN`。系统镜像和 BIOS 由使用者自行提供，参见[镜像说明](artifacts/images/README.md)。

| 系统 | Ti60 位流 | STM32 应用 | 卡上的磁盘文件 | 已验证功能 |
| --- | --- | --- | --- | --- |
| Windows 95b | [win95.bit](artifacts/bitstreams/win95.bit) | [win95.bin](artifacts/firmware/win95.bin) | `RW486.IMG` | 640×480 16 色桌面、键盘、鼠标、四位并行读盘、两款游戏启动 |
| Linux 2.2 | [linux.bit](artifacts/bitstreams/linux.bit) | [linux.bin](artifacts/firmware/linux.bin) | `RW486.IMG` | 从 `/dev/hda1` 挂载可写 Minix，vi 编辑，断电后读回文件 |
| FreeDOS | [freedos.bit](artifacts/bitstreams/freedos.bit) | [freedos.bin](artifacts/firmware/freedos.bin) | `DISK486.IMG` | 彩色命令行、键盘和 640×480 16 色彩条 |

[FPGA 源码](fpga) 和 [STM32 源码](stm32) 对应 Windows 95b 并行读盘版。Linux 与 FreeDOS 各保留一套实机可用的预编译文件。

## 启动

1. 先备份卡上的数据和 STM32 原固件。用 ST-Link 将所选应用写到 STM32F429 的 `0x08000000`，只擦除应用涉及的扇区，写入后校验。同一版本无需反复烧写。
2. 使用 FAT32 卡，把 BIOS 和所选系统的磁盘文件复制到卡根目录。实测为 32 GB 卡、16 KiB 簇。安全弹出后断电插卡。
3. 连接扩展板、USB1 键盘、USB2 鼠标、HDMI 和 FTDI 下载口。用 Windows PowerShell 在项目根目录运行以下命令。第一条只检查文件，第二条在上电后立即执行。

```powershell
.\scripts\load.ps1 -System win95 -CheckOnly
.\scripts\load.ps1 -System win95
```

`System` 可选 `win95`、`linux`、`freedos`。脚本使用 Efinity 2026.1 经 JTAG 配置 FPGA SRAM，掉电后需重新加载。FreeDOS 在下载后复位 STM32。如果错过启动握手且系统尚未运行，可接好 ST-Link，添加 `-ResetHost` 参数。不要在系统运行或写盘时重新下载。

Windows 从开始菜单关机，等安全关机提示再断电。Linux 执行 `/off`，确认 `/dev/root / minix ro` 并返回命令行后再断电。

## 工作原理

```text
USB 键鼠 ── STM32F429 ── UART ────── Ti60 · PS/2 控制器 ── ao486
TF 卡  ─── SDIO ──┘   └─ FMC / LVDS ── IDE 扇区缓存 ──────┘
                                        DDR3 主存 · VGA → HDMI
```

- STM32 解析 FAT32，按扇区访问固定长度的磁盘文件。Windows 版用四位链路返回读数据，CRC 校验通过后才交给 IDE。传输异常时丢弃未完成的扇区并尝试从串口重读。写入继续走串口，包含写后回读。
- Windows 启动期间忙时采样约 188 KiB/s，串口对照约 43 KiB/s。两次采样窗口分别为 6 秒和 11 秒。最后一次实机记录有 21,025 次读和 3,248 次成功写请求，其中 1,221 次内容相同。记录到的错误与重试均为零。
- 文本模式使用 DDR 帧缓冲。640×480 16 色模式从 VGA 四个位面逐行取数。256 色、其他显示模式、声卡和物理网口尚未完成。偶发 USB 枚举失败时，先检查扩展板供电和连接。

## 目录

| 路径 | 内容 |
| --- | --- |
| [fpga](fpga) | Efinity 项目、引脚、时序约束、ao486 和板级 RTL |
| [stm32](stm32) | USB Host、TF、串口和 FMC 应用，附编译所需的驱动 |
| [boot](boot) | Linux 启动扇区源码与可用的 512 字节引导模板 |
| [scripts](scripts) | DDR3 导入、磁盘生成、文件校验与 JTAG 加载 |
| [artifacts](artifacts) | 分类保存的位流、固件、镜像说明与 SHA-256 |

本项目保留 [GPLv3](LICENSE)。第三方组件的版权声明和各自条款见[来源说明](licenses/README.md)。
