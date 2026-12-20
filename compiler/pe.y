// ============================================================================
// YI 正式编译器 —— 自研 PE32+ 链接器（COFF 目标文件 + 静态库 → Windows 可执行）
//
// 设计说明：
//   输入：yi 自己汇编出的 COFF 目标文件（coff.y）、运行时静态库 libyirt.a
//        （GNU ar 归档，内含 gcc 编译的 COFF 成员）。
//   输出：PE32+ 控制台可执行文件，全程不调用 gcc / link.exe。
//
//   链接流程：
//     1. 解析主目标文件，按需从归档中"拉取"定义了未解析符号的成员；
//     2. 按类别合并节（.text / .rdata / .pdata / .xdata / .data），布局 RVA；
//     3. 应用重定位：REL32 / ADDR64 / ADDR32 / ADDR32NB；
//     4. 未解析符号按导入处理：__imp_X 指向 IAT 槽，X 生成 jmp [IAT] 形参；
//        生成导入目录（描述符 + ILT + IAT + hint/name + DLL 名）；
//     5. 写 PE 头、节表与入口桩（先调用 .ctors 构造，再调 main，最后 ExitProcess）。
// ============================================================================

/* 输出节：合并后的 .text/.rdata/... */
class PeSec {
    var name: string = ""
    var chars: int = 0
    var data: Buffer
    var rva: int = 0
    var rawPtr: int = 0
    var virtSize: int = 0
    var align: int = 16

    init(name: string, chars: int, align: int) {
        this.name = name
        this.chars = chars
        this.align = align
        this.data = new Buffer()
        this.rva = 0
        this.rawPtr = 0
        this.virtSize = 0
    }

    size(): int {
        return this.data.length()
    }
}

/* 输入节在输出节中的落位 */
class PePlace {
    var img: int = 0
    var sec: int = 0
    var out: PeSec
    var off: int = 0

    init(img: int, sec: int, out: PeSec, off: int) {
        this.img = img
        this.sec = sec
        this.out = out
        this.off = off
    }
}

/* 一个待导入函数 */
class PeImp {
    var name: string = ""
    var orgName: string = ""     /* __imp_ 符号对应的真实导入名 */
    var dataSym: bool = false    /* true：__imp_X（数据槽） false：X（代码形参） */
    var slotOff: int = 0         /* IAT 槽在 .idata 内的偏移 */
    var thunkOff: int = 0        /* 形参在 .text 内的偏移（数据槽不用） */
    var nameOff: int = 0         /* hint/name 在 .idata 内的偏移 */

    init(name: string, orgName: string, dataSym: bool) {
        this.name = name
        this.orgName = orgName
        this.dataSym = dataSym
        this.slotOff = 0
        this.thunkOff = 0
        this.nameOff = 0
    }
}

/* 一个 DLL 的导入分组 */
class PeDll {
    var dll: string = ""
    var imps: Vector<PeImp>
    var iltOff: int = 0
    var iatOff: int = 0
    var nameOff: int = 0

    init(dll: string) {
        this.dll = dll
        this.imps = []
        this.iltOff = 0
        this.iatOff = 0
        this.nameOff = 0
    }
}

/* 构造调用项：.ctors 节里的一项（目标符号在某个映像里的原始索引） */
class PeCtor {
    var img: int = 0
    var ref: string = ""

    init(img: int, ref: string) {
        this.img = img
        this.ref = ref
    }
}

class PeLinker {
    var objPath: string = ""
    /* 参与链接的目标文件（用户单元 + 各库单元） */
    var objs: Vector<string>
    var images: Vector<CoffImage>
    var places: Vector<PePlace>
    var text: PeSec
    var rdata: PeSec
    var pdata: PeSec
    var xdata: PeSec
    var dataSec: PeSec
    var idata: PeSec
    var edata: PeSec
    var outs: Vector<PeSec>
    var globals: Map<string, int>
    var imports: Vector<PeImp>
    var dlls: Vector<PeDll>
    /* 导出表："导出名 内部符号名"（export 函数） */
    var exports: Vector<string>
    var dllName: string = "program.exe"
    var errors: int = 0
    var stubSize: int = 0
    var thunkSize: int = 0
    var imageBase: int = 0
    var entryRva: int = 0
    var ctors: Vector<PeCtor>
    var verbose: bool = false

