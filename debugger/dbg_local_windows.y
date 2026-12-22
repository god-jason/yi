// ============================================================================
// dbg_local_windows —— Windows 本地调试后端（Win32 调试 API）
//
// 提供 lbe_* 系列函数（见 dbg_backend.y 的说明）。结构偏移（x64）：
//   DEBUG_EVENT           code@0 pid@4 tid@8
//     CREATE_PROCESS       hProcess@24 hThread@32 lpBaseOfImage@40
//     EXCEPTION            code@16 addr@32
//     EXIT_PROCESS         code@16
//   CONTEXT(1232)         flags@0x30 eflags@0x40(8B:SegGs/SegSs/EFlags)
//                         rax@0x78 rcx@0x80 rdx@0x88 rbx@0x90
//                         rsp@0x98 rbp@0xA0 rsi@0xA8 rdi@0xB0
//                         r8@0xB8 r9@0xC0 r10@0xC8 r11@0xD0
//                         r12@0xD8 r13@0xE0 r14@0xE8 r15@0xF0 rip@0xF8
//   STARTUPINFOA(104) / PROCESS_INFORMATION(24)
// ============================================================================

extern function CreateProcessA(app: int, cmd: int, pa: int, ta: int, inherit: int,
                               flags: int, env: int, dir: int, si: int, pi: int): int
extern function WaitForDebugEvent(ev: int, ms: int): int
extern function ContinueDebugEvent(pid: int, tid: int, st: int): int
extern function GetThreadContext(h: int, ctx: int): int
extern function SetThreadContext(h: int, ctx: int): int
extern function ReadProcessMemory(h: int, addr: int, buf: int, n: int, got: int): int
extern function WriteProcessMemory(h: int, addr: int, buf: int, n: int, got: int): int
extern function OpenThread(access: int, inherit: int, tid: int): int
extern function TerminateProcess(h: int, code: int): int
extern function DebugActiveProcessStop(pid: int): int
extern function CloseHandle(h: int): int
extern function GetStdHandle(kind: int): int
extern function ReadFile(h: int, buf: int, n: int, done: int, ov: int): int

var lbe_ev: Buffer
var lbe_ctx: Buffer
var lbe_tmp: Buffer
var lbe_si: Buffer
var lbe_pi: Buffer
var lbe_hProcess: int = 0
var lbe_hThread: int = 0
var lbe_pid: int = 0
var lbe_tid: int = 0
var lbe_imageBase: int = 0
var lbe_exited: bool = false
var lbe_exitCode: int = 0
var lbe_started: bool = false
/* 用户断点：地址 / 原字节 / 刚命中待重插的地址 */
var lbe_bpAddr: Vector<int> = []
var lbe_bpOrig: Vector<int> = []
var lbe_bpReinsert: int = -1

function lbeName(): string {
    return "local-windows"
}

/* 从标准输入读一行（前端命令循环用；回车/换行结束） */
var lbe_inbuf: Buffer
function dbgReadLine(): string {
    if lbe_inbuf == nil {
        lbe_inbuf = new Buffer()
        lbe_inbuf.resize(16)
        *((Ptr<int>)((int)lbe_inbuf.data + 4)) = 0
    }
    var out = ""
    var guard = 0
    while guard < 2000 {
        *((Ptr<int>)((int)lbe_inbuf.data + 4)) = 0
        ReadFile(GetStdHandle(-10), lbe_inbuf.data, 1, lbe_inbuf.data + 4, 0)
        var n = *((Ptr<int>)((int)lbe_inbuf.data + 4)) & 4294967295
        if n == 0 {
            return out
        }
        var ch = *((Ptr<int>)((int)lbe_inbuf.data + 0)) & 255
        if ch == '\n' {
            return out
        }
        if ch != '\r' {
            out = out + lbe_inbuf.textAt(0, 1)
        }
        guard += 1
    }
    return out
}

function lbeZero(b: Buffer): void {
    var i = 0
    while i < b.length() {
        *((Ptr<int>)((int)b.data + i)) = 0
        i += 1
    }
}

