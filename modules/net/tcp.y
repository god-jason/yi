// ============================================================================
// YI 标准库 —— net/tcp
//
// TCP 监听器与连接（IPv4），数据收发统一用 NetStream（字节流）。
//
//   var l = new TcpListener(0, 8)          // 0 端口 = 让系统分配
//   if l.isOpen() {
//       var port = l.port()               // 实际端口
//       var st = l.accept()               // 阻塞等待一个连接 → NetStream
//       st.write(buf) / st.read(buf, n)
//       st.close()
//       l.close()
//   }
//
//   var st = tcp_connect("127.0.0.1", 8080)   // 失败返回 nil
//   var l2 = tcp_listen(8080, 8)              // 失败时 isOpen() 为 false
//
// 平台实现：net_windows.y（ws2_32）/ net_linux.y / net_none.y。
// ============================================================================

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

    /* 阻塞等待一个连接；失败返回 nil */
    accept(): NetStream {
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

/* 连接远端，失败返回 nil */
export function tcp_connect(host: string, port: int): NetStream {
    return NetStream.connect(host, port)
}