    init(objPath: string) {
        this.objPath = objPath
        this.objs = []
        if objPath.length > 0 {
            this.objs.add(objPath)
        }
        this.images = []
        this.places = []
        this.text = new PeSec(".text", 0x60000020, 16)
        this.rdata = new PeSec(".rdata", 0x40000040, 16)
        this.pdata = new PeSec(".pdata", 0x40000040, 4)
        this.xdata = new PeSec(".xdata", 0x40000040, 4)
        this.dataSec = new PeSec(".data", 0xC0000040, 32)
        this.idata = new PeSec(".idata", 0xC0000040, 4)
        this.edata = new PeSec(".edata", 0x40000040, 4)
        this.outs = []
        this.outs.add(this.text)
        this.outs.add(this.rdata)
        this.outs.add(this.pdata)
        this.outs.add(this.xdata)
        this.outs.add(this.edata)
        this.outs.add(this.dataSec)
        this.outs.add(this.idata)
        this.globals = new Map<string, int>()
        this.imports = []
        this.dlls = []
        this.exports = []
        this.ctors = []
        this.imageBase = 0x140000000
        this.errors = 0
    }

    err(msg: string): void {
        this.errors += 1
        print("yi: 链接错误：" + msg)
    }

    /* ------------------------------------------------------------ 符号收集 */

    /* 已定义的外部符号（先到先得） */
    definedNames(): Map<string, int> {
        var m = new Map<string, int>()
        for img in this.images {
            for s in img.syms {
                if s.sec > 0 && s.external {
                    if !m.has(s.name) {
                        m[s.name] = 1
                    }
                }
            }
        }
        return m
    }

    /* 未解析符号，按重定位扫描顺序返回（与哈希表遍历顺序无关，保证可复现） */
    neededOrder(): Vector<string> {
        var defs = this.definedNames()
        var need = new Map<string, int>()
        var order: Vector<string> = []
        for img in this.images {
            for sec in img.secs {
                for r in sec.relocs {
                    var nm = img.symRefName(r.sym)
                    if nm.length == 0 {
                        continue
                    }
                    var si = img.findSym(nm)
                    if si < 0 {
                        if !defs.has(nm) && !need.has(nm) {
                            need[nm] = 1
                            order.add(nm)
                        }
                    }
                }
            }
        }
        return order
    }

    /* 归档成员按需拉取，直到没有新符号。
     * 正式编译器不再链接 bootstrap/libyirt.a：内置类型由 runtime/ 的
     * YI 代码与用户程序一起编译进同一个目标文件，因此这里没有外部静态库。 */
    pullArchives(): void {
    }

    /* ------------------------------------------------------------ 导入准备 */

    isKernelName(name: string): bool {
        return name == "Sleep" || name == "GetCurrentProcessId" || name == "ExitProcess" ||
               name == "GetStdHandle" || name == "WriteFile" || name == "GetModuleHandleA" ||
               name == "GetCommandLineA" || name == "QueryPerformanceCounter" ||
               name == "QueryPerformanceFrequency" || name == "SetConsoleOutputCP" ||
               name == "SetConsoleCP" || name == "GetConsoleOutputCP" ||
               name == "GetSystemTimeAsFileTime" || name == "GetConsoleMode" ||
               name == "CreateDirectoryA" || name == "RemoveDirectoryA" ||
               name == "DeleteFileA" || name == "GetFileAttributesA" ||
               name == "SetCurrentDirectoryA" || name == "GetCurrentDirectoryA" ||
               name == "GetEnvironmentVariableA" || name == "SetEnvironmentVariableA" ||
               name == "GetTickCount64" || name == "OutputDebugStringA" ||
               /* 线程与同步（modules/thread、modules/sync） */
               name == "CreateThread" || name == "WaitForSingleObject" ||
               name == "CloseHandle" || name == "GetCurrentThreadId" ||
               name == "ExitThread" || name == "InitializeCriticalSection" ||
               name == "EnterCriticalSection" || name == "LeaveCriticalSection" ||
               name == "DeleteCriticalSection" || name == "CreateSemaphoreA" ||
               name == "ReleaseSemaphore" || name == "CreateEventA" ||
               name == "SetEvent" || name == "ResetEvent" ||
               name == "TryEnterCriticalSection" ||
               /* 运行时堆分配锁（plat_windows.y 的 CreateMutexA/ReleaseMutex） */
               name == "CreateMutexA" || name == "ReleaseMutex" ||
               name == "OpenMutexA" || name == "GetLastError" ||
               /* 目录遍历（File.listDir） */
               name == "FindFirstFileA" || name == "FindNextFileA" || name == "FindClose" ||
               /* 调试器（debugger/yidbg.y）所需的调试与进程 API */
               name == "CreateProcessA" || name == "WaitForDebugEvent" ||
               name == "ContinueDebugEvent" || name == "GetThreadContext" ||
               name == "SetThreadContext" || name == "ReadProcessMemory" ||
               name == "WriteProcessMemory" || name == "OpenThread" ||
               name == "TerminateProcess" || name == "GetExitCodeProcess" ||
               name == "DebugActiveProcessStop" || name == "ReadFile" ||
               name == "SuspendThread" || name == "ResumeThread"
    }

