// ============================================================================
// dbg_local_linux —— Linux 本地调试后端（ptrace，x86-64）
//
// 全部通过 rt_sys_call 直接发起系统调用（不依赖 libc）：
//   fork(57) / execve(59) / wait4(61) / kill(62) / exit(60)
//   ptrace(101): TRACEME=0 PEEKDATA=2 POKEDATA=5 CONT=7 SINGLESTEP=9
//                GETREGS=12 SETREGS=13
//
// user_regs_struct（x86-64，27×8=216 字节）关键偏移：
//   r15@0 r14@8 r13@16 r12@24 rbp@32 rbx@40 r11@48 r10@56
//   r9@64 r8@72 rax@80 rcx@88 rdx@96 rsi@104 rdi@112
//   orig_rax@120 rip@128 cs@136 eflags@144 rsp@152 ss@160
//
// wait4 状态字：WIFSTOPPED(s) = (s & 0xff) == 0x7f，WSTOPSIG = (s >> 8) & 0xff
//               WIFEXITED(s)  = (s & 0x7f) == 0，WEXITSTATUS = (s >> 8) & 0xff
// ============================================================================

var lbe_pid: int = 0
var lbe_imageBase: int = 0
var lbe_exited: bool = false
var lbe_exitCode: int = 0
var lbe_started: bool = false
var lbe_regs: Buffer
var lbe_status: Buffer
var lbe_word: Buffer
var lbe_bpAddr: Vector<int> = []
var lbe_bpOrig: Vector<int> = []
var lbe_bpReinsert: int = -1
var lbe_stepping: bool = false
var lbe_inited: bool = false

function lbeName(): string {
    return "local-linux"
}

/* 从标准输入读一行（read(0, buf, 1) 逐字节） */
var lbe_inbuf: Buffer
function dbgReadLine(): string {
    if lbe_inbuf == nil {
        lbe_inbuf = new Buffer()
        lbe_inbuf.resize(8)
        *((Ptr<int>)((int)lbe_inbuf.data + 0)) = 0
    }
    var out = ""
    var guard = 0
    while guard < 2000 {
        var n = rt_sys_call(0, 0, lbe_inbuf.data, 1, 0, 0, 0)
        if n <= 0 {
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

function lbeInitBuf(): void {
    if lbe_inited {
        return
    }
    lbe_inited = true
    lbe_regs = new Buffer()
    lbe_regs.resize(256)
    lbe_status = new Buffer()
    lbe_status.resize(8)
    lbe_word = new Buffer()
    lbe_word.resize(8)
    var i = 0
    while i < 256 {
        *((Ptr<int>)((int)lbe_regs.data + i)) = 0
        i += 1
    }
    i = 0
    while i < 8 {
        *((Ptr<int>)((int)lbe_status.data + i)) = 0
        *((Ptr<int>)((int)lbe_word.data + i)) = 0
        i += 1
    }
}

function lbePtrace(req: int, addr: int, data: int): int {
    return rt_sys_call(SysNo.Ptrace, req, lbe_pid, addr, data, 0, 0)
}

function lbeWaitPid(): int {
    *((Ptr<int>)((int)lbe_status.data + 0)) = 0
    rt_sys_call(SysNo.Wait4, lbe_pid, lbe_status.data, 0, 0, 0, 0)
    return *((Ptr<int>)((int)lbe_status.data + 0))
}

function lbePeekWord(addr: int): int {
    return lbePtrace(PtraceReq.PeekData, addr, 0)
}

function lbePokeWord(addr: int, w: int): void {
    lbePtrace(PtraceReq.PokeData, addr, w)
}

function lbeGetRegs(): bool {
    lbeInitBuf()
    if lbePtrace(PtraceReq.GetRegs, 0, lbe_regs.data) < 0 {
        return false
    }
    return true
}

function lbeSetRegs(): void {
    lbePtrace(PtraceReq.SetRegs, 0, lbe_regs.data)
}

/* 寄存器名 → user_regs_struct 偏移（找不到 -1） */
function lbeRegOff(name: string): int {
    if name == "r15" {
        return 0
    }
    if name == "r14" {
        return 8
    }
    if name == "r13" {
        return 16
    }
    if name == "r12" {
        return 24
    }
    if name == "rbp" {
        return 32
    }
    if name == "rbx" {
        return 40
    }
    if name == "r11" {
        return 48
    }
    if name == "r10" {
        return 56
    }
    if name == "r9" {
        return 64
    }
    if name == "r8" {
        return 72
    }
    if name == "rax" {
        return 80
    }
    if name == "rcx" {
        return 88
    }
    if name == "rdx" {
        return 96
    }
    if name == "rsi" {
        return 104
    }
    if name == "rdi" {
        return 112
    }
    if name == "rip" {
        return 128
    }
    if name == "eflags" {
        return 144
    }
    if name == "rsp" {
        return 152
    }
    return -1
}

function lbeReg(name: string): int {
    var off = lbeRegOff(name)
    if off < 0 || !lbeGetRegs() {
        return 0
    }
    return *((Ptr<int>)((int)lbe_regs.data + off))
}

function lbeSetReg(name: string, v: int): void {
    var off = lbeRegOff(name)
    if off < 0 || !lbeGetRegs() {
        return
    }
    *((Ptr<int>)((int)lbe_regs.data + off)) = v
    lbeSetRegs()
}

function lbeRegs(): string {
    if !lbeGetRegs() {
        return "0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0"
    }
    var out = (string)*((Ptr<int>)((int)lbe_regs.data + 128)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 152)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 32)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 80)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 40)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 88)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 96)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 104)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 112)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 72)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 64)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 56)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 48)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 24)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 16)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 8)) + " " +
              (string)*((Ptr<int>)((int)lbe_regs.data + 0))
    return out
}

