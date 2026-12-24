// ============================================================================
// net 模块 —— Linux 实现（原始 socket 系统调用，无 libc）
//
// 系统调用号：41 socket  42 connect  43 accept  49 bind  50 listen
//             44 sendto  45 recvfrom  54 setsockopt  3 close
// sockaddr_in 与 Windows 版相同（16 字节，大端端口/地址）
// ============================================================================

export function net_startup(): void {
}

export function net_sockaddr(ip: string, port: int): int {
    var p = rt_alloc(16)
    var i = 0
    while i < 16 {
        *((Ptr<byte>)((int)p + i)) = 0
        i += 1
    }
    *((Ptr<byte>)((int)p + 0)) = 2
    *((Ptr<byte>)((int)p + 1)) = 0
    *((Ptr<byte>)((int)p + 2)) = (port >> 8) & 255
    *((Ptr<byte>)((int)p + 3)) = port & 255
    var idx = 4
    var cur = 0
    var j = 0
    while j < ip.length {
        var ch = ip.charCodeAt(j)
        if ch == '.' {
            if idx < 8 {
                *((Ptr<byte>)((int)p + idx)) = cur & 255
                idx += 1
            }
            cur = 0
        } else {
            if ch >= '0' && ch <= '9' {
                cur = cur * 10 + (ch - 48)
            }
        }
        j += 1
    }
    if idx < 8 {
        *((Ptr<byte>)((int)p + idx)) = cur & 255
    }
    return p
}

