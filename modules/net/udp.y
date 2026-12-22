// ============================================================================
// YI 标准库 —— net/udp
//
// UDP 数据报（IPv4）：
//   var u = new UdpSocket("0.0.0.0", 0)      // 绑本地端口，0 = 系统分配
//   var port = u.localPort()
//   u.sendTo("127.0.0.1", port, "ping")      // 文本
//   var p = u.recv(2048)                     // 阻塞收一个数据报 → UdpPacket
//   p.text() / p.data / p.host / p.port
//   u.close()
//
// 一次发送对应一个数据报，不保证可靠/有序。
// 平台实现：net_windows.y（sendto/recvfrom）/ net_linux.y（44/45）/ net_none.y。
// ============================================================================

export class UdpPacket {
    var data: Buffer
    var host: string = ""
    var port: int = 0

    init() {
        this.data = new Buffer()
    }

    /* 数据报内容按文本解释（HTTP/MQTT 之外的自定义协议常用） */
    text(): string {
        return this.data.textAt(0, this.data.length())
    }

    size(): int {
        return this.data.length()
    }
}

export class UdpSocket {
    var s: int = -1
    var closed: bool = false
    var hint: int = 0

    init(host: string, port: int) {
        this.hint = port
        this.s = net_udp_open()
        if this.s < 0 {
            return
        }
        if net_udp_bind(this.s, host, port) != 0 {
            net_close(this.s)
            this.s = -1
        }
    }

    isOpen(): bool {
        return !this.closed && this.s >= 0
    }

    /* 本地实际端口 */
    localPort(): int {
        if !this.isOpen() {
            return this.hint
        }
        var p = net_local_port(this.s)
        if p <= 0 {
            return this.hint
        }
        return p
    }

    /* 发送文本，返回字节数（失败 -1） */
    sendTo(host: string, port: int, text: string): int {
        if !this.isOpen() {
            return -1
        }
        var n = text.length
        if n <= 0 {
            return 0
        }
        return net_udp_send(this.s, host, port, text.cstr(), n)
    }

    /* 发送缓冲区前 n 字节 */
    sendBytes(host: string, port: int, buf: byte[], n: int): int {
        if !this.isOpen() || buf == nil {
            return -1
        }
        var len = n
        if len < 0 || len > buf.length {
            len = buf.length
        }
        return net_udp_send(this.s, host, port, buf.data, len)
    }

    /* 收一个数据报；超时/失败返回 nil（平台层是阻塞收） */
    recv(maxBytes: int): UdpPacket {
        if !this.isOpen() {
            return nil
        }
        var cap = maxBytes
        if cap <= 0 {
            cap = 2048
        }
        var pkt = new UdpPacket()
        pkt.data.resize(cap)
        var hostBuf = rt_alloc(64)
        var hostLen = rt_alloc(8)
        var portPtr = rt_alloc(8)
        var n = net_udp_recv(this.s, pkt.data.data, cap, hostBuf, hostLen, portPtr)
        if n < 0 {
            pkt.data.resize(0)
            return nil
        }
        pkt.data.resize(n)
        var hl = *((Ptr<int>)((int)hostLen + 0))
        pkt.host = String.fromCStringN(hostBuf, hl)
        pkt.port = *((Ptr<int>)((int)portPtr + 0))
        return pkt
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

/* 绑定本地端口；失败时返回 isOpen() 为 false 的套接字 */
export function udp_bind(host: string, port: int): UdpSocket {
    return new UdpSocket(host, port)
}
