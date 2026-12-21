// ============================================================================
// YI 正式编译器 —— COFF 目标文件读写（Windows x86-64）
//
// 设计说明：
//   汇编器（asm_x64.y）把指令流编码成字节，交给本文件写成 COFF 目标文件；
//   链接器（pe.y）把读回来的目标文件与静态库合并成 PE 映像。
//   两个方向共用同一套结构，保证写出去的格式与读回来的语义一致：
//
//     CoffSec  ：一个节（.text/.rdata/.data…）的字节、特征与重定位
//     CoffRel  ：重定位项（目标符号 + AMD64 重定位类型）
//     CoffSym  ：符号表项（名字、所在节、偏移、外部/静态）
//
//   COFF（PE/COFF 规范）布局：
//     文件头 20 字节 → 节表（每节 40 字节）→ 节数据 → 重定位项（每项 10 字节）
//     → 符号表（每项 18 字节）→ 字符串表（前 4 字节为总长度）
//   名字超过 8 字节时存字符串表，名字域前 4 字节写 0、后 4 字节写偏移。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

/* 重定位类型（IMAGE_REL_AMD64_*）：
 *   1 = ADDR64  绝对 64 位地址      2 = ADDR32   绝对 32 位地址
 *   3 = ADDR32NB 相对映像基址 32 位  4 = REL32    相对下一条指令 32 位
 *   10 = SECTION 节号 16 位         11 = SECREL   节内偏移 32 位
 */

/* 一个重定位项：在节内 off 处的 4/8 字节里写入目标符号的地址 */
class CoffRel {
    var off: int = 0
    var sym: string = ""
    var kind: int = 4

    init(off: int, sym: string, kind: int) {
        this.off = off
        this.sym = sym
        this.kind = kind
    }
}

/* 一个节：内容字节 + 特征 + 重定位表 */
class CoffSec {
    var name: string = ""
    var data: Buffer
    var relocs: Vector<CoffRel>
    var chars: int = 0
    var virtSize: int = 0

    init(name: string, chars: int) {
        this.name = name
        this.data = new Buffer()
        this.relocs = []
        this.chars = chars
        this.virtSize = 0
    }

    size(): int {
        return this.data.length()
    }
}

/* 一个符号表项（链接器会给 sec>0 的符号回填 addr） */
class CoffSym {
    var name: string = ""
    var sec: int = 0
    var value: int = 0
    var external: bool = false
    var kind: int = 0
    var raw: int = -1
    var addr: int = 0
    var resolved: bool = false

    init(name: string, sec: int, value: int, external: bool) {
        this.name = name
        this.sec = sec
        this.value = value
        this.external = external
        this.kind = 0
        this.raw = -1
        this.addr = 0
        this.resolved = false
    }
}

/* ===========================================================================
// COFF 目标文件写出
// =========================================================================== */
class CoffWriter {
    var syms: Vector<CoffSym>
    var secs: Vector<CoffSec>
    var strtab: Buffer
    var strmap: Map<string, int>
    var machine: int = 0x8664

    init() {
        this.syms = []
        this.secs = []
        this.strtab = new Buffer()
        /* 字符串表前 4 字节是总长度，先占位 */
        this.strtab.writeUint32LE(0)
        this.strmap = new Map<string, int>()
        this.machine = 0x8664
    }

    /* 目标机器类型：0x8664=x64 0x14C=x86 0xAA64=ARM64 0x1C4=ARM 0x5032=RV64 */
    setMachine(m: int): void {
        this.machine = m
    }

    addSec(name: string, chars: int): CoffSec {
        var s = new CoffSec(name, chars)
        this.secs.add(s)
        return s
    }

    addSym(name: string, sec: int, value: int, external: bool): void {
        if this.symIndex(name) >= 0 {
            return
        }
        this.syms.add(new CoffSym(name, sec, value, external))
    }

    /* 字符串表偏移；长度 ≤ 8 的名字直接内联 */
    strOff(name: string): int {
        if this.strmap.has(name) {
            return this.strmap[name]
        }
        var off = this.strtab.length()
        var i = 0
        while i < name.length {
            this.strtab.writeUint8(name.charCodeAt(i))
            i += 1
        }
        this.strtab.writeUint8(0)
        this.strmap[name] = off
        return off
    }

