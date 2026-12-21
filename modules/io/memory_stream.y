// ============================================================================
// YI 标准库 —— io/memory_stream
//
// MemoryStream：基于字节缓冲的内存流（可读可写、可 seek）。常用于：
//   * 把一段文本/字节当作流交给只接收 Stream 的 API
//   * 单元测试：不落盘即可验证流式编解码
//
// 语义：读位置 pos 与写入长度 len 分离；写入总是追加到尾部。
// 内部的 append 缓冲用可增长的 Buffer，对外 read/write 仍按 byte[] 收发。
// ============================================================================

export class MemoryStream {
    var buf: Buffer
    var pos: int = 0
    var closed: bool = false

    init() {
        this.buf = new Buffer()
    }

    static fromString(text: string): MemoryStream {
        var m = new MemoryStream()
        m.buf.writeString(text)
        return m
    }

    static fromBytes(b: byte[]): MemoryStream {
        var m = new MemoryStream()
        if b != nil {
            m.buf.appendBytes(b, 0, b.length)
        }
        return m
    }

    isOpen(): bool {
        return !this.closed
    }

    length(): int {
        return this.buf.length()
    }

    position(): int {
        return this.pos
    }

    /* 回到开头（不改变内容） */
    reset(): void {
        this.pos = 0
    }

    /* 追加内容（不移动读位置） */
    appendText(text: string): void {
        this.buf.writeString(text)
    }

    text(): string {
        return this.buf.textAt(0, this.buf.length())
    }

    read(buf: byte[]): int {
        if this.closed || buf == nil {
            return -1
        }
        var size = buf.length
        if size <= 0 {
            return 0
        }
        var avail = this.buf.length() - this.pos
        var n = size
        if avail < n {
            n = avail
        }
        if n <= 0 {
            return 0
        }
        memcpy(buf.data, this.buf.data + this.pos, n)
        this.pos += n
        return n
    }

    write(buf: byte[]): int {
        if this.closed || buf == nil {
            return -1
        }
        var n = buf.length
        this.buf.appendBytes(buf, 0, n)
        return n
    }

    seek(offset: int, whence: int): int {
        if this.closed {
            return -1
        }
        var base = 0
        if whence == SeekWhence.CURRENT {
            base = this.pos
        } else if whence == SeekWhence.END {
            base = this.buf.length()
        }
        var np = base + offset
        if np < 0 {
            np = 0
        }
        this.pos = np
        return np
    }

    flush(): void {
    }

    close(): void {
        this.closed = true
    }
}
