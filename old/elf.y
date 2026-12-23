// ============================================================================
// YI 正式编译器 —— 自研 ELF64 链接器（COFF 目标文件 → Linux 可执行文件）
//
// 设计说明：
//   与 pe.y 对应，只是目标格式换成 ELF64（ET_EXEC，静态链接，无解释器）：
//     1. 读取汇编器产出的 COFF 目标文件（内部统一用 COFF 作容器）；
//     2. 合并 .text/.rodata/.data 三类节，按页对齐分配虚拟地址；
//     3. 生成 _start 入口桩：取 argc/argv → rt_set_args → rt_args → main
//        → exit_group(231)，全程只用 3 条 call 与一条 syscall；
//     4. 应用重定位（REL32 / ADDR64 / ADDR32），未解析符号直接报错
//        （静态可执行文件没有导入表）；
//     5. 输出 2 个 PT_LOAD 段：RX（头 + 代码 + 只读数据）与 RW（数据）。
//
//   镜像基址固定为 0x400000（不做 PIE），因此 ADDR64 重定位写入绝对地址。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

/* 输出节 */
class ElfSec {
    var name: string = ""
    var data: Buffer
    var addr: int = 0
    var off: int = 0
    var align: int = 16

    init(name: string, align: int) {
        this.name = name
        this.align = align
        this.data = new Buffer()
        this.addr = 0
        this.off = 0
    }

    size(): int {
        return this.data.length()
    }
}

/* 输入节在输出节中的落位 */
class ElfPlace {
    var img: int = 0
    var sec: int = 0
    var out: ElfSec
    var off: int = 0

    init(img: int, sec: int, out: ElfSec, off: int) {
        this.img = img
        this.sec = sec
        this.out = out
        this.off = off
    }
}

class ElfLinker {
    var objPath: string = ""
    /* 参与链接的目标文件（用户单元 + 各库单元） */
    var objs: Vector<string>
    var images: Vector<CoffImage>
    var places: Vector<ElfPlace>
    var text: ElfSec
    var rodata: ElfSec
    var dataSec: ElfSec
    var globals: Map<string, int>
    var errors: int = 0
    var verbose: bool = false
    var base: int = 0x400000
    var entry: int = 0
    var stubLen: int = 48
    var nphdr: int = 2
    /* 裸机（noos/noabi）：入口桩不取 argc/argv、不调用 exit_group，直接 call main 后停机 */
    var bare: bool = false

    init(objPath: string) {
        this.objPath = objPath
        this.objs = []
        if objPath.length > 0 {
            this.objs.add(objPath)
        }
        this.images = []
        this.places = []
        this.text = new ElfSec(".text", 16)
        this.rodata = new ElfSec(".rodata", 16)
        this.dataSec = new ElfSec(".data", 16)
        this.globals = new Map<string, int>()
        this.errors = 0
        this.base = 0x400000
    }

    err(msg: string): void {
        this.errors += 1
        print("yi: 链接错误：" + msg)
    }

    alignUp(v: int, a: int): int {
        var r = v
        while r % a != 0 {
            r += 1
        }
        return r
    }

    /* ------------------------------------------------------------ 符号收集 */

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

    /* 未解析符号（按重定位扫描顺序，保证可复现） */
    neededOrder(): Vector<string> {
        var defs = this.definedNames()
        var seen = new Map<string, int>()
        var order: Vector<string> = []
        for img in this.images {
            for sec in img.secs {
                for r in sec.relocs {
                    var nm = img.symRefName(r.sym)
                    if nm.length == 0 {
                        continue
                    }
                    if img.findSym(nm) < 0 {
                        if !defs.has(nm) && !seen.has(nm) {
                            seen[nm] = 1
                            order.add(nm)
                        }
                    }
                }
            }
        }
        return order
    }

    /* ------------------------------------------------------------ 布局 */

    isSkipped(img: CoffImage, idx: int): bool {
        var name = img.secs[idx].name
        return name.startsWith(".debug") || name.startsWith(".drectve") ||
               name.startsWith(".comment") || name.startsWith(".note") ||
               name.startsWith(".reloc")
    }

    secClass(img: CoffImage, idx: int): ElfSec {
        var name = img.secs[idx].name
        if name.startsWith(".text") {
            return this.text
        }
        if name.startsWith(".rdata") || name.startsWith(".rodata") {
            return this.rodata
        }
        return this.dataSec
    }

    padTo(sec: ElfSec, align: int): void {
        while sec.data.length() % align != 0 {
            sec.data.writeUint8(0)
        }
    }

