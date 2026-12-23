# flash_td.tcl —— 把比特流烧进板载 SPI Flash（PROGRAM FLASH 模式），掉电不丢
#
# 前置：build_td.tcl 已生成 vdot_td_Runs/phy_1/vdot_td.bit；
#       AL-Link Mini 已接板卡 JTAG 且板卡已上电。
#
# 用法（必须 cd 到对应 build/td_anlogic* 目录）：
#   <TD安装目录>/bin/td_commands_prompt.exe flash_td.tcl
#
# 实测（2026-12-23，TD 5.6.4 + AL-Link Mini + PotatoPie V4.3 / EG4S20NG88）：
#   板载 Flash：Puya P25Q16H（JEDEC ID 85 60 15，2 MB，地址 0 起）。
#   download -mode PROGRAM_SPI 即 GUI 的 "PROGRAM FLASH" 模式：
#   读 Flash ID → 按 -sec（64KB 块）擦除 → 写入 bit 的二进制载荷。
#   烧完后 FPGA 掉电重上电会自动从 Flash 加载位流（MSPI 启动），无需 JTAG。
#
# 注意：download_td.tcl 的 JTAG 下载是易失的；本脚本用于常驻。
#       烧录后需给板卡断电重上电（拔插 USB）验证「上电自动运行」。
#       只烧地址 0 的一个镜像；换镜像重跑本脚本即可（先擦后写）。

import_device eagle_s20.db -package EG4S20NG88
download -bit vdot_td_Runs/phy_1/vdot_td.bit -mode PROGRAM_SPI -sec 64 -cable 0
puts "=== FLASH PROGRAM DONE ==="
# 回读校验（TD 原生 VERIFY FLASH：按位流生成比对向量，经 JTAG 读回 Flash 逐位比较）
download -mode verify_spi -bit vdot_td_Runs/phy_1/vdot_td.bit -cable 0
puts "=== FLASH VERIFY DONE ==="
exit