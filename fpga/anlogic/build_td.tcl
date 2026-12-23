# build_td.tcl —— 安路 TD 全流程：vdot_anlogic_top @ EG4S20NG88（PotatoPie V4.3）
#
# 实测环境：TD 5.6.4_Release_97.693（Windows，td_commands_prompt.exe）
# 前置：先运行 python3 fpga/anlogic/gen_td_project.py 生成本目录内容
#       （VDot.sv 副本 + 工程模板 vdot_td.al，含 program_b=gpio 器件设置）。
#
# 用法（必须 cd 到本目录，TD 按进程工作目录解析相对路径）：
#   cd build/td_anlogic
#   <TD安装目录>/bin/td_commands_prompt.exe build_td.tcl
#
# 产出：vdot_td_Runs/phy_1/vdot_td.bit（比特流）
#       vdot_td_Runs/phy_1/vdot_td_phy.area / .timing / .tsm（面积/时序报告）
#       vdot_td_Runs/syn_1/vdot_td_rtl.area / vdot_td_gate.area
#
# TD 5.6.4 实测注意事项：
# - open_project 用相对路径（绝对路径报 "does not exist"）。
# - launch_runs 前必须在本会话 import_device，否则生成的 run 脚本里
#   import_device 参数为空，综合会失败。
# - 不要用 reset_runs：它会导致 run 结束后产物（db/报告）被清理，
#   只剩 best_result 里的比特流。
# - run 已完成时直接 launch_runs 会报 "Runs need to be reset first"；
#   在 open_project 之前删除 vdot_td_Runs 目录即可让 TD 按全新工程重跑，
#   且全部产物保留（open_project 时从 run 目录读取 run 状态）。

file delete -force vdot_td_Runs

open_project vdot_td.al
import_device eagle_s20.db -package EG4S20NG88

launch_runs syn_1 -jobs 4
wait_run syn_1
launch_runs phy_1 -jobs 4
wait_run phy_1

puts "=== TD FLOW DONE ==="
close_project
exit