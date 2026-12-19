#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
崩溃地址定位工具（读取 yi 编译器生成的 .dbg 调试信息）

用法：
  python tools/yi_addr2line.py <可执行文件或 .dbg 文件> <地址> [更多地址...]
  gdb -batch -ex run -ex "info registers rip" ./prog.exe | python tools/yi_addr2line.py prog.exe

地址可以是：
  * 绝对虚拟地址（gdb 里的 0x140001f91，PE 默认基址 0x140000000）
  * RVA（Windows 事件查看器 / WER 报告的 "异常偏移"，如 0x1f91）

.dbg 格式（由 compiler/yi.y 的 writeDbgFiles 生成）：
  # YI DEBUG 1 / IMAGEBASE 0x... / FILE <idx> <路径> / SYM 0x<va> <名字> / LINE 0x<va> <文件idx> <行>
"""
import re
import sys


def load_dbg(path):
    if not path.lower().endswith(".dbg"):
        import os
        path = os.path.splitext(path)[0] + ".dbg"
    base = 0
    files = {}
    syms = []
    lines = []
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for raw in f:
            ln = raw.strip()
            if not ln or ln.startswith("#"):
                continue
            p = ln.split(" ")
            if p[0] == "IMAGEBASE":
                base = int(p[1], 16)
            elif p[0] == "FILE" and len(p) >= 3:
                files[int(p[1])] = " ".join(p[2:])
            elif p[0] == "SYM" and len(p) >= 3:
                syms.append((int(p[1], 16), " ".join(p[2:])))
            elif p[0] == "LINE" and len(p) >= 4:
                lines.append((int(p[1], 16), int(p[2]), int(p[3])))
    syms.sort()
    lines.sort()
    return base, files, syms, lines


def lookup(base, files, syms, lines, addr):
    if addr < base:
        addr += base
    fn = None
    for a, name in syms:
        if a <= addr:
            fn = (a, name)
        else:
            break
    src = None
    for a, fi, ln in lines:
        if a <= addr:
            src = (a, fi, ln)
        else:
            break
    out = "0x%x" % addr
    if fn:
        out += "  %s+0x%x" % (fn[1], addr - fn[0])
    else:
        out += "  <未知函数>"
    if src:
        f = files.get(src[1], "<文件%d>" % src[1])
        out += "  %s:%d" % (f, src[2])
    return out


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    base, files, syms, lines = load_dbg(sys.argv[1])
    args = sys.argv[2:]
    if not args:
        # 从 stdin 里抽取地址（可直接管道 gdb / WER 输出）
        args = re.findall(r"0x[0-9a-fA-F]{4,16}", sys.stdin.read())
    if not args:
        print("没有地址可解析")
        return 1
    for a in args:
        try:
            v = int(a, 16)
        except ValueError:
            continue
        print(lookup(base, files, syms, lines, v))
    return 0


if __name__ == "__main__":
    sys.exit(main())
