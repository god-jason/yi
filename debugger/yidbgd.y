// ============================================================================
// yidbgd —— 远端调试代理（gdbserver 风格）
//
// 用法：ydbd <端口>（源码入口 yidbgd.y）
// 在目标机器上启动，等待 yidbg --remote <ip:端口> 连接后，用本机后端
// （Windows Debug API / Linux ptrace）启动并控制被调试程序，通过 TCP 文本
// 行协议把事件、寄存器、内存、断点操作转发给前端。
//
// 协议（一行一请求，一行一应答）见 debugger/dbg_remote.y 文件头。
// ============================================================================

var g_sock: int = -1
var g_cli: int = -1
var g_buf: string = ""

function ydReadLine(): string {
    var guard = 0
    while guard < 10000 {
        var p = g_buf.indexOf("\n")
        if p >= 0 {
            var ln = g_buf.substring(0, p)
            g_buf = g_buf.substring(p + 1, g_buf.length - p - 1)
            return ln
        }
        var chunk = Net.recv(g_cli, 4096)
        if chunk.length == 0 {
            return ""
        }
        g_buf = g_buf + chunk
        guard += 1
    }
    return ""
}

function ydWrite(s: string): void {
    Net.send(g_cli, s + "\n")
}

/* 本地事件字符串 → 协议事件行 */
function ydEvent(ev: string): void {
    if ev.startsWith("exit ") {
        ydWrite("EV exit " + ev.substring(5, ev.length - 5))
        return
    }
    if ev.startsWith("exc ") {
        var f = dbgSplit(ev)
        var code = 0
        if f.length >= 2 {
            code = dbgParseInt(f[1])
        }
        ydWrite("EV exc " + (string)code + " " + (string)beRip())
        return
    }
    ydWrite("EV stop " + (string)beRip())
}

/* 处理一条请求；返回 false 表示退出 */
function ydHandle(req: string): bool {
    var f = dbgSplit(req)
    if f.length == 0 {
        return true
    }
    var cmd = f[0]
    if cmd == "S" {
        /* S <路径>|<参数> */
        var rest = req.substring(2, req.length - 2)
        var bar = rest.indexOf("|")
        var path = rest
        var args = ""
        if bar >= 0 {
            path = rest.substring(0, bar)
            args = rest.substring(bar + 1, rest.length - bar - 1)
        }
        if !beStart(path, args) {
            ydWrite("ERR 启动失败")
            return true
        }
        /* 代理侧同时加载 .dbg，IDE 可直接用 P 命令取符号化结果 */
        dbgLoadSym(path)
        ydWrite("OK " + (string)0 + " " + (string)beImageBase() + " " +
                (string)dbgSymCount())
        return true
    }
    if cmd == "C" {
        ydEvent(beContinue())
        return true
    }
    if cmd == "N" {
        ydEvent(beStep())
        return true
    }
    if cmd == "R" {
        ydWrite("OK " + beRegs())
        return true
    }
    if cmd == "M" {
        if f.length < 3 {
            ydWrite("ERR 参数不足")
            return true
        }
        var addr = dbgParseNum(f[1])
        var cnt = dbgParseNum(f[2])
        var bytes = beRead(addr, cnt)
        ydWrite("OK " + dbgHexBytes(bytes))
        return true
    }
    if cmd == "W" {
        if f.length < 3 {
            ydWrite("ERR 参数不足")
            return true
        }
        beWrite(dbgParseNum(f[1]), dbgBytesFromHex(f[2]))
        ydWrite("OK")
        return true
    }
    if cmd == "B" {
        if f.length < 3 {
            ydWrite("ERR 参数不足")
            return true
        }
        var en = f[2] == "1"
        beBreak(dbgParseNum(f[1]), en)
        ydWrite("OK")
        return true
    }
    if cmd == "T" {
        var n = 16
        if f.length >= 2 {
            n = dbgParseNum(f[1])
        }
        var addrs = beBt(n)
        var sb = ""
        for a in addrs {
            if sb.length > 0 {
                sb = sb + ","
            }
            sb = sb + (string)a
        }
        ydWrite("OK " + sb)
        return true
    }
    if cmd == "H" {
        ydWrite("OK ydbd 1")
        return true
    }
    if cmd == "P" {
        /* P <地址>：返回代理侧的符号化结果（函数+偏移 文件:行） */
        if f.length >= 2 {
            ydWrite("OK " + dbgSymOf(dbgParseNum(f[1])))
        } else {
            ydWrite("ERR 参数不足")
        }
        return true
    }
    if cmd == "K" {
        beKill()
        ydWrite("OK")
        return true
    }
    if cmd == "Q" {
        beKill()
        ydWrite("OK")
        return false
    }
    ydWrite("ERR 未知命令 " + cmd)
    return true
}

function main(): void {
    if rt_os_argc() < 2 {
        print("用法: yidbgd <端口>")
        return
    }
    var port = dbgParseInt(rt_os_argv(1))
    Net.startup()
    g_sock = Net.listen(port, 4)
    if g_sock < 0 {
        print("[yidbgd] 监听端口失败：" + (string)port)
        return
    }
    print("[yidbgd] 监听 0.0.0.0:" + (string)port + "，等待调试器连接...")
    g_cli = Net.accept(g_sock)
    if g_cli < 0 {
        print("[yidbgd] 接受连接失败")
        return
    }
    print("[yidbgd] 调试器已连接，开始会话")
    /* 握手：IDE 可据此确认服务端版本与协议 */
    Net.send(g_cli, "OK ydbd 1\n")
    g_buf = ""
    var go = true
    while go {
        var req = ydReadLine()
        if req.length == 0 {
            go = false
        } else {
            go = ydHandle(req)
        }
    }
    Net.close(g_cli)
    Net.close(g_sock)
    print("[yidbgd] 会话结束")
}
