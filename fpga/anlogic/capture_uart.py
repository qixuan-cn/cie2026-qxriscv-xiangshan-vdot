#!/usr/bin/env python3
"""capture_uart.py —— 实时显示 VDot 上板自检的串口输出。

用法：python capture_uart.py [等待秒数=300] [抓取秒数=30] [日志文件] [期望文本]
流程：等 COM 口出现（优先 CH340）-> 115200 8N1 打开 -> 逐行实时打印（带经过时间）
      -> 结束后判定并存原始日志（若给了路径）。
提示：FPGA 在复位/下载后自动跑一遍；按 KEY1 可触发重跑。
"""
import sys
import time

import serial
from serial.tools import list_ports

WAIT_S = int(sys.argv[1]) if len(sys.argv) > 1 else 300
CAP_S = int(sys.argv[2]) if len(sys.argv) > 2 else 30
LOGFILE = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] not in ("-", "") else None
EXPECT = (sys.argv[4] if len(sys.argv) > 4 else "VDOT 24/24 OK").encode()

print(f"等待串口可用（最多 {WAIT_S}s，被其他程序占用时自动重试）...", flush=True)
port = None
ser = None
t0 = time.time()
warned = False
while time.time() - t0 < WAIT_S:
    ports = list(list_ports.comports())
    if ports:
        ch = [p for p in ports if p.vid == 0x1A86]   # 优先 CH340
        port = (ch or ports)[0].device
        try:
            ser = serial.Serial(port, 115200, timeout=0.2)
            break
        except serial.SerialException as e:
            if not warned:
                print(f"串口 {port} 暂时打不开（可能被串口助手等占用）：{e}\n"
                      f"请关闭占用程序，脚本会自动重试...", flush=True)
                warned = True
            ser = None
    time.sleep(1)
if ser is None:
    print("超时：没有可用串口。请把板卡 USB（CH340）接到电脑，并关闭占用串口的程序。")
    sys.exit(1)

print(f"串口 {port} @115200 8N1，实时抓取 {CAP_S}s（按 KEY1 可重跑）：", flush=True)
print("-" * 64, flush=True)
buf = b""
line = b""
t_start = time.time()
while time.time() - t_start < CAP_S:
    chunk = ser.read(256)
    if not chunk:
        continue
    buf += chunk
    for b in chunk:
        if b == 0x0A:
            print(f"[{time.time()-t_start:6.2f}s] {line.decode('utf-8', errors='replace')}", flush=True)
            line = b""
        else:
            line += bytes([b])
ser.close()
if line:
    print(f"[{time.time()-t_start:6.2f}s] {line.decode('utf-8', errors='replace')}", flush=True)
print("-" * 64, flush=True)

print(f"共收到 {len(buf)} 字节")
if LOGFILE:
    with open(LOGFILE, "wb") as f:
        f.write(buf)
    print(f"原始日志已存：{LOGFILE}")
if EXPECT in buf:
    n_fail = buf.count(b"FAIL")
    print(f">>> 判定：{EXPECT.decode()} —— 上板自检通过（逐条 FAIL 数={n_fail}）<<<")
elif b"VDOT" in buf or b"MLP" in buf:
    print(">>> 判定：收到消息但非期望文本，请检查逐条输出 <<<")
else:
    print(">>> 未收到消息：请按一次 KEY1 重跑，或检查接线 <<<")