    /* winsock2（modules/net）：需要 ws2_32.dll */
    isWs2Name(name: string): bool {
        return name == "WSAStartup" || name == "WSACleanup" || name == "socket" ||
               name == "bind" || name == "listen" || name == "accept" ||
               name == "connect" || name == "send" || name == "recv" ||
               name == "closesocket" || name == "htons" || name == "htonl" ||
               name == "inet_addr" || name == "setsockopt" || name == "getsockopt" ||
               name == "shutdown" || name == "sendto" || name == "recvfrom" ||
               name == "getsockname"
    }

    /* 把未解析符号登记为导入：__imp_X 走 IAT 槽，X 走代码形参 */
    prepareImports(): void {
        var need = this.neededOrder()
        for nm in need {
            /* yi/编译器内部符号必须是本目标文件里定义好的，不能被当成 DLL 导入 */
            if nm.startsWith("_YI_") || nm.startsWith("yi_") {
                this.err("未定义的编译器内部符号 '" + nm + "'")
                continue
            }
            var dataSym = false
            var org = nm
            if nm.startsWith("__imp_") {
                dataSym = true
                org = nm.substring(6, nm.length - 6)
            }
            var imp = new PeImp(nm, org, dataSym)
            this.imports.add(imp)
            var dll = "msvcrt.dll"
            if this.isKernelName(org) {
                dll = "kernel32.dll"
            }
            if this.isWs2Name(org) {
                dll = "ws2_32.dll"
            }
            this.addToDll(dll, imp)
        }
        /* 入口桩需要一个指向 ExitProcess 的 IAT 槽 */
        if this.findExitImport() == nil {
            var e2 = new PeImp("__imp_ExitProcess", "ExitProcess", true)
            this.imports.add(e2)
            this.addToDll("kernel32.dll", e2)
        }
    }

    /* 寻找 ExitProcess 的导入项（数据槽或代码形参皆可，槽地址通用） */
    findExitImport(): PeImp {
        var a = this.findImport("__imp_ExitProcess")
        if a != nil {
            return a
        }
        return this.findImport("ExitProcess")
    }

    findImport(name: string): PeImp {
        for i in this.imports {
            if i.name == name {
                return i
            }
        }
        return nil
    }

    addToDll(dll: string, imp: PeImp): void {
        for g in this.dlls {
            if g.dll == dll {
                g.imps.add(imp)
                return
            }
        }
        var g2 = new PeDll(dll)
        g2.imps.add(imp)
        this.dlls.add(g2)
    }

    /* ------------------------------------------------------------ 布局 */

    /* 调试节不进入映像 */
    isSkipped(img: CoffImage, idx: int): bool {
        var name = img.secs[idx].name
        return name.startsWith(".debug") || name.startsWith(".drectve") ||
               name.startsWith(".comment") || name.startsWith(".note") ||
               name.startsWith(".reloc")
    }

    secClass(img: CoffImage, idx: int): PeSec {
        var name = img.secs[idx].name
        if name.startsWith(".text") {
            return this.text
        }
        if name.startsWith(".rdata") {
            return this.rdata
        }
        if name.startsWith(".pdata") {
            return this.pdata
        }
        if name.startsWith(".xdata") {
            return this.xdata
        }
        /* .data / .bss / .ctors / 其它 */
        return this.dataSec
    }

    padTo(sec: PeSec, align: int): void {
        while sec.data.length() % align != 0 {
            sec.data.writeUint8(0)
        }
    }

    /* 计算入口桩与形参占用的 .text 前缀长度 */
    computeStub(): void {
        this.collectCtors()
        /* sub rsp,40 + 构造函数调用 + call yi_rt_args + mov rcx,[rax] + mov rdx,[rax+8]
           + call main + mov ecx,eax + call [ExitProcess] */
        this.stubSize = 4 + this.ctors.length * 5 + 5 + 3 + 4 + 5 + 2 + 6
        var nt = 0
        for i in this.imports {
            if !i.dataSym {
                nt += 1
            }
        }
        this.thunkSize = nt * 6
    }

    collectCtors(): void {
        var k = 0
        for img in this.images {
            var s = 0
            while s < img.secs.length {
                var sec = img.secs[s]
                if sec.name.startsWith(".ctors") {
                    for r in sec.relocs {
                        if r.kind == 1 {
                            this.ctors.add(new PeCtor(k, r.sym))
                        }
                    }
                }
                s += 1
            }
            k += 1
        }
    }

