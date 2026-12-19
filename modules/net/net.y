// ============================================================================
// net 模块 —— TCP（IPv4）
//
//   Net.startup()                                  // Windows 需先 WSAStartup；其它平台空操作
//   var s = Net.connect("127.0.0.1", 8080)          // 连接，失败 -1
//   var l = Net.listen(8080, 8)                     // 监听，失败 -1
//   var c = Net.accept(l)                           // 接受连接，失败 -1
//   Net.send(s, "文本")                             // 发送字符串，返回字节数
//   var text = Net.recv(s, 4096)                    // 最多收 4096 字节，返回字符串
//   Net.close(s)
//
// 平台实现：net_windows.y（ws2_32）/ net_linux.y（socket 系统调用）/
//           net_none.y（不支持）。
// ============================================================================

class Net {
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

    static send(s: int, text: string): int {
        return net_send(s, text)
    }

    static recv(s: int, maxBytes: int): string {
        return net_recv(s, maxBytes)
    }

    static close(s: int): void {
        net_close(s)
    }
}
