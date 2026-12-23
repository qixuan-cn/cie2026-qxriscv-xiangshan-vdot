#!/usr/bin/env python3
"""capture_uart.py —— 实时显示 VDot 上板自检的串口输出。

用法：python capture_uart.py [等待秒数=300] [抓取秒数=30] [日志文件] [期望文本]
流程：等 COM 口出现（优先 CH340）-> 115200 8N1 打开 -> 逐行实时打印（带经过时间）
       -> 结束后判定并存原始日志（若给了路径）。
提示：FPGA 在复位/下载后自动跑一遍；按 KEY1 可触发重跑。
断电容忍：抓取中途拔 USB（串口消失）不会崩溃——自动回到等待循环，
       插回后继续抓（重连后抓 60s，足够上电自动一轮 + KEY1 重跑一轮）。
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
buf = b""
line = b""
t_wait0 = time.time()
deadline = t_wait0 + WAIT_S
warned = False
reconnected = False

while True:
    # ---- 等待/打开串口 ----
    while time.time() < deadline:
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

    cap_now = 60 if reconnected else CAP_S
    if not reconnected:
        print(f"串口 {port} @115200 8N1，实时抓取 {cap_now}s"
              f"（按 KEY1 可重跑；拔插 USB 自动重连）：", flush=True)
        print("-" * 64, flush=True)
    else:
        print(f"[{time.time()-t_wait0:6.2f}s] 串口重新出现（重新上电），"
              f"继续抓取 {cap_now}s：", flush=True)

    # ---- 抓取 ----
    t_start = time.time()
    line = b""
    disconnected = False
    while time.time() - t_start < cap_now:
        try:
            chunk = ser.read(256)
        except (serial.SerialException, OSError) as e:
            print(f"[{time.time()-t_start:6.2f}s] 串口断开（{e}）"
                  f"——板卡断电？等待重新上电...", flush=True)
            try:
                ser.close()
            except Exception:
                pass
            ser = None
            disconnected = True
            reconnected = True
            break
        if not chunk:
            continue
        buf += chunk
        for b in chunk:
            if b == 0x0A:
                print(f"[{time.time()-t_start:6.2f}s] "
                      f"{line.decode('utf-8', errors='replace')}", flush=True)
                line = b""
            else:
                line += bytes([b])
    if not disconnected:
        break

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