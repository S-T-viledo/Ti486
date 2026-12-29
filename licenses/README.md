# 第三方来源和声明

根目录的 [LICENSE](../LICENSE) 保留仓库的 GPLv3 声明。以下组件有各自的来源、版权声明和使用条款。请同时保留各文件原有声明。

| 组件 | 来源 |
| --- | --- |
| ao486 及相关外设 | [ao486_MiSTer](https://github.com/MiSTer-devel/ao486_MiSTer/tree/5144cb2c2d6d56d793587c978fa643569ec71801) · [上游许可说明](ao486_MiSTer.txt)。集成 RTL 保留 Aleksander Osman、Alexey Melnikov 等原始版权声明 |
| Tang 版移植参考 | [486tang](https://github.com/nand2mario/486tang/tree/b3de0a803cd44b61f482872df3546e604b8edf01) · [BSD 3-Clause](486tang.txt) |
| HDMI 输出 | Sameer Puri 的 [hdl-util/hdmi](https://github.com/hdl-util/hdmi)，使用 [MIT 许可](hdmi-MIT.txt)，接口已适配 Ti60 |
| ARM CMSIS | [CMSIS](../stm32/vendor/Drivers/CMSIS/LICENSE.txt) 和 [STM32F4 设备文件](../stm32/vendor/Drivers/CMSIS/Device/ST/STM32F4xx/LICENSE.txt) |
| STM32F4 HAL | [HAL 驱动许可说明](../stm32/vendor/Drivers/STM32F4xx_HAL_Driver/LICENSE.txt) |
| STM32 USB Host | [ST 软件许可 SLA0044](../stm32/vendor/Middlewares/ST/STM32_USB_Host_Library/LICENSE.txt)。该部分使用 ST 自有条款，供 STM32 器件使用，未改授根目录的 GPLv3 |
| DDR3 控制器和 FIFO | Elitestek / Efinix 开发板资料包，使用[导入工具](../scripts/import_ddr3.py)在本地准备，仓库不含厂商控制器源码 |

STM32 应用适配了板上两个 USB Host、TF 访问和 FMC 链路。镜像准备脚本仅处理本地提供的介质。