function lbePeek8(addr: int): int {
    ReadProcessMemory(lbe_hProcess, addr, lbe_tmp.data, 8, 0)
    return *((Ptr<int>)((int)lbe_tmp.data + 0))
}

function lbePoke1(addr: int, v: int): void {
    *((Ptr<int>)((int)lbe_tmp.data + 0)) = v & 255
    WriteProcessMemory(lbe_hProcess, addr, lbe_tmp.data, 1, 0)
}

function lbeCtx(): int {
    *((Ptr<int>)((int)lbe_ctx.data + (0x30))) = 0x00100007
    GetThreadContext(lbe_hThread, lbe_ctx.data)
    return lbe_ctx.data
}

function lbeSetCtx(): void {
    *((Ptr<int>)((int)lbe_ctx.data + (0x30))) = 0x00100007
    SetThreadContext(lbe_hThread, lbe_ctx.data)
}

function lbeStart(path: string, args: string): bool {
    lbe_ev = new Buffer()
    lbe_ctx = new Buffer()
    lbe_tmp = new Buffer()
    lbe_si = new Buffer()
    lbe_pi = new Buffer()
    lbe_ev.resize(256)
    lbe_ctx.resize(1232)
    lbe_tmp.resize(64)
    lbe_si.resize(104)
    lbe_pi.resize(24)
    lbeZero(lbe_ev)
    lbeZero(lbe_ctx)
    lbeZero(lbe_tmp)
    lbeZero(lbe_si)
    lbeZero(lbe_pi)
    *((Ptr<int>)((int)lbe_si.data + 0)) = 104

    var cmd = path
    if args.length > 0 {
        cmd = cmd + " " + args
    }
    var cmdBuf = new Buffer()
    cmdBuf.resize(cmd.length + 1)
    var i = 0
    while i < cmd.length {
        *((Ptr<int>)((int)cmdBuf.data + i)) = cmd.charCodeAt(i)
        i += 1
    }
    *((Ptr<int>)((int)cmdBuf.data + cmd.length)) = 0

    if CreateProcessA(0, cmdBuf.data, 0, 0, 0, 2, 0, 0, lbe_si.data, lbe_pi.data) == 0 {
        return false
    }
    /* PROCESS_INFORMATION: hProcess@0 hThread@8 dwProcessId@16 dwThreadId@20 */
    lbe_hProcess = *((Ptr<int>)((int)lbe_pi.data + 0))
    lbe_hThread = *((Ptr<int>)((int)lbe_pi.data + 8))
    lbe_pid = *((Ptr<int>)((int)lbe_pi.data + 16)) & 4294967295
    lbe_tid = (*((Ptr<int>)((int)lbe_pi.data + 16)) >> 32) & 4294967295
    lbe_exited = false
    lbe_started = true
    /* 等第一个事件（CREATE_PROCESS → loader 断点） */
    lbeWait()
    return true
}

