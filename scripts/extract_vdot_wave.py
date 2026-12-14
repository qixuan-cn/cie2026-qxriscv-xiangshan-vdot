#!/usr/bin/env python3
"""
从大 VCD 中提取 VDotUnit 核心信号，定位多条 vdot 写回 pdest/data 错位。
关注信号 ID（从 VCD header 确认）：
  io_in_valid=(va, src0=d]N, src1=h]N, in_fuOpType=B)`
  ctrlPipe_3_pdest=:j(, validPipe_3=McE
  io_out_valid=a8e, out_pdest=:j(, res_data=YM<
"""
import sys

VCD = sys.argv[1] if len(sys.argv) > 1 else 'build/vdot2_trace.vcd'
# 关注的信号 ID -> 名字
WATCH = {
    '(va': 'in_valid',      'x@e': 'in_ready/out_ready',
    'd]N': 'in_src0',       'h]N': 'in_src1',
    'B)`': 'in_fuOpType',   ':j(': 'pdest',
    'McE': 'validPipe_3',   'a8e': 'out_valid',
    'YM<': 'out_res_data',  'B)`': 'in_fuOpType',
    '{i(': 'pipe3_fuOpType',
}
events = []   # (time, name, value)
t = 0
in_header = True
with open(VCD, errors='replace') as f:
    for line in f:
        s = line.rstrip()
        if s.startswith('#'):
            t = int(s[1:])
            continue
        if s.startswith('$var'):
            continue
        if s.startswith('$end') or s.startswith('$scope') or s.startswith('$upscope'):
            continue
        # value change: 1-bit '0id'/'1id' or vector 'b1010 id'
        if not s or s[0] not in '01bBxXzZ':
            continue
        if s[0] in '01xXzZ':
            sid = s[1:]
            val = s[0]
        else:
            parts = s.split()
            if len(parts) < 2: continue
            val, sid = parts[0], parts[1]
        if sid in WATCH:
            events.append((t, WATCH[sid], val))

print(f'events: {len(events)}')
# 找出 out_valid=1 的时刻及其前后的 pdest/res_data
ov_times = [t for t, n, v in events if n == 'out_valid' and v == '1']
print(f'out_valid=1 count: {len(ov_times)}')
for ot in ov_times[:20]:
    window = [e for e in events if abs(e[0] - ot) <= 20000]
    pd = [e for e in window if e[1] == 'pdest']
    rd = [e for e in window if e[1] == 'out_res_data' and e[2] != '0']
    if pd or rd:
        print(f'--- t={ot} ---')
        for e in window:
            if e[1] in ('in_valid','in_src0','in_src1','pdest','out_res_data','pipe3_fuOpType'):
                print(f'  t={e[0]} {e[1]}={e[2][:40]}')
