param(
  [string]$Compiler = 'C:\Keil_v5\ARM\ARMCLANG\bin'
)
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$out=Join-Path $root '..\build\ti486'
New-Item -ItemType Directory -Force $out | Out-Null
$hal=Join-Path $root 'vendor\Drivers\STM32F4xx_HAL_Driver'
$cmsis=Join-Path $root 'vendor\Drivers\CMSIS'
$device=Join-Path $cmsis 'Device\ST\STM32F4xx'
$usb=Join-Path $root 'vendor\Middlewares\ST\STM32_USB_Host_Library'
$inc=@("-I$root\src","-I$root\src\usb","-I$hal\Inc","-I$cmsis\Include","-I$device\Include","-I$usb\Core\Inc","-I$usb\Class\HID\Inc")
$sources=@("$root\src\ti486_main.c","$root\src\ti486_usb.c","$root\src\usb\usbh_conf.c","$root\src\usb\generic_hid.c","$root\src\fat32_ro.c","$device\Source\Templates\system_stm32f4xx.c")
foreach($name in @('hal','hal_rcc','hal_rcc_ex','hal_gpio','hal_cortex','hal_uart','hal_sd','hal_dma','hal_sram','hal_pwr','hal_pwr_ex','hal_flash','hal_flash_ex','ll_fmc','ll_sdmmc','hal_hcd','ll_usb')) { $sources+=Join-Path $hal "Src\stm32f4xx_$name.c" }
$sources+=Get-ChildItem "$usb\Core\Src\*.c","$usb\Class\HID\Src\*.c" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*template*' } | Select-Object -ExpandProperty FullName
$objects=@()
foreach($src in $sources){
  $obj=Join-Path $out (([IO.Path]::GetFileNameWithoutExtension($src))+'.o')
  & "$Compiler\armclang.exe" --target=arm-arm-none-eabi -mcpu=cortex-m4 -mfpu=none -mfloat-abi=soft -Oz -g -std=c11 -DSTM32F429xx -DUSE_HAL_DRIVER -DUSE_USB_FS @inc -c $src -o $obj
  if($LASTEXITCODE){ throw "Compile failed: $src" }
  $objects+=$obj
}
$startup=Join-Path $out 'startup.o'
& "$Compiler\armasm.exe" --cpu Cortex-M4 --fpu SoftVFP "$device\Source\Templates\arm\startup_stm32f429xx.s" -o $startup
if($LASTEXITCODE){ throw 'Startup failed' }
$objects+=$startup
& "$Compiler\armlink.exe" --cpu Cortex-M4 --fpu SoftVFP --scatter "$root\src\loader.sct" --map --list "$out\loader.map" @objects -o "$out\ti486_host.axf"
if($LASTEXITCODE){ throw 'Link failed' }
& "$Compiler\fromelf.exe" --bin --output "$out\ti486_host.bin" "$out\ti486_host.axf"
if($LASTEXITCODE){ throw 'BIN failed' }
Get-Item "$out\ti486_host.bin" | Select-Object Name,Length
