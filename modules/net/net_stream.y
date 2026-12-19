// ============================================================================
// YI 标准库 —— net/net_stream
//
// NetStream：TCP 连接的字节流（实现 stream 包的 Stream 接口方法集）。
//   var st = NetStream.connect("127.0.0.1", 8080)
//   var st = NetStream.fromSocket(sock)     // 复用 Net.listen/accept 得到的套接字
//   st.write(buf)                           // 写出缓冲区的全部字节（处理部分写）
//   st.read(buf, n)                         // 读至多 n 字节；0 = 对端关闭
//   st.close()                              // 关闭（幂等）
//
// TCP 不可定位：seek 恒返回 -1。close 之后套接字不可再用。
// ============================================================================

export class NetStream {
    var s: int = -1
    var closed: bool = false
    var host: string = ""
    var port: int = 0

    init(sock: int) {
        this.s = sock
    }

    static connect(host: string, port2: int): NetStream {
        var st = new NetStream(Net.connect(host, port2))
        st.host = host
        st.port = port2
        return st
    }

    static fromSocket(sock: int): NetStream {
        return new NetStream(sock)
    }

    isOpen(): bool {
        return !this.closed && this.s >= 0
    }

    read(buf: Buffer, size: int): int {
        if !this.isOpen() {
            buf.resize(0)
            return -1
        }
        buf.resize(size)
        var n = net_recv_bytes(this.s, buf.data, size)
        if n < 0 {
            buf.resize(0)
            return -1
        }
        buf.resize(n)
        return n
    }

    write(buf: Buffer): int {
        if !this.isOpen() || buf == nil {
            return -1
        }
        var n = buf.length()
        if n <= 0 {
            return 0
        }
        var done = 0
        while done < n {
            var k = net_send_bytes(this.s, buf.data + done, n - done)
            if k <= 0 {
                return -1
            }
            done += k
        }
        return done
    }

    seek(offset: int, whence: int): int {
        return -1
    }

    flush(): void {
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        if this.s >= 0 {
            net_close(this.s)
        }
        this.s = -1
    }
}

/* ------------------------------------------------------------ 便捷函数 */

/* 一次写出文本，返回写出的字节数（失败 -1） */
export function net_stream_writeText(st: NetStream, text: string): int {
    var b = new Buffer()
    b.writeString(text)
    return st.write(b)
}

/* 读恰好 n 字节（对端提前关闭则返回已读部分）；二进制协议用 */
export function net_stream_readExact(st: NetStream, n: int): string {
    var out = new Buffer()
    var tmp = new Buffer()
    var left = n
    while left > 0 {
        var want = left
        if want > 8192 {
            want = 8192
        }
        var got = st.read(tmp, want)
        if got <= 0 {
            break
        }
        out.appendBytes(tmp, 0, got)
        left = left - got
    }
    return out.textAt(0, out.length())
}

/* 读一个字节；对端关闭返回 -1 */
export function net_stream_readByte(st: NetStream): int {
    var one = new Buffer()
    var n = st.read(one, 1)
    if n <= 0 {
        return -1
    }
    return one.getUint8(0)
}

/* 读一行（\n 结束，去掉行尾 \r），适合行协议。
 * 这里自带实现，net 包因此不依赖 stream 包（NetStream 只是"结构上"满足 Stream）。 */
export function net_stream_readLine(st: NetStream): string {
    var one = new Buffer()
    var out = new Buffer()
    var n = st.read(one, 1)
    while n > 0 {
        var c = one.getUint8(0)
        if c == 10 {
            break
        }
        out.writeUint8(c)
        if out.length() >= 1048576 {
            break
        }
        n = st.read(one, 1)
    }
    var line = out.textAt(0, out.length())
    if line.endsWith("\r") {
        return line.substring(0, line.length - 1)
    }
    return line
}

/* 读到对端关闭，返回全部文本 */
export function net_stream_readText(st: NetStream, chunk: int): string {
    var size = chunk
    if size <= 0 {
        size = 8192
    }
    var out = new Buffer()
    var tmp = new Buffer()
    var n = st.read(tmp, size)
    while n > 0 {
        out.appendBytes(tmp, 0, n)
        n = st.read(tmp, size)
    }
    return out.textAt(0, out.length())
}
