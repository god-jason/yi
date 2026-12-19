// 31 运行时容器：Buffer / Bytes / Event 与 Memory 原语
function main(): void {
    // Buffer：可增长字节缓冲
    var b = new Buffer()
    b.writeUint8(65)
    b.writeUint16(0x4243)
    b.writeUint32(0x11223344)
    b.writeString("YI")
    print("buffer len " + (string)b.length())
    print("u8 " + (string)b.getUint8(0))
    print("u16 " + (string)b.getUint16(1))
    print("u32 " + (string)b.getUint32(3))
    print("textAt " + b.textAt(7, 2))
    print("text len " + (string)b.text().length)

    b.setUint8(0, 66)
    print("patched " + (string)b.getUint8(0))
    b.resize(3)
    print("resized " + (string)b.length())
    b.clear()
    print("cleared " + (string)b.length())

    // Bytes：定长字节块
    var bytes = Bytes.fromString("YI")
    print("bytes len " + (string)bytes.length())
    print("byte0 " + (string)bytes.get(0) + " byte1 " + (string)bytes.get(1))
    bytes.set(0, 74)
    print("after set " + (string)bytes.get(0))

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
    var bags = new Map<string, Array<Buffer>>()
    var list: Array<Buffer> = []
    var buf2 = new Buffer()
    buf2.writeString("abc")
    list.add(buf2)
    bags.set("组", list)
    print("nested buffers " + (string)bags["组"].length)
    print("nested text " + bags["组"][0].text())
}