    placeSections(): void {
        /* 先放 .text 的前缀（桩 + 形参），再合并各输入节 */
        this.padTo(this.text, 16)
        while this.text.data.length() < this.stubSize + this.thunkSize {
            this.text.data.writeUint8(0)
        }
        var k = 0
        for img in this.images {
            var s = 0
            while s < img.secs.length {
                var src = img.secs[s]
                if this.isSkipped(img, s) {
                    s += 1
                    continue
                }
                var out = this.secClass(img, s)
                this.padTo(out, out.align)
                var off = out.data.length()
                out.data.appendBytes(src.data, 0, src.data.length())
                this.places.add(new PePlace(k, s + 1, out, off))
                s += 1
            }
            k += 1
        }
        /* 形参区已由 computeStub 预留；这里把每个导入的形参偏移定下来 */
        var thunkAt = this.stubSize
        for i in this.imports {
            if !i.dataSym {
                i.thunkOff = thunkAt
                thunkAt += 6
            }
        }
        this.padTo(this.idata, 4)
        /* 导出目录尺寸只取决于导出名，先按最终大小预留（内容在符号解析后写） */
        var esz = this.exportTableSize()
        if esz > 0 {
            this.padTo(this.edata, 4)
            this.edata.data.resize(esz)
        }
    }

    /* 第 idx 个输入目标文件的 .text 起始 RVA（调试信息用；无 .text 返回 -1） */
    textRvaAt(idx: int): int {
        if idx < 0 || idx >= this.images.length {
            return -1
        }
        var img = this.images[idx]
        var s = 0
        while s < img.secs.length {
            if img.secs[s].name.startsWith(".text") && !this.isSkipped(img, s) {
                return this.secRva(idx, s + 1)
            }
            s += 1
        }
        return -1
    }

    placeOf(img: int, sec: int): PePlace {
        for p in this.places {
            if p.img == img && p.sec == sec {
                return p
            }
        }
        return nil
    }

    /* 输入节 → 输出 RVA 基址 */
    secRva(img: int, sec: int): int {
        var p = this.placeOf(img, sec)
        if p == nil {
            return 0
        }
        return p.out.rva + p.off
    }

    /* ------------------------------------------------------------ 符号地址 */

    resolveSymbols(): void {
        var k = 0
        for img in this.images {
            for s in img.syms {
                if s.sec > 0 {
                    s.addr = this.secRva(k, s.sec) + s.value
                    s.resolved = true
                    if s.external && !this.globals.has(s.name) {
                        this.globals[s.name] = s.addr
                    }
                }
            }
            k += 1
        }
    }

    /* 取符号地址：先按索引找本映像定义，再查全局 */
    symAddr(img: CoffImage, ref: string): int {
        if ref.length > 0 && ref.charCodeAt(0) == 35 {
            var raw = ref.substring(1, ref.length - 1).toInt()
            var s = img.findSymByRaw(raw)
            if s != nil && s.sec > 0 {
                return this.secRva(this.imageIndex(img), s.sec) + s.value
            }
            if s != nil && this.globals.has(s.name) {
                return this.globals[s.name]
            }
            return -1
        }
        if this.globals.has(ref) {
            return this.globals[ref]
        }
        return -1
    }

    imageIndex(img: CoffImage): int {
        var i = 0
        while i < this.images.length {
            if this.images[i] == img {
                return i
            }
            i += 1
        }
        return 0
    }

    /* 导入符号的地址：IAT 槽 或 形参入口 */
    importAddr(name: string): int {
        for i in this.imports {
            if i.name == name {
                if i.dataSym {
                    return this.idata.rva + i.slotOff
                }
                return this.text.rva + i.thunkOff
            }
        }
        return -1
    }

    /* ------------------------------------------------------------ 重定位 */

    applyRelocs(): void {
        for img in this.images {
            var s = 0
            while s < img.secs.length {
                var src = img.secs[s]
                var place = this.placeOf(this.imageIndex(img), s + 1)
                s += 1
                if place == nil {
                    continue
                }
                for r in src.relocs {
                    var nm = img.symRefName(r.sym)
                    var target = this.symAddr(img, r.sym)
                    if target < 0 {
                        target = this.importAddr(nm)
                    }
                    if target < 0 {
                        this.err("未解析符号 '" + nm + "'")
                        continue
                    }
                    var at = place.off + r.off
                    var p = place.out.rva + at
                    /* COFF 无显式加数：加数保存在重定位处的现有字节里 */
                    if r.kind == 1 {
                        var add64 = this.getI64(place.out, at)
                        this.write64(place.out, at, this.imageBase + target + add64)
                    } else if r.kind == 4 {
                        var add32 = this.getI32(place.out, at)
                        this.write32(place.out, at, target - (p + 4) + add32)
                    } else if r.kind == 3 {
                        var add32b = this.getI32(place.out, at)
                        this.write32(place.out, at, target + add32b)
                    } else if r.kind == 2 {
                        var add32a = this.getI32(place.out, at)
                        this.write32(place.out, at, this.imageBase + target + add32a)
                    } else {
                        this.err("暂不支持的重定位类型 " + (string)r.kind + "（符号 " + nm + "）")
                    }
                }
            }
        }
    }

