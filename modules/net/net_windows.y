// ============================================================================
// net 模块 —— Windows 实现（winsock2 / ws2_32.dll）
//
// sockaddr_in（16 字节）：family(u16, 小端) port(u16, 网络序) addr(4 字节, 网络序)
// 地址按字节写入，避开端序陷阱；只需 IPv4 点分十进制。
// ============================================================================

extern function WSAStartup(version: int, data: int): int
extern function WSACleanup(): int
extern function socket(af: int, typ: int, proto: int): int
extern function bind(s: int, addr: int, len: int): int
extern function listen(s: int, backlog: int): int
extern function accept(s: int, addr: int, lenPtr: int): int
extern function connect(s: int, addr: int, len: int): int
extern function send(s: int, buf: int, n: int, flags: int): int
extern function recv(s: int, buf: int, n: int, flags: int): int
extern function closesocket(s: int): int
extern function setsockopt(s: int, level: int, name: int, val: int, len: int): int
extern function getsockname(s: int, addr: int, lenPtr: int): int
extern function sendto(s: int, buf: int, n: int, flags: int, addr: int, len: int): int
extern function recvfrom(s: int, buf: int, n: int, flags: int, addr: int, lenPtr: int): int

export var g_net_started: int = 0

export function net_startup(): void {
    if g_net_started != 0 {
        return
    }
    var wsadata = rt_alloc(512)
    WSAStartup(514, wsadata)     /* 2.2 */
    g_net_started = 1
}

/* 构造 sockaddr_in：ip 形如 "127.0.0.1" */
export function net_sockaddr(ip: string, port: int): int {
    var p = rt_alloc(16)
    var i = 0
    while i < 16 {
        *((Ptr<byte>)((int)p + i)) = 0
        i += 1
    }
    *((Ptr<byte>)((int)p + 0)) = 2                     /* AF_INET = 2 */
    *((Ptr<byte>)((int)p + 1)) = 0
    *((Ptr<byte>)((int)p + 2)) = (port >> 8) & 255     /* 网络序：高字节在前 */
    *((Ptr<byte>)((int)p + 3)) = port & 255
    /* 点分十进制解析 */
    var oct = 0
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
    net_startup()
    var s = socket(2, 1, 0)                    /* AF_INET, SOCK_STREAM */
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    if connect(s, addr, 16) != 0 {
        closesocket(s)
        return -1
    }
    return s
}

export function net_listen(port: int, backlog: int): int {
    net_startup()
    var s = socket(2, 1, 0)
    if s < 0 {
        return -1
    }
    /* SO_EXCLUSIVEADDRUSE = -5（level SOL_SOCKET = 0xFFFF），独占端口。
     * 不能用 SO_REUSEADDR(4)：Windows 上它会允许别的进程强绑已经处于监听
     * 状态的端口（端口劫持），两个实例都能"监听成功"，看起来像端口没被占用。
     * 用独占标志后，第二个 bind 会返回 WSAEADDRINUSE，net_listen 返回 -1。 */
    var one = rt_alloc(8)
    *((Ptr<int>)((int)one + 0)) = 1
    setsockopt(s, 65535, -5, one, 4)
    var addr = net_sockaddr("0.0.0.0", port)
    if bind(s, addr, 16) != 0 {
        closesocket(s)
        return -1
    }
    var bl = backlog
    if bl <= 0 {
        bl = 8
    }
    if listen(s, bl) != 0 {
        closesocket(s)
        return -1
    }
    return s
}

export function net_accept(s: int): int {
    if s < 0 {
        return -1
    }
    return accept(s, 0, 0)
}

export function net_send(s: int, text: string): int {
    if s < 0 {
        return -1
    }
    var n = text.length
    if n <= 0 {
        return 0
    }
    return send(s, text.cstr(), n, 0)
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
    var n = recv(s, buf, cap, 0)
    if n <= 0 {
        return ""
    }
    return String.fromCStringN(buf, n)
}

export function net_close(s: int): void {
    if s < 0 {
        return
    }
    closesocket(s)
}

/* 流式收发原语：直接对缓冲区指针读写（NetStream 用），返回字节数（<0 错误） */
export function net_send_bytes(s: int, buf: int, n: int): int {
    if s < 0 || n <= 0 {
        return 0
    }
    return send(s, buf, n, 0)
}

export function net_recv_bytes(s: int, buf: int, n: int): int {
    if s < 0 || n <= 0 {
        return -1
    }
    var got = recv(s, buf, n, 0)
    if got < 0 {
        return -1
    }
    return got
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
            *((Ptr<byte>)((int)buf + idx)) = 46     /* '.' */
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
    if getsockname(s, addr, lenp) != 0 {
        return -1
    }
    return net_addr_port(addr)
}

/* ------------------------------------------------------------ UDP */

export function net_udp_open(): int {
    net_startup()
    return socket(2, 2, 0)                     /* AF_INET, SOCK_DGRAM */
}

export function net_udp_bind(s: int, host: string, port: int): int {
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    if bind(s, addr, 16) != 0 {
        return -1
    }
    return 0
}

export function net_udp_send(s: int, host: string, port: int, buf: int, n: int): int {
    if s < 0 || n < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    return sendto(s, buf, n, 0, addr, 16)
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
    var got = recvfrom(s, buf, n, 0, addr, lenp)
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

/* sockaddr_un：u16 family + 108 字节路径（Windows/Linux 布局一致） */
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
    net_startup()
    var s = socket(1, 1, 0)                    /* AF_UNIX, SOCK_STREAM */
    if s < 0 {
        return -1
    }
    var addr = net_unix_sockaddr(path)
    if bind(s, addr, net_unix_addr_len(path)) != 0 {
        closesocket(s)
        return -1
    }
    var bl = backlog
    if bl <= 0 {
        bl = 8
    }
    if listen(s, bl) != 0 {
        closesocket(s)
        return -1
    }
    return s
}

export function net_unix_connect(path: string): int {
    net_startup()
    var s = socket(1, 1, 0)
    if s < 0 {
        return -1
    }
    var addr = net_unix_sockaddr(path)
    if connect(s, addr, net_unix_addr_len(path)) != 0 {
        closesocket(s)
        return -1
    }
    return s
}
