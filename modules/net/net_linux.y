// ============================================================================
// net 模块 —— Linux 实现（原始 socket 系统调用，无 libc）
//
// 系统调用号：41 socket  42 connect  43 accept  49 bind  50 listen
//             44 sendto  45 recvfrom  3 close
// sockaddr_in 与 Windows 版相同（16 字节，大端端口/地址）
// ============================================================================

function net_startup(): void {
}

function net_sockaddr(ip: string, port: int): int {
    var p = rt_alloc(16)
    var i = 0
    while i < 16 {
        Memory.store8(p, i, 0)
        i += 1
    }
    Memory.store8(p, 0, 2)
    Memory.store8(p, 1, 0)
    Memory.store8(p, 2, (port >> 8) & 255)
    Memory.store8(p, 3, port & 255)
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
    var s = Sys.call(41, 2, 1, 0, 0, 0, 0)
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr(host, port)
    if Sys.call(42, s, addr, 16, 0, 0, 0) != 0 {
        Sys.call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    return s
}

function net_listen(port: int, backlog: int): int {
    var s = Sys.call(41, 2, 1, 0, 0, 0, 0)
    if s < 0 {
        return -1
    }
    var addr = net_sockaddr("0.0.0.0", port)
    if Sys.call(49, s, addr, 16, 0, 0, 0) != 0 {
        Sys.call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    var bl = backlog
    if bl <= 0 {
        bl = 8
    }
    if Sys.call(50, s, bl, 0, 0, 0, 0) != 0 {
        Sys.call(3, s, 0, 0, 0, 0, 0)
        return -1
    }
    return s
}

function net_accept(s: int): int {
    if s < 0 {
        return -1
    }
    return Sys.call(43, s, 0, 0, 0, 0, 0)
}

function net_send(s: int, text: string): int {
    if s < 0 {
        return -1
    }
    var n = text.length
    if n <= 0 {
        return 0
    }
    return Sys.call(44, s, rt_cstr(text), n, 0, 0, 0)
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
    var n = Sys.call(45, s, buf, cap, 0, 0, 0)
    if n <= 0 {
        return ""
    }
    return rt_str_from_cstr(buf, n)
}

function net_close(s: int): void {
    if s < 0 {
        return
    }
    Sys.call(3, s, 0, 0, 0, 0, 0)
}
