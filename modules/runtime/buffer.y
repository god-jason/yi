// ============================================================================
// YI 运行时 —— 可增长字节缓冲区类 Buffer
//
// 与 runtime 同属基础库：编译任何程序都会自动并入，不需要 import。
// 也是字符串拼接的工具：codegen 对多段字符串 `+` 会生成
// Buffer + writeString 链 + toString()，避免反复分配中间字符串。
//
// 对象布局：kind 24（5） len 32  cap 40  data 48（指向 len 字节数据）
//
// 数值写入默认**大端**（网络序）；需要小端时用 writeUint16LE / writeUint32LE /
// writeUint64LE（zip / gzip 等格式用小端）。
// 读取 getUint16/32/64 仍是小端（与既有解码逻辑一致），需要大端时自行组合。
//
// 导出：bytes() 原生字节数组、toString()/text() 文本、toHex() 十六进制文本；
// 构造：Buffer.from(string) 复制字符串字节、Buffer.fromHex(hex) 解析十六进制。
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
            memcpy(nd, this.data, this.len)
        }
        if this.data != 0 {
            rt_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    /* ------------------------------------------------------------ 写入 */

    writeUint8(v: int): void {
        this.reserve(this.len + 1)
        *((Ptr<byte>)((int)this.data + this.len)) = v & 255
        this.len += 1
    }

    /* 16 位（大端：高字节在前） */
    writeUint16(v: int): void {
        this.writeUint8((v >> 8) & 255)
        this.writeUint8(v & 255)
    }

    /* 16 位小端 */
    writeUint16LE(v: int): void {
        this.writeUint8(v & 255)
        this.writeUint8((v >> 8) & 255)
    }

    /* 32 位（大端） */
    writeUint32(v: int): void {
        this.writeUint8((v >> 24) & 255)
        this.writeUint8((v >> 16) & 255)
        this.writeUint8((v >> 8) & 255)
        this.writeUint8(v & 255)
    }

    /* 32 位小端 */
    writeUint32LE(v: int): void {
        this.writeUint8(v & 255)
        this.writeUint8((v >> 8) & 255)
        this.writeUint8((v >> 16) & 255)
        this.writeUint8((v >> 24) & 255)
    }

    /* 64 位（大端） */
    writeUint64(v: int): void {
        this.writeUint32((v >> 32) & 4294967295)
        this.writeUint32(v & 4294967295)
    }

    /* 64 位小端 */
    writeUint64LE(v: int): void {
        this.writeUint32LE(v & 4294967295)
        this.writeUint32LE((v >> 32) & 4294967295)
    }

    /* 追加一个字节数组 */
    writeBytes(b: byte[]): void {
        if b == nil || b.length <= 0 {
            return
        }
        this.write_bytes(b.data, b.length)
    }

    /* 追加裸内存（内部用，不对外暴露） */
    private function write_bytes(p: int, cnt: int): void {
        if p == 0 || cnt <= 0 {
            return
        }
        this.reserve(this.len + cnt)
        memcpy(this.data + this.len, p, cnt)
        this.len += cnt
    }

    /* 追加一个 YI 字符串（字符串拼接工具的核心） */
    writeString(s: string): void {
        if s == nil {
            return
        }
        this.write_bytes(*((Ptr<int>)((int)s + 48)), *((Ptr<int>)((int)s + 32)))
    }

    /* 追加另一个 Buffer 的一段（偏移 + 长度） */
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
        this.write_bytes(src.data + so, sl)
    }

    /* ------------------------------------------------------------ 读取 */

    getUint8(off: int): int {
        if off < 0 || off >= this.len {
            return 0
        }
        return *((Ptr<byte>)((int)this.data + off))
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
        *((Ptr<byte>)((int)this.data + off)) = v & 255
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

    /* ------------------------------------------------------------ 管理 */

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
                *((Ptr<byte>)((int)this.data + i)) = 0
                i += 1
            }
        }
        this.len = cnt
    }

    /* ------------------------------------------------------------ 导出 */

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
        memcpy(*((Ptr<int>)((int)o + 48)), this.data + st, ln)
        return o
    }

    /* 全部内容转为字符串 */
    text(): string {
        return this.textAt(0, this.len)
    }

    toString(): string {
        return this.textAt(0, this.len)
    }

    /* 十六进制文本（小写，无前缀） */
    toHex(): string {
        if this.len <= 0 {
            return ""
        }
        var out = String.alloc(this.len * 2)
        var dst = *((Ptr<int>)((int)out + 48))
        var i = 0
        while i < this.len {
            var v = *((Ptr<byte>)((int)this.data + i))
            var hi = (v >> 4) & 15
            var lo = v & 15
            if hi < 10 {
                hi = hi + 48
            } else {
                hi = hi + 87
            }
            if lo < 10 {
                lo = lo + 48
            } else {
                lo = lo + 87
            }
            *((Ptr<byte>)((int)dst + (i * 2))) = hi
            *((Ptr<byte>)((int)dst + (i * 2 + 1))) = lo
            i += 1
        }
        return out
    }

    /* 原生字节数组（长度 = 当前 len，内容复制） */
    bytes(): byte[] {
        var out = new byte[](this.len)
        if this.len > 0 {
            memcpy(*((Ptr<int>)((int)out + 48)), this.data, this.len)
        }
        return out
    }

    /* 字符串 -> Buffer（按 UTF-8 / 原始字节复制） */
    static function from(s: string): Buffer {
        var b = new Buffer()
        if s != nil {
            b.writeString(s)
        }
        return b
    }

    /* 十六进制文本 -> Buffer（忽略非法字符，奇数个时丢弃末尾半字节） */
    static function fromHex(s: string): Buffer {
        var b = new Buffer()
        if s == nil {
            return b
        }
        var hi = -1
        var i = 0
        var n = s.length
        while i < n {
            var c = s.charCodeAt(i)
            var v = -1
            if c >= '0' && c <= '9' {
                v = c - 48
            } else if c >= 'a' && c <= 'f' {
                v = c - 87
            } else if c >= 'A' && c <= 'F' {
                v = c - 55
            }
            i += 1
            if v < 0 {
                continue
            }
            if hi < 0 {
                hi = v
            } else {
                b.writeUint8(hi * 16 + v)
                hi = -1
            }
        }
        return b
    }
}