export function net_connect(host: string, port: int): int {
    var s = rt_sys_call(41, 2, 1, 0, 0, 0, 0)
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    if rt_sys_call(42, s, addr, 16, 0, 0, 0) != 0 {
        rt_sys_call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    return s
}

export function net_listen(port: int, backlog: int): int {
    var s = rt_sys_call(41, 2, 1, 0, 0, 0, 0)
    if s < 0 {
        return -1
    }
    /* SO_REUSEADDR = 2（level SOL_SOCKET = 1）：只放行 TIME_WAIT 状态的旧连接，
     * 不会允许第二个进程同时监听同一端口（与 Windows 的 SO_REUSEADDR 不同）。 */
    var reuse = rt_alloc(8)
    *((Ptr<int>)((int)reuse + 0)) = 1
    rt_sys_call(54, s, 1, 2, reuse, 4, 0)
    var addr = net_sockaddr("0.0.0.0", port)
    if rt_sys_call(49, s, addr, 16, 0, 0, 0) != 0 {
        rt_sys_call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    var bl = backlog
    if bl <= 0 {
        bl = 8
    }
    if rt_sys_call(50, s, bl, 0, 0, 0, 0) != 0 {
        rt_sys_call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    return s
}

export function net_accept(s: int): int {
    if s < 0 {
        return -1
    }
    return rt_sys_call(43, s, 0, 0, 0, 0, 0)
}

export function net_send(s: int, text: string): int {
    if s < 0 {
        return -1
    }
    var n = text.length
    if n <= 0 {
        return 0
    }
    return rt_sys_call(44, s, text.cstr(), n, 0, 0, 0)
}

export function net_recv(s: int, maxBytes: int): string {
    if s < 0 {
        return ""
    }
    var cap = maxBytes
    if cap <= 0 {
        cap = 4096
    }
    var buf = rt_alloc(cap + 1)
    var n = rt_sys_call(45, s, buf, cap, 0, 0, 0)
    if n <= 0 {
        return ""
    }
    return String.fromCStringN(buf, n)
}

export function net_close(s: int): void {
    if s < 0 {
        return
    }
    rt_sys_call(3, s, 0, 0, 0, 0, 0)
}

/* 流式收发原语：直接对缓冲区指针读写（NetStream 用），返回字节数（<0 错误） */
export function net_send_bytes(s: int, buf: int, n: int): int {
    if s < 0 || n <= 0 {
        return 0
    }
    return rt_sys_call(44, s, buf, n, 0, 0, 0)
}

export function net_recv_bytes(s: int, buf: int, n: int): int {
    if s < 0 || n <= 0 {
        return -1
    }
    /* 45 = recvfrom；连接态下等价 recv */
    return rt_sys_call(45, s, buf, n, 0, 0, 0)
}

/* ------------------------------------------------ 地址文本 / 本地端口 */

/* 从 sockaddr_in 取点分地址写入 buf（含结尾 0），返回文本长度 */
export function net_addr_text(addr: int, buf: int): int {
    var idx = 0
    var k = 4
    while k < 8 {
        var v = *((Ptr<byte>)((int)addr + k))
        var div = 100
        var started = 0
        while div > 0 {
            var d = v / div
            if d > 0 || started != 0 || div == 1 {
                *((Ptr<byte>)((int)buf + idx)) = 48 + d
                idx += 1
                started = 1
            }
            v = v - d * div
            div = div / 10
        }
        if k < 7 {
            *((Ptr<byte>)((int)buf + idx)) = 46
            idx += 1
        }
        k += 1
    }
    *((Ptr<byte>)((int)buf + idx)) = 0
    return idx
}

export function net_addr_port(addr: int): int {
    return *((Ptr<byte>)((int)addr + 2)) * 256 + *((Ptr<byte>)((int)addr + 3))
}

/* 套接字本地端口（bind 到 0 端口后用它取实际端口），失败 -1 */
export function net_local_port(s: int): int {
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr("0.0.0.0", 0)
    var lenp = rt_alloc(8)
    *((Ptr<int>)((int)lenp + 0)) = 16
    /* 51 = getsockname */
    if rt_sys_call(51, s, addr, lenp, 0, 0, 0) != 0 {
        return -1
    }
    return net_addr_port(addr)
}

/* ------------------------------------------------------------ UDP */

export function net_udp_open(): int {
    return rt_sys_call(41, 2, 2, 0, 0, 0, 0)      /* AF_INET, SOCK_DGRAM */
}

export function net_udp_bind(s: int, host: string, port: int): int {
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    if rt_sys_call(49, s, addr, 16, 0, 0, 0) != 0 {
        return -1
    }
    return 0
}

export function net_udp_send(s: int, host: string, port: int, buf: int, n: int): int {
    if s < 0 || n < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    return rt_sys_call(44, s, buf, n, 0, addr, 16)
}

/* 收一个数据报；来源地址写成点分文本到 hostBuf（至少 64 字节），
 * 文本长度写入 hostLen，端口写入 portPtr。返回字节数（<0 错误）。 */
export function net_udp_recv(s: int, buf: int, n: int, hostBuf: int, hostLen: int, portPtr: int): int {
    if s < 0 || n <= 0 {
        return -1
    }
    var addr = net_sockaddr("0.0.0.0", 0)
    var lenp = rt_alloc(8)
    *((Ptr<int>)((int)lenp + 0)) = 16
    var got = rt_sys_call(45, s, buf, n, 0, addr, lenp)
    if got < 0 {
        return -1
    }
    var hl = net_addr_text(addr, hostBuf)
    if hostLen != 0 {
        *((Ptr<int>)((int)hostLen + 0)) = hl
    }
    if portPtr != 0 {
        *((Ptr<int>)((int)portPtr + 0)) = net_addr_port(addr)
    }
    return got
}

/* ------------------------------------------------------------ Unix 域 */

export function net_unix_sockaddr(path: string): int {
    var p = rt_alloc(110)
    var i = 0
    while i < 110 {
        *((Ptr<byte>)((int)p + i)) = 0
        i += 1
    }
    *((Ptr<byte>)((int)p + 0)) = 1                     /* AF_UNIX = 1 */
    var maxlen = path.length
    if maxlen > 107 {
        maxlen = 107
    }
    var j = 0
    while j < maxlen {
        *((Ptr<byte>)((int)p + (2 + j))) = path.charCodeAt(j) & 255
        j += 1
    }
    return p
}

export function net_unix_addr_len(path: string): int {
    var n = path.length
    if n > 107 {
        n = 107
    }
    return 2 + n + 1
}

export function net_unix_listen(path: string, backlog: int): int {
    var s = rt_sys_call(41, 1, 1, 0, 0, 0, 0)     /* AF_UNIX, SOCK_STREAM */
    if s < 0 {
        return -1
    }
    var addr = net_unix_sockaddr(path)
    if rt_sys_call(49, s, addr, net_unix_addr_len(path), 0, 0, 0) != 0 {
        rt_sys_call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    var bl = backlog
    if bl <= 0 {
        bl = 8
    }
    if rt_sys_call(50, s, bl, 0, 0, 0, 0) != 0 {
        rt_sys_call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    return s
}

export function net_unix_connect(path: string): int {
    var s = rt_sys_call(41, 1, 1, 0, 0, 0, 0)
    if s < 0 {
        return -1
    }
    var addr = net_unix_sockaddr(path)
    if rt_sys_call(42, s, addr, net_unix_addr_len(path), 0, 0, 0) != 0 {
        rt_sys_call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    return s
}
