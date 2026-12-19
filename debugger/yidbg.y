// ============================================================================
// yidbg —— YI 语言自带调试器前端
//
// 支持两种调试方式：
//   本地：yidbg <目标> [参数...]                   （Windows Debug API / Linux ptrace）
//   远程：yidbg --remote <host:port> [目标] [参数...]（经 yidbgd 代理，跨机调试）
//
// 命令：
//   b <符号|0x地址>  设置断点     bl 列出断点     bd <序号> 删除断点
//   c 继续           s 单步       r 寄存器       bt 栈回溯
//   x <地址|符号> [n] 查看内存     q 退出          h 帮助
//
// 符号来自 <目标>.dbg（yi 编译时自动生成，远程调试时请把 .dbg 一并放到本地）。
// ============================================================================

var g_bpAddr: Vector<int> = []
var g_line: Buffer
var g_args: string = ""

function usage(): void {
    print("用法: yidbg [--remote <host:port>] <目标> [目标参数...]")
    print("命令: b <符号|0x地址>  bl  bd <序号>  c  s  r  bt  x <地址> [n]  q  h")
}

function printRegs(): void {
    var s = dbgSplit(beRegs())
    var names: Vector<string> = ["rip", "rsp", "rbp", "rax", "rbx", "rcx", "rdx",
                                "rsi", "rdi", "r8", "r9", "r10", "r11",
                                "r12", "r13", "r14", "r15"]
    var i = 0
    while i < names.length && i * 2 < s.length {
        var a = names[i]
        var av = ""
        if i < s.length {
            av = dbgHex(dbgParseInt(s[i]))
        }
        var b = ""
        var bv = ""
        if i + 1 < names.length && i + 1 < s.length {
            b = names[i + 1]
            bv = dbgHex(dbgParseInt(s[i + 1]))
        }
        print("  " + a + " " + av + "   " + b + " " + bv)
        i += 2
    }
    print("  rip " + dbgSymOf(beRip()))
}

function printBacktrace(): void {
    print("#0  " + dbgSymOf(beRip()))
    var addrs = beBt(20)
    var i = 0
    while i < addrs.length {
        print("#" + (string)(i + 1) + "  " + dbgSymOf(addrs[i]))
        i += 1
    }
}

/* 处理一次停止事件 */
function handleEvent(ev: string): void {
    if ev.startsWith("exit ") {
        print("")
        print("[yidbg] 进程退出，代码 " + ev.substring(5, ev.length - 5))
        return
    }
    if ev.startsWith("exc ") {
        var f = dbgSplit(ev)
        var code = "0x0"
        if f.length >= 2 {
            code = dbgHex(dbgParseInt(f[1]))
        }
        print("")
        print("[yidbg] 异常 " + code + " 于 " + dbgSymOf(beRip()))
        printBacktrace()
        print("[yidbg] 可用 c 继续交给目标处理，或 q 终止")
        return
    }
    print("")
    print("[yidbg] 停止于 " + dbgSymOf(beRip()))
}

function bpAdd(name: string): void {
    var addr = dbgResolve(name)
    if addr < 0 {
        print("[yidbg] 找不到符号 " + name)
        return
    }
    var i = 0
    while i < g_bpAddr.length {
        if g_bpAddr[i] == addr {
            print("[yidbg] 该地址已有断点")
            return
        }
        i += 1
    }
    beBreak(addr, true)
    g_bpAddr.add(addr)
    print("[yidbg] 断点 " + (string)(g_bpAddr.length - 1) + ": " + dbgSymOf(addr))
}

function bpList(): void {
    if g_bpAddr.length == 0 {
        print("[yidbg] 没有断点")
        return
    }
    var i = 0
    while i < g_bpAddr.length {
        print("  " + (string)i + ": " + dbgSymOf(g_bpAddr[i]))
        i += 1
    }
}

function bpDel(idx: int): void {
    if idx < 0 || idx >= g_bpAddr.length {
        print("[yidbg] 断点序号无效")
        return
    }
    beBreak(g_bpAddr[idx], false)
    g_bpAddr.remove(idx)
    print("[yidbg] 已删除断点 " + (string)idx)
}

