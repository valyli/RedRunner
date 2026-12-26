#!/usr/bin/env python3
"""mulberry32 参考实现（和 JS 常见版本逐位一致），用来核对 GDScript / C# 两边的输出。
用法: mulberry32_ref.py [seed] [n]"""
import sys

def imul(a, b):
    return (a * b) & 0xFFFFFFFF

class Mulberry32:
    def __init__(self, seed):
        self.a = seed & 0xFFFFFFFF
    def next_u32(self):
        self.a = (self.a + 0x6D2B79F5) & 0xFFFFFFFF
        t = self.a
        t = imul(t ^ (t >> 15), t | 1)
        t ^= (t + imul(t ^ (t >> 7), t | 61)) & 0xFFFFFFFF
        return (t ^ (t >> 14)) & 0xFFFFFFFF
    def next01(self):
        return self.next_u32() / 4294967296.0

if __name__ == '__main__':
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else 78
    n = int(sys.argv[2]) if len(sys.argv) > 2 else 10
    r = Mulberry32(seed)
    for i in range(n):
        u = r.next_u32()
        print(i, u, repr(u / 4294967296.0))