    placeSections(): void {
        /* ELF 头 + 程序头 */
        this.text.off = 64 + this.nphdr * 56
        this.padTo(this.text, 16)
        /* 入口桩占位（内容在符号解析之后写入） */
        var i = 0
        while i < this.stubLen {
            this.text.data.writeUint8(0)
            i += 1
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
                this.places.add(new ElfPlace(k, s + 1, out, off))
                s += 1
            }
            k += 1
        }
    }

    layout(): void {
        this.padTo(this.text, 16)
        this.text.addr = this.base + this.text.off
        this.rodata.off = this.text.off + this.text.size()
        this.padTo(this.rodata, 16)
        this.rodata.addr = this.base + this.rodata.off
        var dOff = this.alignUp(this.rodata.off + this.rodata.size(), 0x1000)
        this.dataSec.off = dOff
        this.dataSec.addr = this.base + dOff
        if this.dataSec.size() == 0 {
            this.nphdr = 1
        }
        this.entry = this.text.addr
    }

    placeOf(img: int, sec: int): ElfPlace {
        for p in this.places {
            if p.img == img && p.sec == sec {
                return p
            }
        }
        return nil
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

    resolveSymbols(): void {
        var k = 0
        for img in this.images {
            for s in img.syms {
                if s.sec > 0 {
                    var p = this.placeOf(k, s.sec)
                    if p != nil {
                        s.addr = p.out.addr + p.off + s.value
                        s.resolved = true
                        if s.external && !this.globals.has(s.name) {
                            this.globals[s.name] = s.addr
                        }
                    }
                }
            }
            k += 1
        }
    }

    /* 取符号地址：先按原始索引找本映像，再查全局 */
    symAddr(img: CoffImage, ref: string): int {
        if ref.length > 0 && ref.charCodeAt(0) == '#' {
            var raw = strconv.atoi(ref.substring(1, ref.length - 1))
            var s = img.findSymByRaw(raw)
            if s != nil && s.sec > 0 {
                var p = this.placeOf(this.imageIndex(img), s.sec)
                if p != nil {
                    return p.out.addr + p.off + s.value
                }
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

    /* ------------------------------------------------------------ 重定位 */

    getI32(sec: ElfSec, off: int): int {
        var v = sec.data.getUint32(off)
        if v > 2147483647 {
            return v - 4294967296
        }
        return v
    }

    getI64(sec: ElfSec, off: int): int {
        return sec.data.getUint64(off)
    }

    write32(sec: ElfSec, off: int, v: int): void {
        sec.data.setUint32(off, v & 4294967295)
    }

    write64(sec: ElfSec, off: int, v: int): void {
        sec.data.setUint64(off, v)
    }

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
                        this.err("未解析符号 '" + nm + "'")
                        continue
                    }
                    var at = place.off + r.off
                    var p = place.out.addr + at
                    /* COFF 无显式加数：加数保存在重定位处的现有字节里 */
                    if r.kind == 1 {
                        var add64 = this.getI64(place.out, at)
                        this.write64(place.out, at, target + add64)
                    } else if r.kind == 4 {
                        var add32 = this.getI32(place.out, at)
                        this.write32(place.out, at, target - (p + 4) + add32)
                    } else if r.kind == 2 || r.kind == 3 {
                        var add32a = this.getI32(place.out, at)
                        this.write32(place.out, at, target + add32a)
                    } else {
                        this.err("暂不支持的重定位类型 " + (string)r.kind + "（符号 " + nm + "）")
                    }
                }
            }
        }
    }

    /* ------------------------------------------------------------ 入口桩 */

    /* _start：从内核栈取 argc/argv，直接调用 codegen 生成的 main(argc, argv)
     * （main 内部会调用 rt_set_args 并转调 YI 的 main），最后 exit_group */
    findStartSym(name: string): int {
        if this.globals.has("_YI_F_" + name) {
            return this.globals["_YI_F_" + name]
        }
        if this.globals.has(name) {
            return this.globals[name]
        }
        return -1
    }

    buildStub(): void {
        /* 入口调用 codegen 生成的 C 风格包装 main(argc, argv)，不是用户函数 _YI_F_main */
        var main = -1
        if this.globals.has("main") {
            main = this.globals["main"]
        } else {
            main = this.findStartSym("main")
        }
        if main < 0 {
            this.err("未找到入口符号 'main'")
            return
        }
        var b = this.text.data
        var at = 0
        if this.bare {
            /* 裸机入口：不取 argc/argv（无 OS），也不做系统调用 */
            /* xor edi, edi          ; argc = 0 */
            b.setUint8(at, 0x31)
            b.setUint8(at + 1, 0xFF)
            at += 2
            /* xor esi, esi          ; argv = 0 */
            b.setUint8(at, 0x31)
            b.setUint8(at + 1, 0xF6)
            at += 2
        } else {
            /* mov rdi, [rsp]        ; argc */
            b.setUint8(at, 0x48)
            b.setUint8(at + 1, 0x8B)
            b.setUint8(at + 2, 0x3C)
            b.setUint8(at + 3, 0x24)
            at += 4
            /* lea rsi, [rsp+8]      ; argv */
            b.setUint8(at, 0x48)
            b.setUint8(at + 1, 0x8D)
            b.setUint8(at + 2, 0x74)
            b.setUint8(at + 3, 0x24)
            b.setUint8(at + 4, 0x08)
            at += 5
        }
        /* and rsp, -16          ; 16 字节对齐 */
        b.setUint8(at, 0x48)
        b.setUint8(at + 1, 0x83)
        b.setUint8(at + 2, 0xE4)
        b.setUint8(at + 3, 0xF0)
        at += 4
        /* call main */
        b.setUint8(at, 0xE8)
        this.write32(this.text, at + 1, main - (this.text.addr + at + 5))
        at += 5
        if this.bare {
            /* 裸机：main 返回后 cli; hlt; jmp $（自陷停机） */
            b.setUint8(at, 0xFA)
            b.setUint8(at + 1, 0xF4)
            b.setUint8(at + 2, 0xEB)
            b.setUint8(at + 3, 0xFE)
            return
        }
        /* mov edi, eax */
        b.setUint8(at, 0x89)
        b.setUint8(at + 1, 0xC7)
        at += 2
        /* mov eax, 231；syscall（exit_group） */
        b.setUint8(at, 0xB8)
        b.setUint8(at + 1, 0xE7)
        b.setUint8(at + 2, 0x00)
        b.setUint8(at + 3, 0x00)
        b.setUint8(at + 4, 0x00)
        at += 5
        b.setUint8(at, 0x0F)
        b.setUint8(at + 1, 0x05)
        at += 2
        /* 兜底：hlt + 回跳（exit_group 不应返回） */
        b.setUint8(at, 0xF4)
    }

    /* ------------------------------------------------------------ ELF 输出 */

    buildElf(): Buffer {
        var out = new Buffer()
        /* e_ident */
        out.writeUint8(0x7F)
        out.writeUint8(0x45)
        out.writeUint8(0x4C)
        out.writeUint8(0x46)
        out.writeUint8(2)
        out.writeUint8(1)
        out.writeUint8(1)
        out.writeUint8(0)
        var i = 8
        while i < 16 {
            out.writeUint8(0)
            i += 1
        }
        out.writeUint16LE(2)          /* ET_EXEC */
        out.writeUint16LE(62)         /* EM_X86_64 */
        out.writeUint32LE(1)          /* version */
        out.writeUint64LE(this.entry)
        out.writeUint64LE(64)         /* e_phoff */
        out.writeUint64LE(0)          /* e_shoff */
        out.writeUint32LE(0)          /* e_flags */
        out.writeUint16LE(64)         /* e_ehsize */
        out.writeUint16LE(56)         /* e_phentsize */
        out.writeUint16LE(this.nphdr)
        out.writeUint16LE(64)         /* e_shentsize */
        out.writeUint16LE(0)          /* e_shnum */
        out.writeUint16LE(0)          /* e_shstrndx */

        /* 程序头 1：RX（头 + .text + .rodata） */
        var roEnd = this.rodata.off + this.rodata.size()
        out.writeUint32LE(1)          /* PT_LOAD */
        out.writeUint32LE(5)          /* R|X */
        out.writeUint64LE(0)
        out.writeUint64LE(this.base)
        out.writeUint64LE(this.base)
        out.writeUint64LE(roEnd)
        out.writeUint64LE(roEnd)
        out.writeUint64LE(0x1000)

        if this.nphdr == 2 {
            /* 程序头 2：RW（.data） */
            out.writeUint32LE(1)
            out.writeUint32LE(6)      /* R|W */
            out.writeUint64LE(this.dataSec.off)
            out.writeUint64LE(this.dataSec.addr)
            out.writeUint64LE(this.dataSec.addr)
            out.writeUint64LE(this.dataSec.size())
            out.writeUint64LE(this.dataSec.size())
            out.writeUint64LE(0x1000)
        }

        /* 头部填充到 .text 起始 */
        while out.length() < this.text.off {
            out.writeUint8(0)
        }
        out.appendBytes(this.text.data, 0, this.text.data.length())
        while out.length() < this.rodata.off {
            out.writeUint8(0)
        }
        out.appendBytes(this.rodata.data, 0, this.rodata.data.length())
        while out.length() < this.dataSec.off {
            out.writeUint8(0)
        }
        out.appendBytes(this.dataSec.data, 0, this.dataSec.data.length())
        return out
    }

    /* ------------------------------------------------------------ 主流程 */

    link(exePath: string): bool {
        for p in this.objs {
            var bytes: Buffer = fileReadBytes(p)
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

        var need = this.neededOrder()
        for nm in need {
            this.err("未解析符号 '" + nm + "'（静态 ELF 没有导入表）")
        }

        this.placeSections()
        this.layout()
        this.resolveSymbols()
        this.applyRelocs()
        this.buildStub()

        if this.errors > 0 {
            return false
        }
        var img = this.buildElf()
        fileWriteBytes(exePath, img)
        if this.verbose {
            print("yi: ELF 映像 " + (string)img.length() + " 字节，" +
                  (string)this.nphdr + " 个段，入口 0x" + (string)this.entry)
        }
        return true
    }
}