/* 等待并处理调试事件，返回 "stop" / "exit N" / "exc code addr" */
function lbeWait(): string {
    while true {
        lbeZero(lbe_ev)
        if WaitForDebugEvent(lbe_ev.data, 0xFFFFFFFF) == 0 {
            lbe_exited = true
            return "exit " + (string)lbe_exitCode
        }
        var code = *((Ptr<int>)((int)lbe_ev.data + 0)) & 4294967295
        lbe_pid = *((Ptr<int>)((int)lbe_ev.data + 4)) & 4294967295
        lbe_tid = *((Ptr<int>)((int)lbe_ev.data + 8)) & 4294967295
        if code == 5 {
            lbe_exitCode = *((Ptr<int>)((int)lbe_ev.data + 16)) & 4294967295
            lbe_exited = true
            ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
            return "exit " + (string)lbe_exitCode
        }
        if code == 3 {
            lbe_hProcess = *((Ptr<int>)((int)lbe_ev.data + 24))
            lbe_hThread = *((Ptr<int>)((int)lbe_ev.data + 32))
            lbe_imageBase = *((Ptr<int>)((int)lbe_ev.data + 40))
            ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
        } else if code == 1 {
            var excCode = *((Ptr<int>)((int)lbe_ev.data + 16)) & 4294967295
            var excAddr = *((Ptr<int>)((int)lbe_ev.data + 32))
            if excCode == DbgConst.ExceptionSingleStep {
                /* 单步完成：把刚命中的断点字节插回去 */
                if lbe_bpReinsert >= 0 {
                    lbePoke1(lbe_bpReinsert, DbgConst.Int3)
                    lbe_bpReinsert = -1
                }
                ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
                return "stop"
            }
            if excCode == DbgConst.ExceptionBreakpoint {
                var hit = excAddr - 1
                var idx = lbeBpIndex(hit)
                lbe_hThread = OpenThread(0x1FFFFF, 0, lbe_tid)
                if idx >= 0 {
                    lbePoke1(hit, lbe_bpOrig[idx])
                    lbe_bpReinsert = hit
                    var cp = lbeCtx()
                    *((Ptr<int>)((int)cp + CtxOff.Rip)) = hit
                    lbeSetCtx()
                }
                return "stop"
            }
            lbe_hThread = OpenThread(0x1FFFFF, 0, lbe_tid)
            return "exc " + (string)excCode + " " + (string)excAddr
        } else {
            ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
        }
    }
    return "stop"
}

function lbeContinue(): string {
    /* 停在断点上时原字节已恢复：先单步越过，lbeWait 处理单步事件时会把 0xCC 插回，
     * 然后再继续等待下一个调试事件（否则断点会永久失效）。 */
    if lbe_bpReinsert >= 0 {
        var cp = lbeCtx()
        var raw = *((Ptr<int>)((int)cp + CtxOff.EFlags))
        var fl = (raw >> 32) & 4294967295
        *((Ptr<int>)((int)cp + CtxOff.EFlags)) = (raw & 4294967295) | ((fl | 256) << 32)
        lbeSetCtx()
        ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
        var r = lbeWait()
        if r != "stop" {
            return r
        }
        return lbeWait()
    }
    ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
    return lbeWait()
}

function lbeStep(): string {
    var cp = lbeCtx()
    var raw = *((Ptr<int>)((int)cp + CtxOff.EFlags))
    var fl = (raw >> 32) & 4294967295
    *((Ptr<int>)((int)cp + CtxOff.EFlags)) = (raw & 4294967295) | ((fl | 256) << 32)
    lbeSetCtx()
    ContinueDebugEvent(lbe_pid, lbe_tid, DbgConst.Continue)
    return lbeWait()
}

/* 寄存器偏移表：名字 → CONTEXT 内偏移 */
function lbeRegOff(name: string): int {
    if name == "rip" {
        return 0xF8
    }
    if name == "rsp" {
        return 0x98
    }
    if name == "rbp" {
        return 0xA0
    }
    if name == "rax" {
        return 0x78
    }
    if name == "rbx" {
        return 0x90
    }
    if name == "rcx" {
        return 0x80
    }
    if name == "rdx" {
        return 0x88
    }
    if name == "rsi" {
        return 0xA8
    }
    if name == "rdi" {
        return 0xB0
    }
    if name == "r8" {
        return 0xB8
    }
    if name == "r9" {
        return 0xC0
    }
    if name == "r10" {
        return 0xC8
    }
    if name == "r11" {
        return 0xD0
    }
    if name == "r12" {
        return 0xD8
    }
    if name == "r13" {
        return 0xE0
    }
    if name == "r14" {
        return 0xE8
    }
    if name == "r15" {
        return 0xF0
    }
    if name == "eflags" {
        return 0x40
    }
    return -1
}

function lbeReg(name: string): int {
    var off = lbeRegOff(name)
    if off < 0 {
        return 0
    }
    var cp = lbeCtx()
    if off == 0x40 {
        return (*((Ptr<int>)((int)cp + off)) >> 32) & 4294967295
    }
    return *((Ptr<int>)((int)cp + off))
}

