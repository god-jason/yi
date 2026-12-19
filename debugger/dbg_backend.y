// ============================================================================
// dbg_backend —— 调试后端统一入口（本地 / 远程分派）
//
// 三层结构：
//   yidbg.y        前端：命令解析、符号化显示、栈回溯
//   dbg_backend.y  本文件：be_* 统一入口，按 g_remote 分派
//   lbe_*          平台本地后端（dbg_local_windows.y 的 Win32 调试 API /
//                  dbg_local_linux.y 的 ptrace）
//   rbe_*          远程后端（dbg_remote.y 的 TCP 文本协议客户端）
//
// 事件返回值统一为字符串：
//   "stop"             停在断点/初始断点
//   "exit <code>"      进程退出
//   "exc <code> <addr>" 异常（交给前端符号化）
// ============================================================================

var g_remote: bool = false

function beInit(remote: string): bool {
    if remote.length == 0 {
        g_remote = false
        return true
    }
    g_remote = true
    return rbeConnect(remote)
}

function beIsRemote(): bool {
    return g_remote
}

function beName(): string {
    if g_remote {
        return "remote"
    }
    return lbeName()
}

function beStart(path: string, args: string): bool {
    if g_remote {
        return rbeStart(path, args)
    }
    return lbeStart(path, args)
}

function beContinue(): string {
    if g_remote {
        return rbeContinue()
    }
    return lbeContinue()
}

function beStep(): string {
    if g_remote {
        return rbeStep()
    }
    return lbeStep()
}

function beRegs(): string {
    if g_remote {
        return rbeRegs()
    }
    return lbeRegs()
}

function beReg(name: string): int {
    if g_remote {
        return rbeReg(name)
    }
    return lbeReg(name)
}

/* 读 n 个 8 字节字（返回每个字的字节数组拼接后的字节串由调用方组装） */
function beRead(addr: int, n: int): Vector<int> {
    if g_remote {
        return rbeRead(addr, n)
    }
    return lbeRead(addr, n)
}

function beWrite(addr: int, bytes: Vector<int>): bool {
    if g_remote {
        return rbeWrite(addr, bytes)
    }
    return lbeWrite(addr, bytes)
}

function beBreak(addr: int, enable: bool): bool {
    if g_remote {
        return rbeBreak(addr, enable)
    }
    return lbeBreak(addr, enable)
}

function beBt(n: int): Vector<int> {
    if g_remote {
        return rbeBt(n)
    }
    return lbeBt(n)
}

function beKill(): void {
    if g_remote {
        rbeKill()
        return
    }
    lbeKill()
}

function beQuit(): void {
    if g_remote {
        rbeQuit()
    }
}

function beRip(): int {
    if g_remote {
        return rbeRip()
    }
    return lbeRip()
}

function beExited(): bool {
    if g_remote {
        return rbeExited()
    }
    return lbeExited()
}

function beExitCode(): int {
    if g_remote {
        return rbeExitCode()
    }
    return lbeExitCode()
}

function beImageBase(): int {
    if g_remote {
        return rbeImageBase()
    }
    return lbeImageBase()
}