    /* 把名字写入 8 字节名字域 */
    putName(b: Buffer, name: string): void {
        if name.length <= 8 {
            var i = 0
            while i < name.length {
                b.writeUint8(name.charCodeAt(i))
                i += 1
            }
            while i < 8 {
                b.writeUint8(0)
                i += 1
            }
            return
        }
        var off = this.strOff(name)
        b.writeUint32LE(0)
        b.writeUint32LE(off)
    }

    write(): Buffer {
        var out = new Buffer()
        var nsec = this.secs.length
        var nsym = this.syms.length

        /* ---- 文件头 ---- */
        out.writeUint16LE(this.machine)
        out.writeUint16LE(nsec)
        out.writeUint32LE(0)
        var symTabPtrOff = out.length()
        out.writeUint32LE(0)
        out.writeUint32LE(nsym)
        out.writeUint16LE(0)
        out.writeUint16LE(0)

        /* ---- 节表 ---- */
        var secHdrOff = out.length()
        var i = 0
        while i < nsec {
            this.putName(out, this.secs[i].name)
            out.writeUint32LE(this.secs[i].virtSize)
            out.writeUint32LE(0)
            out.writeUint32LE(this.secs[i].size())
            out.writeUint32LE(0)
            out.writeUint32LE(0)
            out.writeUint32LE(0)
            out.writeUint16LE(this.secs[i].relocs.length)
            out.writeUint16LE(0)
            out.writeUint32LE(this.secs[i].chars)
            i += 1
        }

        /* ---- 节数据与重定位项 ---- */
        i = 0
        while i < nsec {
            var sec = this.secs[i]
            while out.length() % 4 != 0 {
                out.writeUint8(0)
            }
            var dataPtr = out.length()
            out.appendBytes(sec.data, 0, sec.data.length())
            while out.length() % 4 != 0 {
                out.writeUint8(0)
            }
            var relPtr = out.length()
            var k = 0
            while k < sec.relocs.length {
                var r = sec.relocs[k]
                out.writeUint32LE(r.off)
                out.writeUint32LE(this.symIndex(r.sym))
                out.writeUint16LE(r.kind)
                k += 1
            }
            while out.length() % 4 != 0 {
                out.writeUint8(0)
            }
            var h = secHdrOff + i * 40
            out.setUint32(h + 20, dataPtr)
            out.setUint32(h + 24, relPtr)
            i += 1
        }

        /* ---- 符号表 ---- */
        while out.length() % 4 != 0 {
            out.writeUint8(0)
        }
        var symPtr = out.length()
        i = 0
        while i < nsym {
            var s = this.syms[i]
            this.putName(out, s.name)
            out.writeUint32LE(s.value)
            /* 符号所在节号：未定义符号为 0；外部符号同样需要真实节号 */
            out.writeUint16LE(s.sec)
            out.writeUint16LE(s.kind)
            if s.external {
                out.writeUint8(2)
            } else {
                out.writeUint8(3)
            }
            out.writeUint8(0)
            i += 1
        }

        /* ---- 字符串表 ---- */
        this.strtab.setUint32(0, this.strtab.length())
        out.appendBytes(this.strtab, 0, this.strtab.length())

        /* ---- 回填符号表指针 ---- */
        out.setUint32(symTabPtrOff, symPtr)
        return out
    }

    /* 符号索引（不存在返回 -1） */
    symIndex(name: string): int {
        var i = 0
        while i < this.syms.length {
            if this.syms[i].name == name {
                return i
            }
            i += 1
        }
        return -1
    }

    /* 符号是否已登记 */
    symDefined(name: string): bool {
        return this.symIndex(name) >= 0
    }

    /* 节名 → COFF 节号（1 起，无则 0） */
    secIndex(name: string): int {
        var i = 0
        while i < this.secs.length {
            if this.secs[i].name == name {
                return i + 1
            }
            i += 1
        }
        return 0
    }
}

/* ===========================================================================
// COFF 目标文件读入（链接器使用）
// =========================================================================== */
class CoffImage {
    var secs: Vector<CoffSec>
    var syms: Vector<CoffSym>
    var ok: bool = false

    init() {
        this.secs = []
        this.syms = []
        this.ok = false
    }