    write32(sec: PeSec, off: int, v: int): void {
        sec.data.setUint32(off, v & 0xFFFFFFFF)
    }

    write64(sec: PeSec, off: int, v: int): void {
        sec.data.setUint32(off, v & 0xFFFFFFFF)
        sec.data.setUint32(off + 4, (v >> 32) & 0xFFFFFFFF)
    }

    /* 读取重定位处已有的加数（有符号） */
    getI32(sec: PeSec, off: int): int {
        var v = sec.data.getUint32(off)
        if v > 2147483647 {
            return v - 4294967296
        }
        return v
    }

    getI64(sec: PeSec, off: int): int {
        return sec.data.getUint64(off)
    }

    /* ------------------------------------------------------------ 导入目录 */

    /* 计算 .idata 内各部分的偏移并写入内容；输出节 RVA 已分配 */
    buildIdata(): void {
        /* 描述符表在最前，(ndll+1) 项 */
        var ndll = this.dlls.length
        var cursor = (ndll + 1) * 20
        /* ILT */
        for g in this.dlls {
            g.iltOff = cursor
            cursor += (g.imps.length + 1) * 8
        }
        /* IAT */
        for g in this.dlls {
            g.iatOff = cursor
            cursor += (g.imps.length + 1) * 8
        }
        /* hint/name */
        for g in this.dlls {
            for i in g.imps {
                while cursor % 2 != 0 {
                    cursor += 1
                }
                i.nameOff = cursor
                cursor += 2 + i.orgName.length + 1
            }
        }
        /* DLL 名 */
        for g in this.dlls {
            g.nameOff = cursor
            cursor += g.dll.length + 1
        }
        /* 预留空间 */
        this.idata.data.resize(cursor)

        /* 描述符 */
        var d = 0
        for g in this.dlls {
            this.write32(this.idata, d + 0, this.idata.rva + g.iltOff)
            this.write32(this.idata, d + 4, 0)
            this.write32(this.idata, d + 8, 0)
            this.write32(this.idata, d + 12, this.idata.rva + g.nameOff)
            this.write32(this.idata, d + 16, this.idata.rva + g.iatOff)
            d += 20
        }
        /* 结束描述符保持全 0 */

        /* ILT 与 IAT */
        for g in this.dlls {
            var n = 0
            for i in g.imps {
                var nameRva = this.idata.rva + i.nameOff
                this.write64(this.idata, g.iltOff + n * 8, nameRva)
                this.write64(this.idata, g.iatOff + n * 8, nameRva)
                i.slotOff = g.iatOff + n * 8
                n += 1
            }
            this.write64(this.idata, g.iltOff + n * 8, 0)
            this.write64(this.idata, g.iatOff + n * 8, 0)
        }

        /* hint/name 与 DLL 名（按字节写字符串） */
        for g in this.dlls {
            for i in g.imps {
                this.idata.data.setUint16(i.nameOff, 0)
                this.putText(this.idata, i.nameOff + 2, i.orgName)
                this.putText(this.idata, i.nameOff + 2 + i.orgName.length, "")
            }
            this.putText(this.idata, g.nameOff, g.dll)
            this.putText(this.idata, g.nameOff + g.dll.length, "")
        }
    }

    putText(sec: PeSec, off: int, s: string): void {
        var i = 0
        while i < s.length {
            sec.data.setUint8(off + i, s.charCodeAt(i) & 255)
            i += 1
        }
    }

    /* ------------------------------------------------------------ 导出目录 */

    /* 导出条目形如 "导出名 内部符号名" */
    expName(e: string): string {
        var sp = e.indexOf(" ")
        if sp < 0 {
            return e
        }
        return e.substring(0, sp)
    }

    expSym(e: string): string {
        var sp = e.indexOf(" ")
        if sp < 0 {
            return ""
        }
        return e.substring(sp + 1, e.length - sp - 1)
    }

