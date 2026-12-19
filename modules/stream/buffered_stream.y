// ============================================================================
// YI 标准库 —— stream/buffered_stream
//
// 装饰流：把任意 Stream 包一层缓冲，减少底层 read/write 次数。
//   BufferedReader  : 预读一块（定长 byte[]），按需切片返回
//   BufferedWriter  : 累积到阈值再写底层（内部 Buffer），flush() 强制写出
// 两者都实现完整的 Stream 方法集，可继续被别的装饰流包裹。
// ============================================================================

export class BufferedReader {
    var inner: Stream
    var cache: byte[]
    var pos: int = 0
    var filled: int = 0
    var cap: int = 8192
    var eof: bool = false
    var closed: bool = false

    init(inner: Stream, size: int = 8192) {
        this.inner = inner
        if size > 0 {
            this.cap = size
        }
        this.cache = new byte[](this.cap)
    }

    isOpen(): bool {
        return !this.closed && this.inner != nil
    }

    /* 确保缓冲里有数据；返回可用字节数（0 = EOF） */
    fill(): int {
        var avail = this.filled - this.pos
        if avail > 0 {
            return avail
        }
        if this.eof || this.closed {
            return 0
        }
        var n = this.inner.read(this.cache, this.cap)
        if n <= 0 {
            this.eof = true
            this.pos = 0
            this.filled = 0
            return 0
        }
        this.pos = 0
        this.filled = n
        return n
    }

    read(buf: byte[], size: int): int {
        if this.closed || buf == nil {
            return -1
        }
        var avail = this.fill()
        if avail <= 0 || size <= 0 {
            return 0
        }
        var n = size
        if avail < n {
            n = avail
        }
        rt_memcpy(buf.data, this.cache.data + this.pos, n)
        this.pos += n
        return n
    }

    write(buf: byte[]): int {
        return this.inner.write(buf)
    }

    seek(offset: int, whence: int): int {
        /* 缓冲失效：丢弃已预读的部分，位置交给底层流 */
        this.pos = 0
        this.filled = 0
        this.eof = false
        return this.inner.seek(offset, whence)
    }

    flush(): void {
        this.inner.flush()
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        this.inner.close()
    }
}

export class BufferedWriter {
    var inner: Stream
    var buf: Buffer
    var cap: int = 8192
    var closed: bool = false

    init(inner: Stream, size: int = 8192) {
        this.inner = inner
        this.buf = new Buffer()
        if size > 0 {
            this.cap = size
        }
    }

    isOpen(): bool {
        return !this.closed && this.inner != nil
    }

    write(buf: byte[]): int {
        if this.closed || buf == nil {
            return -1
        }
        var n = buf.length
        this.buf.appendBytes(buf, 0, n)
        if this.buf.length() >= this.cap {
            this.flush()
        }
        return n
    }

    flush(): void {
        if this.buf.length() <= 0 {
            return
        }
        var n = this.buf.length()
        var all = this.buf.toArray()
        var done = 0
        while done < n {
            var part = all.slice(done, n - done)
            var w = this.inner.write(part)
            if w <= 0 {
                break
            }
            done += w
        }
        this.buf.clear()
    }

    read(buf: byte[], size: int): int {
        return this.inner.read(buf, size)
    }

    seek(offset: int, whence: int): int {
        this.flush()
        return this.inner.seek(offset, whence)
    }

    close(): void {
        if this.closed {
            return
        }
        this.flush()
        this.closed = true
        this.inner.close()
    }
}
