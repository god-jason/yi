// ============================================================================
// net 模块 —— TCP（IPv4）
//
//   Net.startup()                                  // Windows 需先 WSAStartup；其它平台空操作
//   var s = Net.connect("127.0.0.1", 8080)          // 连接，失败 -1
//   var l = Net.listen(8080, 8)                     // 监听，失败 -1
//   var c = Net.accept(l)                           // 接受连接，失败 -1
//   Net.close(s)
//
// 所有数据收发都走**流**：
//   var st = Net.stream(c)                          // 套接字 → NetStream
//   st.write(buf) / st.read(buf, n) / st.close()
//   var st = NetStream.connect("127.0.0.1", 8080)   // 一步拿到连接流
//
// Net.send / Net.recv 是流之上的便捷封装（内部就是 NetStream 的 write/read）。
//
// 平台实现：net_windows.y（ws2_32）/ net_linux.y（socket 系统调用）/
//           net_none.y（不支持）。
// ============================================================================

/* 说明：`net_*` 是平台层（套接字/地址）实现函数，保留前缀是为了与
 * 面向对象的公开接口（Net / TcpListener / TCPClient / NetStream / UdpSocket）
 * 以及子包里的同名封装（udp_bind / unix_listen …）区分。 */

export class Net {
    static startup(): void {
        net_startup()
    }

    static connect(host: string, port: int): int {
        return net_connect(host, port)
    }

    static listen(port: int, backlog: int): int {
        return net_listen(port, backlog)
    }

    static accept(s: int): int {
        return net_accept(s)
    }

    /* 套接字 → 字节流（不接管套接字生命周期，close 才会关闭它） */
    static stream(s: int): NetStream {
        return new NetStream(s)
    }

    /* 便捷发送：文本 → 流写出 */
    static send(s: int, text: string): int {
        var st = new NetStream(s)
        return net_stream_write_text(st, text)
    }

    /* 便捷接收：最多 maxBytes 字节 → 文本（对端关闭返回 ""） */
    static recv(s: int, maxBytes: int): string {
        var st = new NetStream(s)
        var cap = maxBytes
        if cap <= 0 {
            cap = 1
        }
        var b: byte[] = new byte[](cap)
        var n = st.read(b, maxBytes)
        if n <= 0 {
            return ""
        }
        return b.textAt(0, n)
    }

    static close(s: int): void {
        net_close(s)
    }

    /* 套接字本地端口（监听/绑定到 0 端口后取实际端口），失败 -1 */
    static localPort(s: int): int {
        return net_local_port(s)
    }
}
