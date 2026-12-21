// ============================================================================
// YI 标准库 —— net/tcp
//
// TCP 监听器与连接（IPv4），数据收发统一用 NetStream（字节流）。
//
// 阻塞接口（async 接口暂时移除，以后另行设计）：
//   var st = tcp_connect_sync("127.0.0.1", 8080)   // 连接
//   var c = l.acceptSync()                         // 等待连接
//
//   var l = new TcpListener(0, 8)          // 0 端口 = 让系统分配
//   if l.isOpen() {
//       var port = l.port()               // 实际端口
//       var st = l.acceptSync()           // 阻塞等待一个连接 → NetStream
//       st.write(buf) / st.read(buf)
//       st.close()
//       l.close()
//   }
//
// 平台实现：net_windows.y（ws2_32）/ net_linux.y / net_none.y。
// ============================================================================

import "bytes"

export class TcpListener {
    var s: int = -1
    var closed: bool = false
    var hint: int = 0

    init(port: int, backlog: int) {
        this.hint = port
        this.s = net_listen(port, backlog)
    }

    isOpen(): bool {
        return !this.closed && this.s >= 0
    }

    /* 实际监听端口（bind 到 0 端口时由系统分配） */
    port(): int {
        if !this.isOpen() {
            return this.hint
        }
        var p = net_local_port(this.s)
        if p <= 0 {
            return this.hint
        }
        return p
    }

    /* 阻塞等待一个连接（同步）；失败返回 nil */
    acceptSync(): NetStream {
        if !this.isOpen() {
            return nil
        }
        var c = net_accept(this.s)
        if c < 0 {
            return nil
        }
        return new NetStream(c)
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

/* 监听端口，失败时返回 isOpen() 为 false 的监听器 */
export function tcp_listen(port: int, backlog: int): TcpListener {
    return new TcpListener(port, backlog)
}

/* 连接远端（同步），失败返回 nil */
export function tcp_connect_sync(host: string, port: int): NetStream {
    return NetStream.connect(host, port)
}

/* ---------------------------------------------------------------- TCPClient */

/* 面向对象的 TCP 客户端：连接 + 收发 + 关闭，内部用 NetStream。
 *   var c = new TCPClient("127.0.0.1", 8080)
 *   if c.isOpen() { c.writeText("ping\n"); print(c.readLine()); c.close() }
 * 每个阻塞调用都有同步语义（net 层不依赖线程）。 */
export class TCPClient {
    var st: NetStream
    var host: string = ""
    var port: int = 0

    init(h: string, p: int) {
        this.host = h
        this.port = p
        this.st = NetStream.connect(h, p)
    }

    /* 连接失败返回 isOpen() 为 false 的实例 */
    static open(h: string, p: int): TCPClient {
        return new TCPClient(h, p)
    }

    isOpen(): bool {
        if this.st == nil {
            return false
        }
        return this.st.isOpen()
    }

    /* 读至多 size 字节；0 表示对端关闭，-1 表示错误 */
    read(buf: byte[]): int {
        if this.st == nil {
            return -1
        }
        return this.st.read(buf)
    }

    /* 写出整个缓冲区，返回写出的字节数（失败 -1） */
    write(buf: byte[]): int {
        if this.st == nil {
            return -1
        }
        return this.st.write(buf)
    }

    writeText(text: string): int {
        if this.st == nil {
            return -1
        }
        return this.st.write(bytes.from(text))
    }

    /* 读恰好 n 字节（对端提前关闭返回已读部分） */
    readExact(n: int): string {
        if this.st == nil {
            return ""
        }
        return net_stream_read_exact(this.st, n)
    }

    /* 读一行（去掉行尾 \r）；对端关闭返回空串 */
    readLine(): string {
        if this.st == nil {
            return ""
        }
        return net_stream_read_line(this.st)
    }

    /* 读到对端关闭，返回全部文本 */
    readAll(chunk: int): string {
        if this.st == nil {
            return ""
        }
        return net_stream_read_text(this.st, chunk)
    }

    readByte(): int {
        if this.st == nil {
            return -1
        }
        return net_stream_read_byte(this.st)
    }

    close(): void {
        if this.st != nil {
            this.st.close()
        }
    }
}
