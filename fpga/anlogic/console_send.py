#!/usr/bin/env python3
"""console_send.py —— 给安路 FPGA 的 vdot 调试控制台（vdot_console_top）发指令并校验。

板卡：PotatoPie V4.3（EG4S20NG88），CH340 USB-UART，115200 8N1。
协议：`V <m> <vs1:32hex> <vs2:32hex>\n` -> `R <vd:32hex> OK|IL\n`
      `H\n` -> 帮助

用法：
  python console_send.py --demo                  # 3 模式 24 条随机+边界向量，与黄金模型比对
  python console_send.py --demo --n 64           # 每模式 64 条
  python console_send.py "V 0 000... 000..."     # 单条命令（原样发，打印响应）
  python console_send.py --port COM8 --demo      # 指定串口
  python console_send.py --interactive           # 交互（逐行输入命令）

黄金模型：tests/ref_vdot.py（与 NEMU / spike / 形式化平台同一份）。
"""
import argparse
import random
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tests"))
import ref_vdot as R  # noqa: E402

try:
    import serial
    from serial.tools import list_ports
except ImportError:                       # pragma: no cover
    print("需要 pyserial：pip install pyserial")
    raise


def open_port(name=None, wait=60):
    if name:
        return serial.Serial(name, 115200, timeout=0.5)
    t0 = time.time()
    while time.time() - t0 < wait:
        ports = list(list_ports.comports())
        ch = [p for p in ports if p.vid == 0x1A86]
        for p in (ch or ports):
            try:
                return serial.Serial(p.device, 115200, timeout=0.5)
            except serial.SerialException:
                continue
        time.sleep(1)
    raise SystemExit("找不到可用串口（把板卡 USB/CH340 接上，或用 --port 指定）")


def send_cmd(ser, line: str, timeout=3.0):
    """发一行命令，读回一行响应。"""
    ser.reset_input_buffer()
    ser.write((line.strip() + "\n").encode())
    t0 = time.time()
    buf = b""
    while time.time() - t0 < timeout:
        b = ser.read(1)
        if not b:
            continue
        if b == b"\n":
            return buf.decode("utf-8", errors="replace").strip()
        buf += b
    return buf.decode("utf-8", errors="replace").strip()


def hex128(v: int) -> str:
    return f"{v & ((1 << 128) - 1):032x}"


def parse_resp(resp: str):
    """'R <32hex> OK' -> (int, ok) ; 其他 -> (None, False)"""
    parts = resp.split()
    if len(parts) >= 3 and parts[0] == "R":
        try:
            return int(parts[1], 16), (parts[2] == "OK")
        except ValueError:
            return None, False
    return None, False


def golden(mode: int, vs1: int, vs2: int) -> int:
    if mode == 0:
        return R.ref_vdot(R.bytes_from_int(vs1)[:8], R.bytes_from_int(vs2)[:8])
    if mode == 1:
        return R.ref_vdot4x2(vs1, vs2)
    return R.ref_vtdot(vs1, vs2)


def rand_vec(rnd, mode):
    if mode == 0:
        a = [rnd.randint(-128, 127) for _ in range(8)]
        b = [rnd.randint(-128, 127) for _ in range(8)]
        v1 = sum((x & 0xFF) << (8 * i) for i, x in enumerate(a))
        v2 = sum((x & 0xFF) << (8 * i) for i, x in enumerate(b))
        return v1, v2
    if mode == 1:
        v1 = sum((rnd.randint(0, 15)) << (4 * i) for i in range(32))
        v2 = sum((rnd.randint(0, 15)) << (4 * i) for i in range(32))
        return v1, v2
    a = [rnd.randint(-128, 127) for _ in range(16)]
    v1 = sum((x & 0xFF) << (8 * i) for i, x in enumerate(a))
    v2 = sum(rnd.randint(0, 3) << (2 * i) for i in range(16))
    return v1, v2


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", nargs="*", help="原样发送的命令（如 'V 0 <hex> <hex>'）")
    ap.add_argument("--demo", action="store_true", help="跑 3 模式向量并与黄金模型比对")
    ap.add_argument("--n", type=int, default=8, help="--demo 每模式条数（默认 8）")
    ap.add_argument("--port", default=None)
    ap.add_argument("--interactive", action="store_true")
    a = ap.parse_args()

    ser = open_port(a.port)

    if a.cmd:
        print(send_cmd(ser, " ".join(a.cmd)))
        return 0

    if a.interactive:
        print("输入命令（V m <vs1:32hex> <vs2:32hex> / H），Ctrl-D 退出")
        for line in sys.stdin:
            if not line.strip():
                continue
            print(send_cmd(ser, line))
        return 0

    if a.demo:
        rnd = random.Random(20261223)
        npass = nfail = 0
        for mode in (0, 1, 2):
            for i in range(a.n):
                v1, v2 = rand_vec(rnd, mode)
                resp = send_cmd(ser, f"V {mode} {hex128(v1)} {hex128(v2)}")
                got, ok = parse_resp(resp)
                exp = golden(mode, v1, v2)
                good = ok and got == exp
                npass += good
                nfail += (not good)
                print(f"[{'PASS' if good else 'FAIL'}] m={mode} #{i} got={resp[:40]} exp={hex128(exp)[-16:]}")
        print(f"\nconsole demo: {npass}/{npass + nfail} PASS")
        return 0 if nfail == 0 else 1

    ap.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
