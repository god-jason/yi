// ============================================================================
// YI 运行时（YI 语言实现）—— 容器类
//
// 这里只有类，没有 rt_* 自由函数：Array<T> / List<T> / Map<K,V> / Set<T> /
// Buffer / Bytes / Error / Event 全部用 YI 类实现，内部只依赖 rt_core.y 的
// 底层原语（rt_alloc / rt_memcpy / rt_plat_free / rt_box_copy / rt_string_eq /
// rt_str_alloc / rt_plat_sleep）与 Memory.*。
//
// 对象布局（与 rt_core.y 的打印/反射约定一致）：
//   kind 24  2=Array 3=Map 4=Set 5=Buffer 6=Bytes 8=Error 9=Event
//   len  32  cap  40  data 48
//   Array：data 指向 len 个 16 字节装箱值
//   Map/Set：data 指向 cap 个 32 字节条目（键装箱 + 值装箱；空条目标记为 -1）
//   Buffer/Bytes：data 指向字节缓冲
//
// 泛型参数按"擦除"处理：T 的运行时表示是指向 16 字节装箱值 {tag,payload}
// 的指针，类型只参与静态检查与调用点的装箱/拆箱。
// ============================================================================

class Array<T> {
    var kind: int = 2
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    length(): int {
        return this.len
    }

