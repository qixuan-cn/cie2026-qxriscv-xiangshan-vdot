#!/usr/bin/env python3
"""按作用域提取 VCD 中指定模块的信号（解决同名信号 ID 复用问题）。"""
import sys

VCD = sys.argv[1] if len(sys.argv) > 1 else 'build/vdot2_full.vcd'
TARGET = sys.argv[2] if len(sys.argv) > 2 else 'Vdot'
WANT = sys.argv[3].split(',') if len(sys.argv) > 3 else [
    'io_in_valid','io_in_bits_ctrl_fuOpType','io_in_bits_ctrlPipe_3_fuOpType',
    'io_in_bits_ctrlPipe_3_pdest','io_in_bits_validPipe_3',
    'io_in_bits_data_src_0','io_in_bits_data_src_1',
    'io_in_bits_dataPipe_3_src_0','io_in_bits_dataPipe_3_src_1',
    'io_out_valid','io_out_bits_ctrl_pdest','io_out_bits_res_data']

stack = []
id2name = {}   # id -> name (only inside target scope)
name2id = {}
in_hdr = True
events = []
t = 0

with open(VCD, errors='replace') as f:
    for line in f:
        s = line.strip()
        if not s:
            continue
        if s.startswith('$scope'):
            stack.append(s.split()[2])
            continue
        if s.startswith('$upscope'):
            stack.pop()
            continue
        if s.startswith('$var'):
            p = s.split()
            if len(p) >= 6 and stack and stack[-1] == TARGET:
                name = p[4]
                sid = p[3]
                if name in WANT:
                    id2name[sid] = name
                    name2id[name] = sid
            continue
        if s.startswith('$enddefinitions'):
            in_hdr = False
            continue
        if s[0] == '#':
            t = int(s[1:])
            continue
        if in_hdr:
            continue
        if s[0] in 'bB':
            parts = s.split()
            if len(parts) < 2:
                continue
            val, sid = parts[0][1:], parts[1]
            if sid in id2name:
                events.append((t, id2name[sid], val))
        elif s[0] in '01xXzZ':
            sid = s[1:]
            if sid in id2name:
                events.append((t, id2name[sid], s[0]))

print(f'scope={TARGET} matched {len(name2id)} signals: {sorted(name2id)}')
print(f'events: {len(events)}')
for tt, name, val in events:
    v = val if len(val) <= 40 else val[:40] + '...'
    print(f't={tt:>10} {name:34} {v}')