    strLess(a: string, b: string): bool {
        var n = a.length
        if b.length < n {
            n = b.length
        }
        var i = 0
        while i < n {
            var ca = a.charCodeAt(i)
            var cb = b.charCodeAt(i)
            if ca < cb {
                return true
            }
            if ca > cb {
                return false
            }
            i += 1
        }
        return a.length < b.length
    }

    /* 去重 + 按导出名字典序排序（PE 规范要求名字表有序） */
    exportList(): Vector<string> {
        var out: Vector<string> = []
        for e in this.exports {
            var nm = this.expName(e)
            var dup = false
            for o in out {
                if this.expName(o) == nm {
                    dup = true
                }
            }
            if !dup {
                out.add(e)
            }
        }
        var i = 1
        while i < out.length {
            var v = out[i]
            var j = i - 1
            while j >= 0 && this.strLess(this.expName(v), this.expName(out[j])) {
                out[j + 1] = out[j]
                j -= 1
            }
            out[j + 1] = v
            i += 1
        }
        return out
    }

    /* 导出表大小：目录 40 + 地址表 + 名字指针 + 序号 + DLL 名 + 各导出名 */
    exportTableSize(): int {
        var list = this.exportList()
        var n = list.length
        if n == 0 {
            return 0
        }
        var sz = 40 + n * 4 + n * 4 + n * 2 + this.dllName.length + 1
        for e in list {
            sz += this.expName(e).length + 1
        }
        return sz
    }

    /* 写导出目录（IMAGE_EXPORT_DIRECTORY）+ EAT + 名字表 + 序号表 + 字符串 */
    buildEdata(): void {
        var list = this.exportList()
        var n = list.length
        if n == 0 {
            return
        }
        var eatOff = 40
        var namesOff = eatOff + n * 4
        var ordsOff = namesOff + n * 4
        var dllOff = ordsOff + n * 2
        var strOff = dllOff + this.dllName.length + 1
        this.edata.data.resize(this.exportTableSize())
        this.write32(this.edata, 0, 0)
        this.write32(this.edata, 4, 0)
        this.write32(this.edata, 8, 0)
        this.write32(this.edata, 12, this.edata.rva + dllOff)
        this.write32(this.edata, 16, 1)
        this.write32(this.edata, 20, n)
        this.write32(this.edata, 24, n)
        this.write32(this.edata, 28, this.edata.rva + eatOff)
        this.write32(this.edata, 32, this.edata.rva + namesOff)
        this.write32(this.edata, 36, this.edata.rva + ordsOff)
        var k = 0
        while k < n {
            var sym = this.expSym(list[k])
            var va = 0
            /* 导出地址表存的是 RVA（不含映像基址） */
            if this.globals.has(sym) {
                va = this.globals[sym]
            } else {
                this.err("导出符号未解析 '" + sym + "'")
            }
            this.write32(this.edata, eatOff + k * 4, va)
            this.write32(this.edata, namesOff + k * 4, this.edata.rva + strOff)
            this.edata.data.setUint16(ordsOff + k * 2, k)
            this.putText(this.edata, strOff, this.expName(list[k]))
            strOff += this.expName(list[k]).length + 1
            k += 1
        }
        this.putText(this.edata, dllOff, this.dllName)
    }

    /* ------------------------------------------------------------ 入口桩 */

