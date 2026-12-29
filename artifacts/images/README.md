# 系统镜像与 TF 卡

把 `BIOS.BIN` 和同一套系统的磁盘文件放在 FAT32 卡根目录。磁盘镜像是普通文件，**不要把 IMG 直接写到整张物理卡**。Windows 和 Linux 会修改各自的工作副本。换系统前先正常关机、断电并备份工作盘。

| 系统 | 卡根目录文件 | 初始镜像字节数 |
| --- | --- | ---: |
| FreeDOS | `BIOS.BIN`、`DISK486.IMG` | 44,660,224 |
| Linux | `BIOS.BIN`、`RW486.IMG` | 10,321,920 |
| Windows 95b | `BIOS.BIN`、`RW486.IMG` | 268,435,456 |

三套配置使用相同的 99,840 字节 BIOS，包含系统 BIOS、VGA ROM 和配置区。具体版本见 [SHA256SUMS](SHA256SUMS)。校验清单针对首次开机前的原始文件，使用后的可写盘会变化。仓库未附带 BIOS、系统安装介质、游戏或完整系统盘。

## Linux

从自备的 tomsrtbt 2.0.103 发行包中取出 `tomsrtbt.raw`，放入本地输入目录。以下示例使用仓库外的 `..\inputs`，可替换成其他目录。

```powershell
python -B scripts/make_linux.py ..\inputs
```

输出 `build/images/linux/RW486.IMG`。脚本从原始介质提取内核和 Minix 根文件系统，使用 [引导模板](../../boot/linux_tf.mbr) 构建从第一分区直接挂载的硬盘。关机前执行 `/off` 并确认只读。

## Windows 95b

准备与脚本哈希匹配的 `Windows95b_p9x-0.9.91.img.7z`，安装 7-Zip。两种生成方式选择一条，在干净的输出目录中运行。

```powershell
python -B scripts/make_win95.py ..\inputs
python -B scripts/make_win95.py ..\inputs --games
```

输出 `build/images/win95/RW486.IMG`。脚本使用工作副本修正启动兼容性，选择 FAT16 LBA、关闭启动图并让 WIN.COM 走兼容 486 的路径。未添加游戏的镜像 SHA-256 为 `64ec6137f1210b83fba5ea1163f44c16fe5d13334a9e2d591daf34c4de3e3b7a`。清单中的 Windows 校验值对应带游戏版本。

`--games` 还需要在输入目录放入两张自备 ISO。脚本将文件提取到 FAT16 分区并校验，未模拟光驱。完成后空余约 28.42 MiB。

| ISO | 在 Win+R 中运行过的程序 |
| --- | --- |
| `25 Win 95 Games.iso` | `C:\GAMES\CD1\PROGRAMS\BOG2\BOG.EXE` |
| `Best of Win '95 Games Volume 2 (Canada).iso` | `C:\GAMES\CD2\WINDOWS\DISK002\SJONGG95.EXE` |

若启动时出现 NE2000 提示可按 Enter，网络登录按 Esc。其他游戏可能需要安装、光驱或不同的显示模式。

## FreeDOS

使用已准备好的可启动 FAT16 硬盘镜像，命名为 `DISK486.IMG`。实机版本采用 733 柱面、7 磁头、每道 17 扇区，首分区从 LBA 17 开始。该版本只提供校验值，未提供从发行包制作相同磁盘的脚本。
