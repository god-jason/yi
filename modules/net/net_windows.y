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

var g_net_started: int = 0

function net_startup(): void {
    if g_net_started != 0 {
        return
    }
    var wsadata = rt_alloc(512)
    WSAStartup(514, wsadata)     /* 2.2 */
    g_net_started = 1
}

/* 构造 sockaddr_in：ip 形如 "127.0.0.1" */
function net_sockaddr(ip: string, port: int): int {
    var p = rt_alloc(16)
    var i = 0
    while i < 16 {
        Memory.store8(p, i, 0)
        i += 1
    }
    Memory.store8(p, 0, 2)                     /* AF_INET = 2 */
    Memory.store8(p, 1, 0)
    Memory.store8(p, 2, (port >> 8) & 255)     /* 网络序：高字节在前 */
    Memory.store8(p, 3, port & 255)
    /* 点分十进制解析 */
    var oct = 0
    var idx = 4
    var cur = 0
    var j = 0
    while j < ip.length {
        var ch = ip.charCodeAt(j)
        if ch == 46 {
            if idx < 8 {
                Memory.store8(p, idx, cur & 255)
                idx += 1
            }
            cur = 0
        } else {
            if ch >= 48 && ch <= 57 {
                cur = cur * 10 + (ch - 48)
            }
        }
        j += 1
    }
    if idx < 8 {
        Memory.store8(p, idx, cur & 255)
    }
    return p
}

function net_connect(host: string, port: int): int {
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

function net_listen(port: int, backlog: int): int {
    net_startup()
    var s = socket(2, 1, 0)
    if s < 0 {
        return -1
    }
    /* SO_REUSEADDR = 4（level SOL_SOCKET = 0xFFFF） */
    var one = rt_alloc(8)
    Memory.store(one, 0, 1)
    setsockopt(s, 65535, 4, one, 4)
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

function net_accept(s: int): int {
    if s < 0 {
        return -1
    }
    return accept(s, 0, 0)
}

function net_send(s: int, text: string): int {
    if s < 0 {
        return -1
    }
    var n = text.length
    if n <= 0 {
        return 0
    }
    return send(s, rt_cstr(text), n, 0)
}

function net_recv(s: int, maxBytes: int): string {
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
    return rt_str_from_cstr(buf, n)
}

function net_close(s: int): void {
    if s < 0 {
        return
    }
    closesocket(s)
}
