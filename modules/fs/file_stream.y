// ============================================================================
// YI 标准库 —— fs/file_stream
//
// FileStream：文件字节流（实现 stream 包的 Stream 接口方法集）。
//   var fs = FileStream.open("a.txt")        // 只读（"rb"）
//   var fs = FileStream.create("b.txt")      // 覆盖写（"wb"）
//   var fs = FileStream.append("c.log")      // 追加（"ab"）
//   var fs = FileStream.readWrite("d.bin")   // 读写（"r+b"）
//
// 读写都走"块"语义：read(buf, size) 只读 size 字节，write(buf) 只写 buf 的长度，
// 因此大文件不会被整体读进内存。seek 支持 SEEK_SET/CUR/END（不支持定位时返回 -1）。
// 离开作用域时 deinit 会自动 close（幂等），也可以显式 close。
// ============================================================================

export class FileStream {
    var h: int = -1
    var path: string = ""
    var closed: bool = false

    init(p: string, mode: string) {
        this.path = p
        this.h = File.open(p, mode)
    }

    /* 只读打开 */
    static open(p: string): FileStream {
        return new FileStream(p, "rb")
    }

    /* 创建/覆盖写 */
    static create(p: string): FileStream {
        return new FileStream(p, "wb")
    }

    /* 追加写 */
    static append(p: string): FileStream {
        return new FileStream(p, "ab")
    }

    /* 读写打开（文件必须存在） */
    static readWrite(p: string): FileStream {
        return new FileStream(p, "r+b")
    }

    isOpen(): bool {
        return !this.closed && this.h > 0
    }

    /* 剩余长度（当前位置到文件尾；不可 seek 时返回 -1） */
    remaining(): int {
        if !this.isOpen() {
            return -1
        }
        var cur = File.seek(this.h, 0, SeekWhence.CURRENT)
        if cur < 0 {
            return -1
        }
        var end = File.seek(this.h, 0, SeekWhence.END)
        if end < 0 {
            return -1
        }
        File.seek(this.h, cur, SeekWhence.BEGIN)
        return end - cur
    }

    size(): int {
        if !this.isOpen() {
            return -1
        }
        var cur = File.seek(this.h, 0, SeekWhence.CURRENT)
        var end = File.seek(this.h, 0, SeekWhence.END)
        if cur >= 0 && end >= 0 {
            File.seek(this.h, cur, SeekWhence.BEGIN)
        }
        return end
    }

    read(buf: Buffer, size: int): int {
        if !this.isOpen() {
            buf.resize(0)
            return -1
        }
        buf.resize(size)
        var n = File.read(this.h, buf, size)
        if n < 0 {
            buf.resize(0)
            return -1
        }
        return n
    }

    write(buf: Buffer): int {
        if !this.isOpen() {
            return -1
        }
        return File.write(this.h, buf)
    }

    seek(offset: int, whence: int): int {
        if !this.isOpen() {
            return -1
        }
        return File.seek(this.h, offset, whence)
    }

    flush(): void {
        if this.isOpen() {
            File.flush(this.h)
        }
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        if this.h > 0 {
            File.close(this.h)
        }
        this.h = -1
    }

    deinit() {
        this.close()
    }
}

/* ------------------------------------------------------------ 便捷函数 */

/* 流式读取整个文件为文本 */
export function file_stream_readText(path: string, chunk: int): string {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return ""
    }
    var text = stream_readText(fs, chunk)
    fs.close()
    return text
}

/* 流式读取整个文件为 Buffer */
export function file_stream_readBuffer(path: string, chunk: int): Buffer {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return new Buffer()
    }
    var b = stream_readAll(fs, chunk)
    fs.close()
    return b
}

/* 一次性写出文本（内部按块写入，不拼大字符串） */
export function file_stream_writeText(path: string, text: string): int {
    var fs = FileStream.create(path)
    if !fs.isOpen() {
        return -1
    }
    var n = stream_writeText(fs, text)
    fs.close()
    return n
}

/* 追加文本到文件尾 */
export function file_stream_appendText(path: string, text: string): int {
    var fs = FileStream.append(path)
    if !fs.isOpen() {
        return -1
    }
    var n = stream_writeText(fs, text)
    fs.close()
    return n
}

/* 流式复制文件，返回复制的字节数（失败 -1） */
export function file_stream_copy(src: string, dst: string, chunk: int): int {
    var a = FileStream.open(src)
    if !a.isOpen() {
        return -1
    }
    var b = FileStream.create(dst)
    if !b.isOpen() {
        a.close()
        return -1
    }
    var n = stream_copy(a, b, chunk)
    b.close()
    a.close()
    return n
}

/* 流式读取所有行 */
export function file_stream_lines(path: string, chunk: int): Array<string> {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        var empty: Array<string> = []
        return empty
    }
    var lines = stream_lines(fs, chunk)
    fs.close()
    return lines
}

/* 读取文件前 n 行写回同一个文件（流式扫描，不整体载入） */
export function file_stream_head(path: string, n: int): int {
    return file_head(path, n)
}
