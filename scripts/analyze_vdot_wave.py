#!/usr/bin/env python3
"""
分析 VDotUnit 波形：从 VCD 里提取 vdot 相关信号，定位 pdest/data 错位。

用法：python3 scripts/analyze_vdot_wave.py <vcd-file>
"""
import sys, re

def parse_vcd(path):
    sigs = {}       # id -> (name, width)
    values = {}     # (time, id) -> value
    cur_time = 0
    with open(path, errors='replace') as f:
        for line in f:
            line = line.strip()
            if line.startswith('$var'):
                p = line.split()
                # $var wire 8 ! name [7:0] $end
                if len(p) >= 5:
                    wid = int(p[2])
                    sid = p[3]
                    name = p[4]
                    sigs[sid] = (name, wid)
            elif line.startswith('#'):
                cur_time = int(line[1:])
            elif line and line[0] in '01xz':
                # 格式: 0! 或 b101 !
                m = re.match(r'([01xz]+)(\S+)', line)
                if m:
                    values[(cur_time, m.group(2))] = m.group(1)
    return sigs, values

def main():
    if len(sys.argv) < 2:
        print('usage: analyze_vdot_wave.py <vcd>'); sys.exit(1)
    sigs, vals = parse_vcd(sys.argv[1])
    print(f'signals: {len(sigs)}, values: {len(vals)}')
    keys = [k for k, v in sigs.items() if any(
        s in v[0].lower() for s in ['pdest', 'res_data', 'out_valid', 'out_ready', 'src_0', 'src_1', 'fuoptype'])];
    print('=== relevant signals ===');
    for k in keys[:80]:
        print(f'  {sigs[k][0]}  (id={k}, w={sigs[k][1]})')
    times = sorted(set(t for t, _ in vals.keys()))
    print(f'=== {len(times)} time points; VDotUnit activity ===');
    # 只打印有 out.valid 变化或 res.data 非 0 的时刻
    for t in times[:200]:
        row = []
        for k in keys:
            v = vals.get((t, k))
            if v and any(c == '1' for c in v):
                row.append(f'{sigs[k][0]}={v}')
        if row:
            print(f't={t}: ' + ' '.join(row[:6]))

if __name__ == '__main__':
    main()
