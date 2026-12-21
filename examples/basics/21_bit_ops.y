// 21 位运算：掩码、置位、清零、翻转、统计位、十六进制输出


import "core"

function bitCount(v: int): int {
    var n = v
    var c = 0
    while n != 0 {
        c += n & 1
        n = n >> 1
    }
    return c
}

function main(): void {
    var flags = 0
    flags = flags | (1 << 0)
    flags = flags | (1 << 3)
    flags = flags | (1 << 5)
    print("flags " + (string)flags + " hex " + core.str_hex(flags, 2))

    print("第 3 位 " + (string)((flags >> 3) & 1))
    print("第 2 位 " + (string)((flags >> 2) & 1))

    flags = flags & ~(1 << 3)
    print("清除第 3 位后 " + (string)flags + " hex " + core.str_hex(flags, 2))

    flags = flags ^ (1 << 5)
    print("翻转第 5 位后 " + (string)flags)

    print("置位判断 has bit3 " + (string)((flags & (1 << 3)) != 0))
    print("置位判断 has bit0 " + (string)((flags & (1 << 0)) != 0))

    var x = 0xF0
    print("0xF0 = " + (string)x)
    print("左移 1 " + (string)(x << 1))
    print("右移 4 " + (string)(x >> 4))
    print("按位取反 " + (string)(~x))
    print("与 0x0F " + (string)(x & 0x0F))
    print("或 0x0F " + (string)(x | 0x0F))

    print("popcount(255) " + (string)bitCount(255))
    print("popcount(1024) " + (string)bitCount(1024))
    print("popcount(0xAAAAAAAA) 低 16 位 " + (string)bitCount(0xAAAA))

    // 二进制字符串
    var v = 37
    var bin = ""
    var i = 7
    while i >= 0 {
        bin = bin + (string)((v >> i) & 1)
        i -= 1
    }
    print("37 的 8 位二进制 " + bin)
}
