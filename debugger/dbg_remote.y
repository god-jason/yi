// ============================================================================
// dbg_remote —— 远程调试后端（TCP 文本行协议客户端）
//
// 与 yidbgd（远端代理）通信。协议是逐行请求/应答：
//   S <路径>|<参数>   → OK <pid> <imageBase>
//   C / N             → EV stop <rip> | EV exit <code> | EV exc <sig> <rip>
//   R                 → OK <rip rsp rbp rax rbx rcx rdx rsi rdi r8..r15>
//   M <addr> <n>      → OK <hex 字节串>
//   W <addr> <hex>    → OK
//   B <addr> <0|1>    → OK
//   T <n>             → OK <addr,addr,...>
//   K / Q             → OK
//
// 平台无关：Windows/Linux 都用 Net 模块的 TCP 实现。
// ============================================================================

var rbe_sock: int = -1
var rbe_buf: string = ""
var rbe_lastRip: int = 0
var rbe_exited: bool = false
var rbe_exitCode: int = 0
var rbe_base: int = 0
var rbe_regsCache: string = ""
var rbe_connected: bool = false

function rbeConnect(remote: string): bool {
    var colon = remote.indexOf(":")
    if colon < 0 {
        return false
    }
    var host = remote.substring(0, colon)
    var port = dbgParseInt(remote.substring(colon + 1, remote.length - colon - 1))
    Net.startup()
    rbe_sock = Net.connect(host, port)
    if rbe_sock < 0 {
        return false
    }
    rbe_connected = true
    rbe_buf = ""
    /* 服务端连接后先发一行握手（OK ydbd <版本>），这里消费掉 */
    var hello = rbeReadLine()
    if !hello.startsWith("OK ydbd") {
        return false
    }
    return true
}

function rbeReadLine(): string {
    var guard = 0
    while guard < 10000 {
        var p = rbe_buf.indexOf("\n")
        if p >= 0 {
            var ln = rbe_buf.substring(0, p)
            rbe_buf = rbe_buf.substring(p + 1, rbe_buf.length - p - 1)
            return ln
        }
        var chunk = Net.recv(rbe_sock, 4096)
        if chunk.length == 0 {
            return ""
        }
        rbe_buf = rbe_buf + chunk
        guard += 1
    }
    return ""
}

function rbeSend(line: string): string {
    if !rbe_connected {
        return ""
    }
    Net.send(rbe_sock, line + "\n")
    return rbeReadLine()
}

/* "EV ..." → 前端事件字符串 */
function rbeEvent(ln: string): string {
    var f = dbgSplit(ln)
    if f.length >= 2 {
        if f[1] == "stop" {
            if f.length >= 3 {
                rbe_lastRip = dbgParseInt(f[2])
            }
            return "stop"
        }
        if f[1] == "exit" {
            rbe_exited = true
            if f.length >= 3 {
                rbe_exitCode = dbgParseInt(f[2])
            }
            return "exit " + (string)rbe_exitCode
        }
        if f[1] == "exc" {
            if f.length >= 4 {
                return "exc " + f[2] + " " + f[3]
            }
            return "exc 0 0"
        }
    }
    return "stop"
}

function rbeStart(path: string, args: string): bool {
    var ln = rbeSend("S " + path + "|" + args)
    if !ln.startsWith("OK") {
        return false
    }
    var f = dbgSplit(ln)
    if f.length >= 3 {
        rbe_base = dbgParseInt(f[2])
    }
    rbe_exited = false
    return true
}

function rbeContinue(): string {
    return rbeEvent(rbeSend("C"))
}

function rbeStep(): string {
    return rbeEvent(rbeSend("N"))
}

function rbeRegs(): string {
    var ln = rbeSend("R")
    if ln.startsWith("OK ") {
        rbe_regsCache = ln.substring(3, ln.length - 3)
        return rbe_regsCache
    }
    return "0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0"
}

/* 顺序：rip rsp rbp rax rbx rcx rdx rsi rdi r8 r9 r10 r11 r12 r13 r14 r15 */
function rbeReg(name: string): int {
    var regs = rbeRegs()
    var f = dbgSplit(regs)
    var idx = -1
    if name == "rip" {
        idx = 0
    } else if name == "rsp" {
        idx = 1
    } else if name == "rbp" {
        idx = 2
    } else if name == "rax" {
        idx = 3
    } else if name == "rbx" {
        idx = 4
    } else if name == "rcx" {
        idx = 5
    } else if name == "rdx" {
        idx = 6
    } else if name == "rsi" {
        idx = 7
    } else if name == "rdi" {
        idx = 8
    } else if name == "r8" {
        idx = 9
    } else if name == "r9" {
        idx = 10
    } else if name == "r10" {
        idx = 11
    } else if name == "r11" {
        idx = 12
    } else if name == "r12" {
        idx = 13
    } else if name == "r13" {
        idx = 14
    } else if name == "r14" {
        idx = 15
    } else if name == "r15" {
        idx = 16
    }
    if idx < 0 || idx >= f.length {
        return 0
    }
    return dbgParseInt(f[idx])
}

function rbeRead(addr: int, n: int): Vector<int> {
    var out: Vector<int> = []
    var ln = rbeSend("M " + (string)addr + " " + (string)n)
    if ln.startsWith("OK ") {
        out = dbgBytesFromHex(ln.substring(3, ln.length - 3))
    }
    return out
}

function rbeWrite(addr: int, bytes: Vector<int>): bool {
    var ln = rbeSend("W " + (string)addr + " " + dbgHexBytes(bytes))
    return ln.startsWith("OK")
}

function rbeBreak(addr: int, enable: bool): bool {
    var flag = "0"
    if enable {
        flag = "1"
    }
    var ln = rbeSend("B " + (string)addr + " " + flag)
    return ln.startsWith("OK")
}

function rbeBt(n: int): Vector<int> {
    var out: Vector<int> = []
    var ln = rbeSend("T " + (string)n)
    if ln.startsWith("OK ") {
        var payload = ln.substring(3, ln.length - 3)
        for part in payload.split(",") {
            if part.length > 0 {
                out.add(dbgParseInt(part))
            }
        }
    }
    return out
}

function rbeRip(): int {
    rbeRegs()
    return rbeReg("rip")
}

function rbeKill(): void {
    rbeSend("K")
    rbe_exited = true
}

function rbeQuit(): void {
    if rbe_connected {
        Net.send(rbe_sock, "Q\n")
        Net.close(rbe_sock)
        rbe_connected = false
    }
}

function rbeExited(): bool {
    return rbe_exited
}

function rbeExitCode(): int {
    return rbe_exitCode
}

function rbeImageBase(): int {
    return rbe_base
}
