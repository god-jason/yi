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
        this.h = rt_file_open(p, mode)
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
        var cur = rt_file_seek(this.h, 0, SeekWhence.CURRENT)
        if cur < 0 {
            return -1
        }
        var end = rt_file_seek(this.h, 0, SeekWhence.END)
        if end < 0 {
            return -1
        }
        rt_file_seek(this.h, cur, SeekWhence.BEGIN)
        return end - cur
    }

    size(): int {
        if !this.isOpen() {
            return -1
        }
        var cur = rt_file_seek(this.h, 0, SeekWhence.CURRENT)
        var end = rt_file_seek(this.h, 0, SeekWhence.END)
        if cur >= 0 && end >= 0 {
            rt_file_seek(this.h, cur, SeekWhence.BEGIN)
        }
        return end
    }

    read(buf: byte[], size: int): int {
        if !this.isOpen() || buf == nil {
            return -1
        }
        if size <= 0 {
            return 0
        }
        /* 只写数据区，不修改数组长度（原生数组长度不可变） */
        return rt_file_read_into(this.h, buf, size)
    }

    write(buf: byte[]): int {
        if !this.isOpen() {
            return -1
        }
        return rt_file_write(this.h, buf)
    }

    seek(offset: int, whence: int): int {
        if !this.isOpen() {
            return -1
        }
        return rt_file_seek(this.h, offset, whence)
    }

    flush(): void {
        if this.isOpen() {
            rt_file_flush(this.h)
        }
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        if this.h > 0 {
            rt_file_close(this.h)
        }
        this.h = -1
    }

    deinit() {
        this.close()
    }
}

/* ------------------------------------------------------------ 便捷函数 */

/* 流式读取整个文件为文本 */
export function file_stream_read_text(path: string, chunk: int): string {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return ""
    }
    var text = stream_read_text(fs, chunk)
    fs.close()
    return text
}

/* 流式读取整个文件为字节数组 */
export function file_stream_read_bytes(path: string, chunk: int): byte[] {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return new byte[](0)
    }
    var b = stream_read_all(fs, chunk)
    fs.close()
    return b
}

/* 一次性写出文本（内部按块写入，不拼大字符串） */
export function file_stream_write_text(path: string, text: string): int {
    var fs = FileStream.create(path)
    if !fs.isOpen() {
        return -1
    }
    var n = stream_write_text(fs, text)
    fs.close()
    return n
}

/* 追加文本到文件尾 */
export function file_stream_append_text(path: string, text: string): int {
    var fs = FileStream.append(path)
    if !fs.isOpen() {
        return -1
    }
    var n = stream_write_text(fs, text)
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
export function file_stream_lines(path: string, chunk: int): Vector<string> {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        var empty: Vector<string> = []
        return empty
    }
    var lines = stream_lines(fs, chunk)
    fs.close()
    return lines
}

/* 读取文件前 n 行写回同一个文件：见 file_ext.y 的 file_head / file_head_sync */
