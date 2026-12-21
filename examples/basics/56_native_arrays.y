// 56 原生数组：byte[] / int[] / type[n]
//
//   var buf: byte[] = new uint8[8]    // 紧凑 1 字节元素，长度在 new 时确定
//   var fx: int[4] = new int[4]       // 定长写法（初始长度 4）
//   buf.length / buf.cap              // 长度与容量（长度不可变）
//   a + b                             // 拼接：直接产生新数组，原数组不变
//   map / filter / reduce / slice / join

import "bytes"

function sumOf(xs: byte[]): int {
    var total = 0
    for v in xs {
        total += v
    }
    return total
}

function main(): void {
    // 定长分配的字节缓冲：逐元素写入
    var buf: byte[] = new uint8[8]
    print("len " + (string)buf.length + " cap " + (string)buf.cap)
    var i = 0
    while i < buf.length {
        buf[i] = i * 10
        i += 1
    }
    print("buf3 " + (string)buf[3] + " sum " + (string)sumOf(buf))

    // 定长 int[]：字面量 + 下标读写
    var fx: int[4] = [7, 8, 9, 10]
    fx[0] = 1
    print("fx " + fx.join(",") + " len " + (string)fx.length)

    // 拼接：+ 与 concat 都产生新数组
    var a: int[] = [1, 2, 3]
    var b: int[] = [4, 5]
    var c = a + b
    print("a+b " + c.join(",") + " len " + (string)c.length)
    print("a 不变 " + a.join(",") + " b 不变 " + b.join(","))
    print("concat " + a.concat(b).join("-"))

    // 高阶方法（回调按数值处理）
    print("map " + a.map(function(v: int): int { return v * v }).join(","))
    print("filter " + c.filter(function(v: int): bool { return v > 2 }).join(","))
    print("reduce " + (string)c.reduce(0, function(x: int, y: int): int { return x + y }))
    c.foreach(function(v: int): void { print("  each " + (string)v) })
    print("slice " + c.slice(1, 3).join(",") + " has4 " + (string)c.contains(4))

    // 字符串元素（8 字节引用）
    var names: string[] = ["alice", "bob"]
    print("names " + names.join("|") + " " + names[1])

    // 字节缓冲与文本互换（长度不变）
    var txt: byte[] = bytes.from("hello")
    print("text " + txt.text() + " len " + (string)txt.length)
    print("head " + txt.textAt(0, 2))
    var empty: byte[] = new byte[](0)
    print("empty " + (string)empty.length)
}