    /* 写入口桩与导入形参：调用各 .ctors 构造，再调 main，最后 ExitProcess */
    buildStub(): void {
        var b = this.text.data
        var at = 0
        /* sub rsp, 40 */
        b.setUint8(at, 0x48)
        b.setUint8(at + 1, 0x83)
        b.setUint8(at + 2, 0xEC)
        b.setUint8(at + 3, 40)
        at += 4
        /* 调用构造函数 */
        for c in this.ctors {
            var dst = this.symAddr(this.images[c.img], c.ref)
            if dst < 0 {
                continue
            }
            b.setUint8(at, 0xE8)
            this.write32(this.text, at + 1, dst - (this.text.rva + at + 5))
            at += 5
        }
        /* 取命令行参数（自研入口桩不经过 C 运行时启动代码） */
        var argsAddr = -1
        if this.globals.has("_YI_F_rt_args") {
            argsAddr = this.globals["_YI_F_rt_args"]
        } else if this.globals.has("yi_rt_args") {
            argsAddr = this.globals["yi_rt_args"]
        }
        if argsAddr < 0 {
            this.err("运行时缺少入口符号 'rt_args'")
            return
        }
        b.setUint8(at, 0xE8)
        this.write32(this.text, at + 1, argsAddr - (this.text.rva + at + 5))
        at += 5
        /* mov rcx, [rax]；mov rdx, [rax+8] */
        b.setUint8(at, 0x48)
        b.setUint8(at + 1, 0x8B)
        b.setUint8(at + 2, 0x08)
        at += 3
        b.setUint8(at, 0x48)
        b.setUint8(at + 1, 0x8B)
        b.setUint8(at + 2, 0x50)
        b.setUint8(at + 3, 0x08)
        at += 4
        /* 调用 main */
        if !this.globals.has("main") {
            this.err("未找到入口符号 'main'")
            return
        }
        var mainAddr = this.globals["main"]
        this.entryRva = this.text.rva
        b.setUint8(at, 0xE8)
        this.write32(this.text, at + 1, mainAddr - (this.text.rva + at + 5))
        at += 5
        /* mov ecx, eax */
        b.setUint8(at, 0x89)
        b.setUint8(at + 1, 0xC1)
        at += 2
        /* call [__imp_ExitProcess]：FF 15 disp32 */
        var ex = this.findExitImport()
        if ex == nil {
            this.err("缺少 ExitProcess 导入")
            return
        }
        b.setUint8(at, 0xFF)
        b.setUint8(at + 1, 0x15)
        var slotRva = this.idata.rva + ex.slotOff
        this.write32(this.text, at + 2, slotRva - (this.text.rva + at + 6))

        /* 导入形参：jmp [IAT]（FF 25 disp32） */
        for i in this.imports {
            if i.dataSym {
                continue
            }
            var t = i.thunkOff
            b.setUint8(t, 0xFF)
            b.setUint8(t + 1, 0x25)
            var slot = this.idata.rva + i.slotOff
            this.write32(this.text, t + 2, slot - (this.text.rva + t + 6))
        }
    }

    /* ------------------------------------------------------------ PE 输出 */

    alignUp(v: int, a: int): int {
        var r = v
        while r % a != 0 {
            r += 1
        }
        return r
    }

    /* 布局 RVA 与文件偏移 */
    layout(): void {
        var rva = 0x1000
        var fp = 0x400
        for sec in this.outs {
            var size = sec.size()
            if size == 0 {
                sec.rva = 0
                sec.rawPtr = 0
                sec.virtSize = 0
                continue
            }
            sec.virtSize = size
            sec.rva = this.alignUp(rva, 0x1000)
            sec.rawPtr = this.alignUp(fp, 0x200)
            rva = sec.rva + this.alignUp(size, 0x1000)
            fp = sec.rawPtr + this.alignUp(size, 0x200)
        }
    }

