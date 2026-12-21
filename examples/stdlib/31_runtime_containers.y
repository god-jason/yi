// 31 运行时容器：byte[] / Buffer / Event 与 Memory 原语

import "bytes"

function main(): void {
    // byte[]：原生字节数组（1 字节元素，长度不可变）
    var b: byte[] = new byte[](6)
    b[0] = 65
    b[1] = 0x43
    b[2] = 0x42
    b[3] = 0x44
    b[4] = 89
    b[5] = 73
    print("buffer len " + (string)b.length)
    print("u8 " + (string)b.getUint8(0))
    print("u16 " + (string)(b.getUint8(1) + b.getUint8(2) * 256))
    print("textAt " + b.textAt(4, 2))
    print("text len " + (string)b.text().length)

    b.setUint8(0, 66)
    print("patched " + (string)b.getUint8(0))
    var head = b.slice(0, 3)
    print("slice len " + (string)head.length)
    var none: byte[] = new byte[](0)
    print("empty len " + (string)none.length)

    // Buffer：可增长的字节缓冲（拼接/输出用）
    var acc = new Buffer()
    acc.writeString("ab")
    acc.writeUint8(99)
    print("buffer " + acc.text() + " / " + (string)acc.length())

    // Event：单线程信号
    var ev = new Event()
    print("isSet " + (string)ev.isSet())
    ev.set()
    print("after set " + (string)ev.isSet())
    ev.reset()
    print("after reset " + (string)ev.isSet())
    ev.set()
    print("waitTimeout " + (string)ev.waitTimeout(5))

    // Error：错误对象
    var err = Error.of("示例错误")
    print("error message " + err.message())

    // 容器嵌套与装箱
    var bags = new Map<string, Vector<byte[]>>()
    var list: Vector<byte[]> = []
    var buf2: byte[] = bytes.from("abc")
    list.add(buf2)
    bags.set("组", list)
    print("nested buffers " + (string)bags["组"].length)
    print("nested text " + bags["组"][0].text())
}