    /* 解析目标文件内容；返回是否成功（Machine 支持 x64/x86/ARM64/ARM/RV64） */
    parse(buf: Buffer): bool {
        if buf.length() < 20 {
            return false
        }
        var mach = buf.getUint16(0)
        if mach == 0 {
            return false
        }
        if mach != 0x8664 && mach != 0x14C && mach != 0xAA64 && mach != 0x1C4 && mach != 0x5032 {
            return false
        }
        var nsec = buf.getUint16(2)
        var symPtr = buf.getUint32(8)
        var nsym = buf.getUint32(12)
        var strBase = symPtr + nsym * 18
        var secHdr = 20
        var i = 0
        while i < nsec {
            var h = secHdr + i * 40
            var name = this.readSecName(buf, h, strBase)
            var virtSize = buf.getUint32(h + 8)
            var rawSize = buf.getUint32(h + 16)
            var rawPtr = buf.getUint32(h + 20)
            var relPtr = buf.getUint32(h + 24)
            var nrel = buf.getUint16(h + 32)
            var chars = buf.getUint32(h + 36)
            var s = new CoffSec(name, chars)
            s.virtSize = virtSize
            if rawSize > 0 && rawPtr > 0 {
                s.data.appendBytes(buf, rawPtr, rawSize)
            } else {
                /* .bss：SizeOfRawData 有值但无文件数据，按零填充占位 */
                var zero = rawSize
                if zero < virtSize {
                    zero = virtSize
                }
                if zero > 0 {
                    s.data.resize(zero)
                }
            }
            var k = 0
            while k < nrel {
                var rp = relPtr + k * 10
                var roff = buf.getUint32(rp)
                var rsym = buf.getUint32(rp + 4)
                var rkind = buf.getUint16(rp + 8)
                s.relocs.add(new CoffRel(roff, "#" + (string)rsym, rkind))
                k += 1
            }
            this.secs.add(s)
            i += 1
        }

        var strBase2 = symPtr + nsym * 18
        i = 0
        while i < nsym {
            var p = symPtr + i * 18
            var name = this.readSymName(buf, p, strBase2)
            var value = buf.getUint32(p + 8)
            var secNum = buf.getUint16(p + 12)
            var sec = secNum
            if secNum > 32767 {
                sec = secNum - 65536
            }
            var storage = buf.getUint8(p + 16)
            var aux = buf.getUint8(p + 17)
            var sym = new CoffSym(name, sec, value, storage == 2)
            sym.raw = i
            this.syms.add(sym)
            i += 1 + aux
        }
        this.ok = true
        return true
    }

    readSecName(b: Buffer, h: int, strBase: int): string {
        /* 长节名两种写法：字节 0 + 字符串表偏移，或 ASCII "/<偏移>" */
        if b.getUint32(h) == 0 && b.getUint32(h + 4) != 0 {
            var off0 = b.getUint32(h + 4)
            return this.readCStr(b, strBase + off0, 200)
        }
        if b.getUint8(h) == '/' {
            var n = 0
            var i = 1
            while i < 8 {
                var c = b.getUint8(h + i)
                if c < '0' || c > '9' {
                    break
                }
                n = n * 10 + (c - 48)
                i += 1
            }
            if n > 0 {
                return this.readCStr(b, strBase + n, 200)
            }
        }
        return this.readCStr(b, h, 8)
    }

    readCStr(b: Buffer, off: int, max: int): string {
        var n = 0
        while n < max {
            if b.getUint8(off + n) == 0 {
                break
            }
            n += 1
        }
        if n == 0 {
            return ""
        }
        return b.textAt(off, n)
    }

    readSymName(b: Buffer, p: int, strBase: int): string {
        if b.getUint32(p) == 0 {
            var off = b.getUint32(p + 4)
            return this.readCStr(b, strBase + off, 200)
        }
        return this.readCStr(b, p, 8)
    }

    /* 重定位里的 "#索引" 换成符号名（索引是 COFF 原始符号索引） */
    symRefName(ref: string): string {
        if ref.length > 0 && ref.charCodeAt(0) == '#' {
            var idx = strconv.atoi(ref.substring(1, ref.length - 1))
            var s = this.findSymByRaw(idx)
            if s != nil {
                return s.name
            }
            return ""
        }
        return ref
    }

    /* 按名字查符号，返回索引（无则 -1） */
    findSym(name: string): int {
        var i = 0
        while i < this.syms.length {
            var s = this.syms[i]
            if s.name == name && s.sec > 0 {
                return i
            }
            i += 1
        }
        return -1
    }

    /* 按 COFF 原始符号索引查找（重定位项里存的是原始索引） */
    findSymByRaw(raw: int): CoffSym {
        var i = 0
        while i < this.syms.length {
            if this.syms[i].raw == raw {
                return this.syms[i]
            }
            i += 1
        }
        return nil
    }
}
