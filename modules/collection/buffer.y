// ============================================================================
// YI 基础库 —— collection：可增长字节缓冲区类 Buffer
//
// 与 runtime 同属基础库：编译任何程序都会自动并入，不需要 import。
//
// 对象布局：kind 24（5） len 32  cap 40  data 48（指向 len 字节数据）
// ============================================================================

export class Buffer {
    var kind: int = 5
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    length(): int {
        return this.len
    }

    isEmpty(): bool {
        return this.len == 0
    }

    reserve(need: int): void {
        if need <= this.cap {
            return
        }
        var nc = this.cap * 2
        if nc < 16 {
            nc = 16
        }
        while nc < need {
            nc = nc * 2
        }
        var nd = rt_alloc(nc)
        if this.len > 0 && this.data != 0 {
            rt_memcpy(nd, this.data, this.len)
        }
        if this.data != 0 {
            rt_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    writeUint8(v: int): void {
        this.reserve(this.len + 1)
        rt_mem_store8(this.data, this.len, v & 255)
        this.len += 1
    }

    writeUint16(v: int): void {
        this.writeUint8(v & 255)
        this.writeUint8((v >> 8) & 255)
    }

    writeUint32(v: int): void {
        this.writeUint8(v & 255)
        this.writeUint8((v >> 8) & 255)
        this.writeUint8((v >> 16) & 255)
        this.writeUint8((v >> 24) & 255)
    }

    writeUint64(v: int): void {
        this.writeUint32(v & 4294967295)
        this.writeUint32((v >> 32) & 4294967295)
    }

    getUint8(off: int): int {
        if off < 0 || off >= this.len {
            return 0
        }
        return rt_mem_load8(this.data, off)
    }

    getUint16(off: int): int {
        return this.getUint8(off) + this.getUint8(off + 1) * 256
    }

    getUint32(off: int): int {
        return this.getUint16(off) + this.getUint16(off + 2) * 65536
    }

    getUint64(off: int): int {
        var lo = this.getUint32(off)
        var hi = this.getUint32(off + 4)
        return lo + hi * 4294967296
    }

    setUint8(off: int, v: int): void {
        if off < 0 || off >= this.len {
            return
        }
        rt_mem_store8(this.data, off, v & 255)
    }

    setUint16(off: int, v: int): void {
        this.setUint8(off, v & 255)
        this.setUint8(off + 1, (v >> 8) & 255)
    }

    setUint32(off: int, v: int): void {
        this.setUint8(off, v & 255)
        this.setUint8(off + 1, (v >> 8) & 255)
        this.setUint8(off + 2, (v >> 16) & 255)
        this.setUint8(off + 3, (v >> 24) & 255)
    }

    setUint64(off: int, v: int): void {
        this.setUint32(off, v & 4294967295)
        this.setUint32(off + 4, (v >> 32) & 4294967295)
    }

    clear(): void {
        this.len = 0
    }

    resize(n: int): void {
        var cnt = n
        if cnt < 0 {
            cnt = 0
        }
        this.reserve(cnt)
        var old = this.len
        if cnt > old {
            var i = old
            while i < cnt {
                rt_mem_store8(this.data, i, 0)
                i += 1
            }
        }
        this.len = cnt
    }

    appendBytes(src: Buffer, off: int, cnt: int): void {
        if src == nil || cnt <= 0 {
            return
        }
        var so = off
        var sl = cnt
        if so < 0 {
            so = 0
        }
        if so + sl > src.len {
            sl = src.len - so
        }
        if sl <= 0 {
            return
        }
        this.reserve(this.len + sl)
        rt_memcpy(this.data + this.len, src.data + so, sl)
        this.len += sl
    }

    /* 追加 C 字符串（以 0 结尾，长度由调用方给出） */
    writeBytes(p: int, cnt: int): void {
        if p == 0 || cnt <= 0 {
            return
        }
        this.reserve(this.len + cnt)
        rt_memcpy(this.data + this.len, p, cnt)
        this.len += cnt
    }

    /* 追加一个 YI 字符串 */
    writeString(s: string): void {
        if s == nil {
            return
        }
        var n = rt_mem_load(s, 32)
        var d = rt_mem_load(s, 48)
        this.writeBytes(d, n)
    }

    textAt(off: int, cnt: int): string {
        var st = off
        var ln = cnt
        if st < 0 {
            st = 0
        }
        if st >= this.len || ln <= 0 {
            return ""
        }
        if st + ln > this.len {
            ln = this.len - st
        }
        var o = String.alloc(ln)
        rt_memcpy(rt_mem_load(o, 48), this.data + st, ln)
        return o
    }

    /* 全部内容转为字符串 */
    text(): string {
        return this.textAt(0, this.len)
    }

    /* 转成原生字节数组（长度 = 当前 len，内容复制） */
    toArray(): byte[] {
        var out = new byte[](this.len)
        if this.len > 0 {
            rt_memcpy(rt_mem_load(out, 48), this.data, this.len)
        }
        return out
    }
}