    buildPe(): Buffer {
        var out = new Buffer()
        /* DOS 头 + 桩 */
        out.writeUint16(0x5A4D)
        var i = 2
        while i < 60 {
            out.writeUint8(0)
            i += 1
        }
        out.writeUint32(0x80)
        i = 64
        while i < 0x80 {
            out.writeUint8(0)
            i += 1
        }
        /* PE 签名 */
        out.writeUint32(0x00004550)
        var nsec = 0
        for sec in this.outs {
            if sec.size() > 0 {
                nsec += 1
            }
        }
        out.writeUint16(0x8664)
        out.writeUint16(nsec)
        out.writeUint32(0)
        out.writeUint32(0)
        out.writeUint32(0)
        out.writeUint16(0xF0)
        out.writeUint16(0x0022)

        /* 可选头（PE32+）：从 0x98 开始，共 240 字节 */
        out.writeUint16(0x20B)
        out.writeUint8(2)
        out.writeUint8(0)
        var sizeCode = 0
        var sizeInit = 0
        var sizeUninit = 0
        for sec in this.outs {
            if sec.size() == 0 {
                continue
            }
            if sec.name == ".text" {
                sizeCode += this.alignUp(sec.size(), 0x200)
            } else if sec.name == ".bss" {
                sizeUninit += this.alignUp(sec.size(), 0x200)
            } else {
                sizeInit += this.alignUp(sec.size(), 0x200)
            }
        }
        out.writeUint32(sizeCode)
        out.writeUint32(sizeInit)
        out.writeUint32(sizeUninit)
        out.writeUint32(this.entryRva)
        out.writeUint32(this.text.rva)
        out.writeUint64(this.imageBase)
        out.writeUint32(0x1000)
        out.writeUint32(0x200)
        out.writeUint16(6)
        out.writeUint16(0)
        out.writeUint16(0)
        out.writeUint16(0)
        out.writeUint16(6)
        out.writeUint16(0)
        out.writeUint32(0)
        var sizeImage = 0x1000
        for sec in this.outs {
            if sec.size() > 0 {
                sizeImage = sec.rva + this.alignUp(sec.size(), 0x1000)
            }
        }
        out.writeUint32(sizeImage)
        var sizeHeaders = this.alignUp(0x98 + 240 + nsec * 40, 0x200)
        out.writeUint32(sizeHeaders)
        out.writeUint32(0)
        out.writeUint16(3)
        out.writeUint16(0x0100)
        /* 每线程栈：16MiB 保留 / 1MiB 提交。编译器自身是深度递归的 YI 程序
         * （语法/语义/代码生成一路递归），1MiB 在大函数上会栈溢出；栈帧带逐页
         * 探测（等价 __chkstk），因此保留量放大不会立刻占用物理内存。 */
        out.writeUint64(0x1000000)
        out.writeUint64(0x100000)
        out.writeUint64(0x100000)
        out.writeUint64(0x1000)
        out.writeUint32(0)
        out.writeUint32(16)
        /* 数据目录：导出表第 0 项，导入表第 1 项，异常表（.pdata）第 3 项 */
        i = 0
        while i < 16 {
            if i == 0 {
                out.writeUint32(this.edata.rva)
                out.writeUint32(this.exportTableSize())
            } else if i == 1 {
                out.writeUint32(this.idata.rva)
                out.writeUint32((this.dlls.length + 1) * 20)
            } else if i == 3 {
                out.writeUint32(this.pdata.rva)
                out.writeUint32(this.pdata.size())
            } else {
                out.writeUint32(0)
                out.writeUint32(0)
            }
            i += 1
        }

        /* 节表 */
        for sec in this.outs {
            if sec.size() == 0 {
                continue
            }
            this.putName8(out, sec.name)
            out.writeUint32(sec.virtSize)
            out.writeUint32(sec.rva)
            out.writeUint32(this.alignUp(sec.size(), 0x200))
            out.writeUint32(sec.rawPtr)
            out.writeUint32(0)
            out.writeUint32(0)
            out.writeUint16(0)
            out.writeUint16(0)
            out.writeUint32(sec.chars)
        }

        /* 头部填充到 SizeOfHeaders */
        while out.length() < sizeHeaders {
            out.writeUint8(0)
        }

        /* 节数据 */
        for sec in this.outs {
            if sec.size() == 0 {
                continue
            }
            while out.length() < sec.rawPtr {
                out.writeUint8(0)
            }
            out.appendBytes(sec.data, 0, sec.data.length())
            var padded = this.alignUp(sec.size(), 0x200)
            while out.length() < sec.rawPtr + padded {
                out.writeUint8(0)
            }
        }
        return out
    }

    putName8(out: Buffer, name: string): void {
        var i = 0
        while i < 8 {
            if i < name.length {
                out.writeUint8(name.charCodeAt(i))
            } else {
                out.writeUint8(0)
            }
            i += 1
        }
    }

    /* ------------------------------------------------------------ 主流程 */

    link(exePath: string): bool {
        for p in this.objs {
            var bytes: Buffer = File.readBytes(p)
            var img = new CoffImage()
            if !img.parse(bytes) {
                this.err("无法解析目标文件 " + p)
                return false
            }
            this.images.add(img)
        }
        if this.images.length == 0 {
            this.err("没有输入目标文件")
            return false
        }

        this.pullArchives()
        File.appendText(".tmp/pe.log", "A\n")
        this.prepareImports()
        File.appendText(".tmp/pe.log", "B\n")
        this.computeStub()
        File.appendText(".tmp/pe.log", "C\n")
        this.placeSections()
        File.appendText(".tmp/pe.log", "D\n")
        this.layout()
        File.appendText(".tmp/pe.log", "E\n")

        /* 导入槽偏移在 .idata 布局之后才能确定，因此需要固定 .idata 尺寸：
           先按导入数量计算一次尺寸并重排布局 */
        this.buildIdata()
        File.appendText(".tmp/pe.log", "F\n")
        this.layout()
        File.appendText(".tmp/pe.log", "G\n")

        this.resolveSymbols()
        File.appendText(".tmp/pe.log", "H\n")
        this.applyRelocs()
        File.appendText(".tmp/pe.log", "I\n")
        this.buildIdata()
        File.appendText(".tmp/pe.log", "J\n")
        this.buildStub()
        File.appendText(".tmp/pe.log", "K\n")
        this.buildEdata()
        File.appendText(".tmp/pe.log", "L\n")

        if this.errors > 0 {
            return false
        }
        var pe = this.buildPe()
        File.appendText(".tmp/pe.log", "M\n")
        File.writeBytes(exePath, pe)
        File.appendText(".tmp/pe.log", "N\n")
        if this.verbose {
            print("yi: PE 映像 " + (string)pe.length() + " 字节，" +
                  (string)this.imports.length + " 个导入，" + (string)this.ctors.length + " 个构造")
        }
        return true
    }
}