function lbeRegs(): string {
    var cp = lbeCtx()
    return (string)*((Ptr<int>)((int)cp + (0xF8))) + " " + (string)*((Ptr<int>)((int)cp + (0x98))) + " " +
           (string)*((Ptr<int>)((int)cp + (0xA0))) + " " + (string)*((Ptr<int>)((int)cp + (0x78))) + " " +
           (string)*((Ptr<int>)((int)cp + (0x90))) + " " + (string)*((Ptr<int>)((int)cp + (0x80))) + " " +
           (string)*((Ptr<int>)((int)cp + (0x88))) + " " + (string)*((Ptr<int>)((int)cp + (0xA8))) + " " +
           (string)*((Ptr<int>)((int)cp + (0xB0))) + " " + (string)*((Ptr<int>)((int)cp + (0xB8))) + " " +
           (string)*((Ptr<int>)((int)cp + (0xC0))) + " " + (string)*((Ptr<int>)((int)cp + (0xC8))) + " " +
           (string)*((Ptr<int>)((int)cp + (0xD0))) + " " + (string)*((Ptr<int>)((int)cp + (0xD8))) + " " +
           (string)*((Ptr<int>)((int)cp + (0xE0))) + " " + (string)*((Ptr<int>)((int)cp + (0xE8))) + " " +
           (string)*((Ptr<int>)((int)cp + (0xF0)))
}

function lbeRead(addr: int, n: int): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < n * 8 {
        out.add(0)
        i += 1
    }
    if n <= 0 {
        return out
    }
    var buf = new Buffer()
    buf.resize(n * 8)
    lbeZero(buf)
    ReadProcessMemory(lbe_hProcess, addr, buf.data, n * 8, 0)
    i = 0
    while i < n * 8 {
        out[i] = *((Ptr<int>)((int)buf.data + i)) & 255
        i += 1
    }
    return out
}

function lbeWrite(addr: int, bytes: Vector<int>): bool {
    if bytes.length == 0 {
        return false
    }
    var buf = new Buffer()
    buf.resize(bytes.length)
    var i = 0
    while i < bytes.length {
        *((Ptr<int>)((int)buf.data + i)) = bytes[i] & 255
        i += 1
    }
    return WriteProcessMemory(lbe_hProcess, addr, buf.data, bytes.length, 0) != 0
}

function lbeBpIndex(addr: int): int {
    var i = 0
    while i < lbe_bpAddr.length {
        if lbe_bpAddr[i] == addr {
            return i
        }
        i += 1
    }
    return -1
}

function lbeBreak(addr: int, enable: bool): bool {
    var idx = lbeBpIndex(addr)
    if enable {
        if idx >= 0 {
            return true
        }
        var orig = lbePeek8(addr)
        lbe_bpAddr.add(addr)
        lbe_bpOrig.add(orig)
        lbePoke1(addr, DbgConst.Int3)
        return true
    }
    if idx < 0 {
        return true
    }
    lbePoke1(addr, lbe_bpOrig[idx] & 255)
    lbe_bpAddr.remove(idx)
    lbe_bpOrig.remove(idx)
    return true
}

function lbeBt(n: int): Vector<int> {
    var out: Vector<int> = []
    var rbp = lbeReg("rbp")
    var i = 0
    while i < n && rbp > 0 {
        var next = lbePeek8(rbp)
        var ret = lbePeek8(rbp + 8)
        if ret < lbe_imageBase || ret > lbe_imageBase + 0x800000 {
            i = n
        } else {
            out.add(ret)
            rbp = next
            i += 1
        }
    }
    return out
}

function lbeKill(): void {
    if lbe_hProcess != 0 {
        TerminateProcess(lbe_hProcess, 0)
        DebugActiveProcessStop(lbe_pid)
    }
}

function lbeRip(): int {
    return lbeReg("rip")
}

function lbeExited(): bool {
    return lbe_exited
}

function lbeExitCode(): int {
    return lbe_exitCode
}

function lbeImageBase(): int {
    return lbe_imageBase
}