/* 读 n 个 8 字节（逐字 PEEKDATA） */
function lbeRead(addr: int, n: int): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < n * 8 {
        out.add(0)
        i += 1
    }
    i = 0
    while i < n {
        var w = lbePeekWord(addr + i * 8)
        var j = 0
        while j < 8 {
            out[i * 8 + j] = (w >> (j * 8)) & 255
            j += 1
        }
        i += 1
    }
    return out
}

function lbeWrite(addr: int, bytes: Vector<int>): bool {
    if bytes.length == 0 {
        return false
    }
    var i = 0
    while i + 8 <= bytes.length {
        var w = 0
        var j = 0
        while j < 8 {
            w = w | ((bytes[i + j] & 255) << (j * 8))
            j += 1
        }
        lbePokeWord(addr + i, w)
        i += 8
    }
    return true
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

function lbeInsertBp(addr: int): void {
    var w = lbePeekWord(addr)
    lbePokeWord(addr, (w & (0 - 256)) | 204)
}

function lbeBreak(addr: int, enable: bool): bool {
    var idx = lbeBpIndex(addr)
    if enable {
        if idx >= 0 {
            return true
        }
        lbe_bpAddr.add(addr)
        lbe_bpOrig.add(lbePeekWord(addr))
        lbeInsertBp(addr)
        return true
    }
    if idx < 0 {
        return true
    }
    lbePokeWord(addr, lbe_bpOrig[idx])
    lbe_bpAddr.remove(idx)
    lbe_bpOrig.remove(idx)
    return true
}

function lbeBt(n: int): Vector<int> {
    var out: Vector<int> = []
    if !lbeGetRegs() {
        return out
    }
    var rbp = *((Ptr<int>)((int)lbe_regs.data + 32))
    var i = 0
    while i < n && rbp > 0 {
        var next = lbePeekWord(rbp)
        var ret = lbePeekWord(rbp + 8)
        if ret <= 0 {
            i = n
        } else {
            out.add(ret)
            rbp = next
            i += 1
        }
    }
    return out
}

/* 等待并处理一次停止，返回 "stop" / "exit N" / "exc sig rip" */
function lbeWait(): string {
    while true {
        var st = lbeWaitPid()
        if (st & 127) == 0 {
            lbe_exited = true
            lbe_exitCode = (st >> 8) & 255
            return "exit " + (string)lbe_exitCode
        }
        if (st & 255) == 127 {
            var sig = (st >> 8) & 255
            if sig == 5 {
                if lbe_stepping {
                    lbe_stepping = false
                    if lbe_bpReinsert >= 0 {
                        lbeInsertBp(lbe_bpReinsert)
                        lbe_bpReinsert = -1
                    }
                    return "stop"
                }
                var hit = lbeReg("rip") - 1
                var idx = lbeBpIndex(hit)
                if idx >= 0 {
                    lbePokeWord(hit, lbe_bpOrig[idx])
                    lbe_bpReinsert = hit
                    lbeSetReg("rip", hit)
                }
                return "stop"
            }
            if sig == 19 || sig == 20 {
                return "stop"
            }
            return "exc " + (string)sig + " " + (string)lbeReg("rip")
        }
    }
    return "stop"
}

/* 构造 argv 并 fork+execve；返回是否成功启动 */
function lbeStart(path: string, args: string): bool {
    lbeInitBuf()
    var parts: Vector<string> = []
    parts.add(path)
    for a in dbgSplit(args) {
        parts.add(a)
    }
    var n = parts.length
    var keep: Vector<Buffer> = []
    var argvBuf = new Buffer()
    argvBuf.resize((n + 1) * 8)
    var i = 0
    while i < n {
        var s = parts[i]
        var b = new Buffer()
        b.resize(s.length + 1)
        var j = 0
        while j < s.length {
            *((Ptr<int>)((int)b.data + j)) = s.charCodeAt(j)
            j += 1
        }
        *((Ptr<int>)((int)b.data + s.length)) = 0
        keep.add(b)
        *((Ptr<int>)((int)argvBuf.data + (i * 8))) = b.data
        i += 1
    }
    *((Ptr<int>)((int)argvBuf.data + (n * 8))) = 0
    var envBuf = new Buffer()
    envBuf.resize(8)
    *((Ptr<int>)((int)envBuf.data + 0)) = 0
    var pathBuf = keep[0]

    var child = rt_sys_call(SysNo.Fork, 0, 0, 0, 0, 0, 0)
    if child == 0 {
        rt_sys_call(SysNo.Ptrace, 0, 0, 0, 0, 0, 0)
        rt_sys_call(SysNo.Execve, pathBuf.data, argvBuf.data, envBuf.data, 0, 0, 0)
        rt_sys_call(SysNo.Exit, 127, 0, 0, 0, 0, 0)
    }
    lbe_pid = child
    if child < 0 {
        return false
    }
    lbe_started = true
    lbe_exited = false
    lbeWaitPid()
    return true
}

function lbeContinue(): string {
    /* 停在断点上时原字节已恢复：先单步越过（lbeWait 会插回 0xCC），再继续 */
    if lbe_bpReinsert >= 0 {
        lbe_stepping = true
        lbePtrace(PtraceReq.SingleStep, 0, 0)
        var r = lbeWait()
        lbe_stepping = false
        if r != "stop" {
            return r
        }
        lbePtrace(PtraceReq.Cont, 0, 0)
        return lbeWait()
    }
    lbe_stepping = false
    lbePtrace(PtraceReq.Cont, 0, 0)
    return lbeWait()
}

function lbeStep(): string {
    lbe_stepping = true
    lbePtrace(PtraceReq.SingleStep, 0, 0)
    return lbeWait()
}

function lbeKill(): void {
    if lbe_pid > 0 {
        rt_sys_call(SysNo.Kill, lbe_pid, 9, 0, 0, 0, 0)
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
