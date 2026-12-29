# 编译与硬件接口

## 板卡

使用 Ti60F225 DemoBoard V4 和配套的 STM32F429 扩展板。扩展板通过板间连接器与 FPGA 通信。接线和电平请对照 [扩展板原理图（PDF）](SCH_Schematic1_2026-09-26.pdf) 和 [FPGA 引脚文件](../fpga/ddr_demo_ti60.peri.xml)。

原理图第 1 页是 QTE 转接座、Micro SD、USB 接口和 LVDS 驱动电路，第 2 页是 STM32F429ZIT6 最小系统及引脚连接。

| 接口 | 连接 |
| --- | --- |
| TF 卡 | STM32 SDIO，PC8–PC11 为数据，PC12 为时钟，PD2 为命令。固件使用 6 MHz 单线模式 |
| 串口 | STM32 USART3，PD8、PD9，500 kbaud，用于启动、读写请求、写数据与键鼠 |
| 并行读 | FMC D0–D3 经差分驱动到 Ti60，低半字节在前。PD5 为 NWE，FPGA 侧接 GPIOL_04 |
| 显示与输入 | 主板 HDMI 输出，扩展板两个 USB Host 口连接键盘及三键鼠标 |

## FPGA

使用 Efinity 2026.1，目标 Ti60F225，I3。DDR3 控制器为开发板配套 IP。用自备的 V4 完整资料包导入，或指定解压后的 `08_ti60f225_soc_demo/09_Ti60F225_co_debug_demo/rtl/ddr3_controller` 目录。脚本只导入清单中匹配的 13 个文件，未匹配时停止。导入的厂商文件由 Git 忽略。

```powershell
python -B scripts/import_ddr3.py "D:\kits\Ti60F225_DemoBoard_v4完整资料包.zip"
python -B scripts/check.py --require-ip
```

用 Efinity 打开 [ddr_demo_ti60.xml](../fpga/ddr_demo_ti60.xml)，或在 PowerShell 中执行以下命令。

```powershell
Push-Location fpga
try {
    & 'C:\Efinity\2026.1\bin\efx_run.bat' ddr_demo_ti60 --prj --family Titanium -d Ti60F225 --flow compile --output_dir build
    if ($LASTEXITCODE) { throw 'Efinity compile failed' }
} finally {
    Pop-Location
}
```

顶层为 `ddr3_example_top`，CPU 和外设集成源码在 [ti486_soc_all.v](../fpga/rtl/ao486/ti486_soc_all.v)。保留同目录的引脚文件、SDC 和 DDR3 参数。项目采用 TIMING_2，开启 beneficial skew。

发布的 Windows 位流实测使用 60,497 / 60,800 XLR 和 254 / 256 RAM。六组同域时钟最终建立、保持裕量最小值分别为 0.325 ns 和 0.026 ns。精简后的工程已通过综合，去除注释及厂商保护区后的可见网表与实测版本一致。未用精简工程重新完成布局布线或上板，重新构建时需要检查自己的最终时序报告。

## STM32

Windows 下使用 Keil ARM Compiler 6，默认路径为 `C:\Keil_v5\ARM\ARMCLANG\bin`，可通过 `-Compiler` 指定其他安装目录。

```powershell
.\stm32\build.ps1
Get-FileHash build/ti486/ti486_host.bin,artifacts/firmware/win95.bin
```

已在独立目录编译并确认固件与发布的 `win95.bin` 逐字节一致。编译脚本不会烧写设备。使用其他编译器版本可能导致哈希变化。

## 工具与校验

生成镜像和校验文件使用 Python 3.9 或更新版本。`python -B scripts/check.py` 检查预编译文件与工程输入，缺少 DDR3 时会提示导入。若本地目录含有 `freedos`、`linux` 和 `win95` 三个子目录及其初始 TF 文件，可使用 `--images 路径` 核对完整镜像。需要重新生成 Linux 引导模板时，可在装有 GNU binutils 的 Linux 或 WSL 环境中执行以下命令。

```sh
mkdir -p build
as --32 boot/linux.S -o build/linux.o
ld -m elf_i386 -Ttext 0x7c00 --oformat binary build/linux.o -o build/linux.mbr
cmp build/linux.mbr boot/linux_tf.mbr
```
