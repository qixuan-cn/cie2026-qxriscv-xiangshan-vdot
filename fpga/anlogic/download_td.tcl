# download_td.tcl —— 经 JTAG 把比特流下载到 PotatoPie V4.3（EG4S20NG88）
#
# 前置：build_td.tcl 已生成 vdot_td_Runs/phy_1/vdot_td.bit；
#       AL-Link Mini 已接板卡 JTAG 且板卡已上电。
#
# 用法（必须 cd 到 build/td_anlogic）：
#   <TD安装目录>/bin/td_commands_prompt.exe download_td.tcl
#
# 实测（2026-12-23，TD 5.6.4 + AL-Link Mini）：
#   read_device_id -cable 0 → EAGLE_S20_QFN88（先验链路可用此命令）
#   download 约 9–11 s，完成后设计自动 POR→自检→UART 打印 "VDOT 24/24 OK"。
#
# 注意：JTAG 下载是易失的，断电丢失；需常驻请烧 SPI Flash（TD Programmer
#       的 PROGRAM FLASH 模式，或 program_spi 命令）。

import_device eagle_s20.db -package EG4S20NG88
download -mode jtag -bit vdot_td_Runs/phy_1/vdot_td.bit -cable 0
puts "=== DOWNLOAD DONE ==="
exit