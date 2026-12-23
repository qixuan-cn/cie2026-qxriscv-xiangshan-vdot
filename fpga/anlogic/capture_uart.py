#!/usr/bin/env python3
"""capture_uart.py —— 等待 CH340 串口出现并抓取 VDot 自检输出。

用法：python capture_uart.py [等待秒数=300] [抓取秒数=15]
流程：等 COM 口出现 -> 115200 8N1 打开 -> 抓取指定秒数 -> 打印文本。
提示：FPGA 只在复位后发一次消息；串口接好后按一次 KEY1(P83) 触发重跑。
"""
import sys
import time

import serial
from serial.tools import list_ports

WAIT_S = int(sys.argv[1]) if len(sys.argv) > 1 else 300
CAP_S = int(sys.argv[2]) if len(sys.argv) > 2 else 15

print(f"等待串口出现（最多 {WAIT_S}s）...", flush=True)
port = None
t0 = time.time()
while time.time() - t0 < WAIT_S:
    ports = list(list_ports.comports())
    if ports:
        # 优先 CH340（VID 1A86）
        ch = [p for p in ports if p.vid == 0x1A86]
        port = (ch or ports)[0].device
        break
    time.sleep(1)
if port is None:
    print("超时：未发现任何串口。请把板卡 USB（CH340）接到电脑。")
    sys.exit(1)

print(f"发现串口 {port}，115200 8N1 打开，抓取 {CAP_S}s（期间可按 KEY1 触发重跑）...", flush=True)
ser = serial.Serial(port, 115200, timeout=0.5)
buf = b""
t1 = time.time()
while time.time() - t1 < CAP_S:
    buf += ser.read(256)
ser.close()

print(f"共收到 {len(buf)} 字节")
print("文本:", buf.decode("utf-8", errors="replace"))
print("HEX :", buf.hex(" "))
if b"VDOT 24/24 OK" in buf:
    print(">>> 判定：VDOT 24/24 OK —— 上板自检通过 <<<")
elif b"VDOT" in buf:
    print(">>> 判定：收到 VDOT 消息但非 24/24 OK，请检查 <<<")
else:
    print(">>> 未收到 VDOT 消息：请按一次 KEY1 重跑，或检查接线 <<<")