    /* 预留容量：cap 不足时倍增扩容并搬运已有元素 */
    reserve(need: int): void {
        if need <= this.cap {
            return
        }
        var nc = this.cap * 2
        if nc < 8 {
            nc = 8
        }
        while nc < need {
            nc = nc * 2
        }
        var nd = rt_alloc(nc * 16)
        if this.len > 0 && this.data != 0 {
            rt_memcpy(nd, this.data, this.len * 16)
        }
        if this.data != 0 {
            rt_plat_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    add(v: T): void {
        this.reserve(this.len + 1)
        rt_box_copy(this.data + this.len * 16, v)
        this.len += 1
    }

    get(i: int): T {
        if i < 0 || i >= this.len {
            return rt_nil_box()
        }
        return this.data + i * 16
    }

    set(i: int, v: T): void {
        if i < 0 || i >= this.len {
            return
        }
        rt_box_copy(this.data + i * 16, v)
    }

    insert(i: int, v: T): void {
        var pos = i
        if pos < 0 {
            pos = 0
        }
        if pos > this.len {
            pos = this.len
        }
        this.reserve(this.len + 1)
        var k = this.len
        while k > pos {
            rt_box_copy(this.data + k * 16, this.data + (k - 1) * 16)
            k -= 1
        }
        rt_box_copy(this.data + pos * 16, v)
        this.len += 1
    }

    remove(i: int): void {
        if i < 0 || i >= this.len {
            return
        }
        var k = i
        while k + 1 < this.len {
            rt_box_copy(this.data + k * 16, this.data + (k + 1) * 16)
            k += 1
        }
        this.len -= 1
    }

    clear(): void {
        this.len = 0
    }

    /* 装箱值相等（字符串按内容比较） */
    sameBox(a: int, b: int): bool {
        var ta = Memory.load(a, 0)
        var tb = Memory.load(b, 0)
        if ta != tb {
            return false
        }
        var va = Memory.load(a, 8)
        var vb = Memory.load(b, 8)
        if va == vb {
            return true
        }
        if ta == 5 && va != 0 && vb != 0 && Memory.load(va, 24) == 1 &&
           Memory.load(vb, 24) == 1 {
            return rt_string_eq(va, vb) != 0
        }
        return false
    }

    indexOf(v: T): int {
        var i = 0
        while i < this.len {
            if this.sameBox(this.data + i * 16, v) {
                return i
            }
            i += 1
        }
        return -1
    }

    contains(v: T): bool {
        return this.indexOf(v) >= 0
    }

    static from(src: Array<any>): Array<T> {
        var out = new Array<T>()
        var n = src.length
        var i = 0
        while i < n {
            out.add(src[i])
            i += 1
        }
        return out
    }
}

class List<T> {
    var kind: int = 2
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    length(): int {
        return this.len
    }

    reserve(need: int): void {
        if need <= this.cap {
            return
        }
        var nc = this.cap * 2
        if nc < 8 {
            nc = 8
        }
        while nc < need {
            nc = nc * 2
        }
        var nd = rt_alloc(nc * 16)
        if this.len > 0 && this.data != 0 {
            rt_memcpy(nd, this.data, this.len * 16)
        }
        if this.data != 0 {
            rt_plat_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    add(v: T): void {
        this.reserve(this.len + 1)
        rt_box_copy(this.data + this.len * 16, v)
        this.len += 1
    }

    get(i: int): T {
        if i < 0 || i >= this.len {
            return rt_nil_box()
        }
        return this.data + i * 16
    }

    set(i: int, v: T): void {
        if i < 0 || i >= this.len {
            return
        }
        rt_box_copy(this.data + i * 16, v)
    }

    insert(i: int, v: T): void {
        var pos = i
        if pos < 0 {
            pos = 0
        }
        if pos > this.len {
            pos = this.len
        }
        this.reserve(this.len + 1)
        var k = this.len
        while k > pos {
            rt_box_copy(this.data + k * 16, this.data + (k - 1) * 16)
            k -= 1
        }
        rt_box_copy(this.data + pos * 16, v)
        this.len += 1
    }

    remove(i: int): void {
        if i < 0 || i >= this.len {
            return
        }
        var k = i
        while k + 1 < this.len {
            rt_box_copy(this.data + k * 16, this.data + (k + 1) * 16)
            k += 1
        }
        this.len -= 1
    }

    clear(): void {
        this.len = 0
    }

    sameBox(a: int, b: int): bool {
        var ta = Memory.load(a, 0)
        var tb = Memory.load(b, 0)
        if ta != tb {
            return false
        }
        var va = Memory.load(a, 8)
        var vb = Memory.load(b, 8)
        if va == vb {
            return true
        }
        if ta == 5 && va != 0 && vb != 0 && Memory.load(va, 24) == 1 &&
           Memory.load(vb, 24) == 1 {
            return rt_string_eq(va, vb) != 0
        }
        return false
    }

    indexOf(v: T): int {
        var i = 0
        while i < this.len {
            if this.sameBox(this.data + i * 16, v) {
                return i
            }
            i += 1
        }
        return -1
    }

    contains(v: T): bool {
        return this.indexOf(v) >= 0
    }

    static from(src: Array<any>): List<T> {
        var out = new List<T>()
        var n = src.length
        var i = 0
        while i < n {
            out.add(src[i])
            i += 1
        }
        return out
    }
}

class Map<K, V> {
    var kind: int = 3
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    size(): int {
        return this.len
    }

    hashBox(b: K): int {
        var t = Memory.load(b, 0)
        var v = Memory.load(b, 8)
        if t == 0 {
            return 0
        }
        if t == 5 {
            if v != 0 && Memory.load(v, 24) == 1 {
                /* 字符串：FNV-1a */
                var n = Memory.load(v, 32)
                var d = Memory.load(v, 48)
                var h = 2166136261
                var i = 0
                while i < n {
                    h = (h * 16777619) + Memory.load8(d, i)
                    i += 1
                }
                return h
            }
            return v
        }
        return v * 31
    }

    sameBox(a: int, b: int): bool {
        var ta = Memory.load(a, 0)
        var tb = Memory.load(b, 0)
        if ta != tb {
            return false
        }
        var va = Memory.load(a, 8)
        var vb = Memory.load(b, 8)
        if va == vb {
            return true
        }
        if ta == 5 && va != 0 && vb != 0 && Memory.load(va, 24) == 1 &&
           Memory.load(vb, 24) == 1 {
            return rt_string_eq(va, vb) != 0
        }
        return false
    }

    /* 插入位置：空槽或同键槽；表满返回 -1 */
    slotOf(kb: K): int {
        if this.cap == 0 {
            return -1
        }
        var hv = this.hashBox(kb)
        var start = hv - (hv / this.cap) * this.cap
        if start < 0 {
            start = 0 - start
        }
        var i = start
        var probes = 0
        while probes < this.cap {
            var e = this.data + i * 32
            if Memory.load(e, 0) == -1 {
                return i
            }
            if this.sameBox(e, kb) {
                return i
            }
            i += 1
            if i >= this.cap {
                i = 0
            }
            probes += 1
        }
        return -1
    }

    findSlot(kb: K): int {
        if this.cap == 0 {
            return -1
        }
        var hv = this.hashBox(kb)
        var start = hv - (hv / this.cap) * this.cap
        if start < 0 {
            start = 0 - start
        }
        var i = start
        var probes = 0
        while probes < this.cap {
            var e = this.data + i * 32
            var tag = Memory.load(e, 0)
            if tag == -1 {
                return -1
            }
            if this.sameBox(e, kb) {
                return i
            }
            i += 1
            if i >= this.cap {
                i = 0
            }
            probes += 1
        }
        return -1
    }

    grow(): void {
        var nc = this.cap * 2
        if nc < 16 {
            nc = 16
        }
        var old = this.data
        var oldCap = this.cap
        var nd = rt_alloc(nc * 32)
        var i = 0
        while i < nc {
            Memory.store(nd, i * 32, -1)
            i += 1
        }
        this.cap = nc
        this.data = nd
        i = 0
        while i < oldCap {
            var e = old + i * 32
            if Memory.load(e, 0) != -1 {
                var slot = this.slotOf(e)
                if slot >= 0 {
                    rt_box_copy(nd + slot * 32, e)
                    rt_box_copy(nd + slot * 32 + 16, e + 16)
                }
            }
            i += 1
        }
        if old != 0 {
            rt_plat_free(old)
        }
    }

    set(k: K, v: V): void {
        if this.cap == 0 || this.len * 2 >= this.cap {
            this.grow()
        }
        var slot = this.findSlot(k)
        if slot >= 0 {
            rt_box_copy(this.data + slot * 32 + 16, v)
            return
        }
        slot = this.slotOf(k)
        if slot < 0 {
            return
        }
        var e = this.data + slot * 32
        rt_box_copy(e, k)
        rt_box_copy(e + 16, v)
        this.len += 1
    }

    get(k: K): V {
        if this.cap == 0 {
            return rt_nil_box()
        }
        var slot = this.findSlot(k)
        if slot < 0 {
            return rt_nil_box()
        }
        return this.data + slot * 32 + 16
    }

    has(k: K): bool {
        return this.findSlot(k) >= 0
    }

    delete(k: K): void {
        var slot = this.findSlot(k)
        if slot < 0 {
            return
        }
        Memory.store(this.data + slot * 32, 0, -1)
        this.len -= 1
    }

    clear(): void {
        var i = 0
        while i < this.cap {
            Memory.store(this.data, i * 32, -1)
            i += 1
        }
        this.len = 0
    }

    keys(): Array<K> {
        var out = new Array<K>()
        var i = 0
        while i < this.cap {
            if Memory.load(this.data + i * 32, 0) != -1 {
                out.add(this.data + i * 32)
            }
            i += 1
        }
        return out
    }

    values(): Array<V> {
        var out = new Array<V>()
        var i = 0
        while i < this.cap {
            if Memory.load(this.data + i * 32, 0) != -1 {
                out.add(this.data + i * 32 + 16)
            }
            i += 1
        }
        return out
    }
}

class Set<T> {
    var kind: int = 4
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    size(): int {
        return this.len
    }

    hashBox(b: T): int {
        var t = Memory.load(b, 0)
        var v = Memory.load(b, 8)
        if t == 0 {
            return 0
        }
        if t == 5 {
            if v != 0 && Memory.load(v, 24) == 1 {
                var n = Memory.load(v, 32)
                var d = Memory.load(v, 48)
                var h = 2166136261
                var i = 0
                while i < n {
                    h = (h * 16777619) + Memory.load8(d, i)
                    i += 1
                }
                return h
            }
            return v
        }
        return v * 31
    }

    sameBox(a: int, b: int): bool {
        var ta = Memory.load(a, 0)
        var tb = Memory.load(b, 0)
        if ta != tb {
            return false
        }
        var va = Memory.load(a, 8)
        var vb = Memory.load(b, 8)
        if va == vb {
            return true
        }
        if ta == 5 && va != 0 && vb != 0 && Memory.load(va, 24) == 1 &&
           Memory.load(vb, 24) == 1 {
            return rt_string_eq(va, vb) != 0
        }
        return false
    }

    slotOf(kb: T): int {
        if this.cap == 0 {
            return -1
        }
        var hv = this.hashBox(kb)
        var start = hv - (hv / this.cap) * this.cap
        if start < 0 {
            start = 0 - start
        }
        var i = start
        var probes = 0
        while probes < this.cap {
            var e = this.data + i * 32
            if Memory.load(e, 0) == -1 {
                return i
            }
            if this.sameBox(e, kb) {
                return i
            }
            i += 1
            if i >= this.cap {
                i = 0
            }
            probes += 1
        }
        return -1
    }

    findSlot(kb: T): int {
        if this.cap == 0 {
            return -1
        }
        var hv = this.hashBox(kb)
        var start = hv - (hv / this.cap) * this.cap
        if start < 0 {
            start = 0 - start
        }
        var i = start
        var probes = 0
        while probes < this.cap {
            var e = this.data + i * 32
            if Memory.load(e, 0) == -1 {
                return -1
            }
            if this.sameBox(e, kb) {
                return i
            }
            i += 1
            if i >= this.cap {
                i = 0
            }
            probes += 1
        }
        return -1
    }

    grow(): void {
        var nc = this.cap * 2
        if nc < 16 {
            nc = 16
        }
        var old = this.data
        var oldCap = this.cap
        var nd = rt_alloc(nc * 32)
        var i = 0
        while i < nc {
            Memory.store(nd, i * 32, -1)
            i += 1
        }
        this.cap = nc
        this.data = nd
        i = 0
        while i < oldCap {
            var e = old + i * 32
            if Memory.load(e, 0) != -1 {
                var slot = this.slotOf(e)
                if slot >= 0 {
                    rt_box_copy(nd + slot * 32, e)
                }
            }
            i += 1
        }
        if old != 0 {
            rt_plat_free(old)
        }
    }

    add(v: T): void {
        if this.cap == 0 || this.len * 2 >= this.cap {
            this.grow()
        }
        if this.findSlot(v) >= 0 {
            return
        }
        var slot = this.slotOf(v)
        if slot < 0 {
            return
        }
        rt_box_copy(this.data + slot * 32, v)
        this.len += 1
    }

    remove(v: T): void {
        var slot = this.findSlot(v)
        if slot < 0 {
            return
        }
        Memory.store(this.data + slot * 32, 0, -1)
        this.len -= 1
    }

    has(v: T): bool {
        return this.findSlot(v) >= 0
    }

    clear(): void {
        var i = 0
        while i < this.cap {
            Memory.store(this.data, i * 32, -1)
            i += 1
        }
        this.len = 0
    }

    values(): Array<T> {
        var out = new Array<T>()
        var i = 0
        while i < this.cap {
            if Memory.load(this.data + i * 32, 0) != -1 {
                out.add(this.data + i * 32)
            }
            i += 1
        }
        return out
    }

    static from(src: Array<any>): Set<T> {
        var out = new Set<T>()
        var n = src.length
        var i = 0
        while i < n {
            out.add(src[i])
            i += 1
        }
        return out
    }
}

class Buffer {
    var kind: int = 5
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    length(): int {
        return this.len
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
            rt_plat_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    writeUint8(v: int): void {
        this.reserve(this.len + 1)
        Memory.store8(this.data, this.len, v & 255)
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
        return Memory.load8(this.data, off)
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
        Memory.store8(this.data, off, v & 255)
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
                Memory.store8(this.data, i, 0)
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
        var o = rt_str_alloc(ln)
        rt_memcpy(Memory.load(o, 48), this.data + st, ln)
        return o
    }
}

/* Bytes：定长字节块（kind 6） */
class Bytes {
    var kind: int = 6
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    init(n: int) {
        var cnt = n
        if cnt < 0 {
            cnt = 0
        }
        this.len = cnt
        this.cap = cnt
        if cnt > 0 {
            this.data = rt_alloc(cnt)
            var i = 0
            while i < cnt {
                Memory.store8(this.data, i, 0)
                i += 1
            }
        }
    }

    length(): int {
        return this.len
    }

    get(i: int): int {
        if i < 0 || i >= this.len {
            return 0
        }
        return Memory.load8(this.data, i)
    }

    set(i: int, v: int): void {
        if i < 0 || i >= this.len {
            return
        }
        Memory.store8(this.data, i, v - (v / 256) * 256)
    }

    static fromString(s: string): Bytes {
        var n = s.length
        var o = new Bytes(n)
        if n > 0 {
            rt_memcpy(o.data, Memory.load(s, 48), n)
        }
        return o
    }
}

/* Error：错误对象（kind 8：偏移 32 为消息串，偏移 56 为描述符指针） */
class Error {
    var kind: int = 8
    var msg: string = ""
    var cap: int = 0
    var data: int = 0
    var aux: int = 0

    init(desc: int, text: string) {
        this.aux = desc
        this.msg = text
    }

    message(): string {
        return this.msg
    }
}

/* Event：单线程轮询实现的信号（kind 9：aux 为置位标志） */
class Event {
    var kind: int = 9
    var len: int = 0
    var cap: int = 0
    var data: int = 0
    var aux: int = 0

    set(): void {
        this.aux = 1
    }

    reset(): void {
        this.aux = 0
    }

    isSet(): bool {
        return this.aux != 0
    }

    wait(): void {
        while this.aux == 0 {
            rt_plat_sleep(1)
        }
    }
}