function dumpMem(name: string, cnt: int): void {
    var addr = dbgResolve(name)
    if addr < 0 {
        print("[yidbg] 无法解析 " + name)
        return
    }
    var bytes = beRead(addr, cnt)
    var i = 0
    while i < cnt {
        var v = 0
        var j = 0
        while j < 8 && i * 8 + j < bytes.length {
            v = v | ((bytes[i * 8 + j] & 255) << (j * 8))
            j += 1
        }
        print("  " + dbgHex(addr + i * 8) + ": " + dbgHex(v))
        i += 1
    }
}

function main(): void {
    if os.argc() < 2 {
        usage()
        return
    }
    var remote = ""
    var argStart = 0
    var i = 1
    while i < os.argc() {
        var a = os.argv(i)
        if a == "--remote" {
            i += 1
            if i < os.argc() {
                remote = os.argv(i)
            }
        } else if argStart == 0 {
            argStart = i
            i = os.argc()
        }
        i += 1
    }
    if argStart == 0 {
        usage()
        return
    }
    var target = os.argv(argStart)
    /* 目标参数（远程时由代理在远端拼进命令行） */
    var args = ""
    var k = argStart + 1
    while k < os.argc() {
        if args.length > 0 {
            args = args + " "
        }
        args = args + os.argv(k)
        k += 1
    }

    if !beInit(remote) {
        print("[yidbg] 连接远程调试服务失败：" + remote)
        return
    }
    if !beIsRemote() && !File.exists(target) {
        print("[yidbg] 目标不存在：" + target)
        return
    }
    if dbgLoadSym(target) {
        print("[yidbg] 符号 " + (string)dbgSymCount() + " 个；后端 " + beName())
    } else {
        print("[yidbg] 未找到 " + dbgReplaceExt(target, ".dbg") + "（仅能按地址工作）；后端 " +
              beName())
    }
    if !beStart(target, args) {
        print("[yidbg] 启动失败：" + target)
        return
    }
    print("[yidbg] 已启动（" + beName() + "），当前 " + dbgSymOf(beRip()))

    var quit = false
    while !quit {
        if beExited() {
            print("[yidbg] 目标已退出，代码 " + (string)beExitCode())
            quit = true
        } else {
            print("")
            print("(yidbg) ")
            var line = dbgReadLine()
            var f = dbgSplit(line)
            if f.length > 0 {
                var c0 = f[0]
                if c0 == "q" || c0 == "quit" || c0 == "exit" {
                    beKill()
                    beQuit()
                    quit = true
                } else if c0 == "c" || c0 == "continue" || c0 == "run" {
                    handleEvent(beContinue())
                } else if c0 == "s" || c0 == "step" || c0 == "n" {
                    handleEvent(beStep())
                } else if c0 == "r" || c0 == "regs" {
                    printRegs()
                } else if c0 == "bt" {
                    printBacktrace()
                } else if c0 == "b" {
                    if f.length >= 2 {
                        bpAdd(f[1])
                    } else {
                        print("[yidbg] 用法: b <符号|0x地址>")
                    }
                } else if c0 == "bl" {
                    bpList()
                } else if c0 == "bd" {
                    if f.length >= 2 {
                        bpDel(dbgParseInt(f[1]))
                    } else {
                        print("[yidbg] 用法: bd <序号>")
                    }
                } else if c0 == "x" {
                    if f.length >= 2 {
                        var cnt = 8
                        if f.length >= 3 {
                            cnt = dbgParseInt(f[2])
                        }
                        dumpMem(f[1], cnt)
                    } else {
                        print("[yidbg] 用法: x <地址|符号> [个数]")
                    }
                } else if c0 == "h" || c0 == "help" || c0 == "?" {
                    usage()
                } else {
                    print("[yidbg] 未知命令 " + c0 + "（h 查看帮助）")
                }
            }
        }
    }
    beQuit()
    print("[yidbg] 结束")
}
