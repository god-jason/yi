// ============================================================================
// YI 运行时（YI 语言实现）—— 原生数组类 Array<T>
//
// 语言层的 type[] / type[n] 就是 Array<T> 的实例（编译期自动实例化）：
//   var buf: uint8[] = new uint8[128]     // 128 字节的紧凑缓冲
//   buf.length / buf.cap                   // 长度与容量（字段）
//   var all = a + b                        // 拼接：产生新数组，原数组不变
//
// 长度**不可变**：数组在 new 时确定长度，之后没有 push/pop 之类的原地增长方法。
// 需要变化的集合请用 Vector<T>（装箱动态数组），或通过 + / concat / slice / map /
// filter 产生新数组。
//
// 与 Vector<T> 的区别：元素不做 16 字节装箱，而是按元素宽度紧凑存放
// （byte/uint8/int8/bool 为 1 字节，其余受支持类型为 8 字节）。
//
// 对象布局（与 codegen 的内联下标访问约定一致）：
//   kind 24（10=Array） length 32  cap 40  data 48  esz 56（元素字节宽度）
//   etag 64（元素装箱标签：0 nil、1 bool、2 int、3 uint、4 float、5 ref）
//
// 泛型参数按"擦除"处理：方法内的 T 形参仍是 16 字节装箱值的指针
// （调用点负责装箱），方法体按 etag/esz 还原成原始值。
// ============================================================================

export class Array<T> {
    var kind: int = 10
    var length: int = 0
    var cap: int = 0
    var data: int = 0
    var esz: int = 8
    var etag: int = 2

    isEmpty(): bool {
        return this.length == 0
    }

    /* ---------------------------------------------------- 原始值读写（内部） */

    loadRaw(i: int): int {
        if i < 0 || i >= this.length {
            return 0
        }
        var p = this.data + i * this.esz
        if this.esz == 1 {
            return Memory.load8(p, 0)
        }
        return Memory.load(p, 0)
    }

    storeRaw(i: int, v: int): void {
        if i < 0 || i >= this.length {
            return
        }
        var p = this.data + i * this.esz
        if this.esz == 1 {
            Memory.store8(p, 0, v & 255)
        } else {
            Memory.store(p, 0, v)
        }
    }

    /* 把第 i 个元素装箱后返回 16 字节箱的指针（方法返回 T 的约定） */
    boxAt(i: int): T {
        var bp = rt_alloc(16)
        Memory.store(bp, 0, this.etag)
        Memory.store(bp, 8, this.loadRaw(i))
        /* 借用元素：补 retain，让调用方按"调用返回值自带计数"接管 */
        rt_coll_retainBox(bp)
        return bp
    }

    /* 原始值相等（引用元素按字符串内容比较） */
    sameRaw(a: int, b: int): bool {
        if a == b {
            return true
        }
        if this.etag == RtTag.Ref && a != 0 && b != 0 &&
           Memory.load(a, 24) == 1 && Memory.load(b, 24) == 1 {
            var sa = Memory.asString(a)
            var sb = Memory.asString(b)
            return sa.equals(sb)
        }
        return false
    }

    /* 内部：按给定长度新建同类型数组（长度即容量，内容清零） */
    makeLike(n: int): Array<T> {
        var out = new Array<T>()
        out.esz = this.esz
        out.etag = this.etag
        out.length = n
        out.cap = n
        var bytes = n * this.esz
        if bytes < 8 {
            bytes = 8
        }
        var d = rt_alloc(bytes)
        rt_memset(d, 0, bytes)
        out.data = d
        return out
    }

    /* -------------------------------------------------------------- 常规操作 */

    get(i: int): T {
        if i < 0 || i >= this.length {
            return rt_nil_box()
        }
        return this.boxAt(i)
    }

    set(i: int, v: T): void {
        var raw = Memory.load(v, 8)
        /* 引用元素：数组持有引用，写入时 retain（覆盖旧值不释放，避免借用逃逸） */
        if this.etag == RtTag.Ref {
            rt_retain(raw)
        }
        this.storeRaw(i, raw)
    }

    last(): T {
        if this.length == 0 {
            return rt_nil_box()
        }
        return this.boxAt(this.length - 1)
    }

    first(): T {
        if this.length == 0 {
            return rt_nil_box()
        }
        return this.boxAt(0)
    }

    indexOf(v: T): int {
        var raw = Memory.load(v, 8)
        var i = 0
        while i < this.length {
            if this.sameRaw(this.loadRaw(i), raw) {
                return i
            }
            i += 1
        }
        return -1
    }

    contains(v: T): bool {
        return this.indexOf(v) >= 0
    }

    /* 拼接：返回新数组（长度 = 两段之和） */
    concat(other: Array<T>): Array<T> {
        var m = 0
        if other != nil {
            m = other.length
        }
        var out = this.makeLike(this.length + m)
        var i = 0
        while i < this.length {
            out.storeRaw(i, this.loadRaw(i))
            i += 1
        }
        var k = 0
        while k < m {
            out.storeRaw(this.length + k, other.loadRaw(k))
            k += 1
        }
        return out
    }

    /* ------------------------------------------------------------ 高阶遍历
     * 回调按原始值（int）传递：原生数组一般用于基础类型。
     * 引用类型元素（string / 对象）在回调里是裸指针。 */

    foreach(f: function(int): void): void {
        var i = 0
        while i < this.length {
            f(this.loadRaw(i))
            i += 1
        }
    }

    map(f: function(int): int): Array<T> {
        var out = this.makeLike(this.length)
        var i = 0
        while i < this.length {
            out.storeRaw(i, f(this.loadRaw(i)))
            i += 1
        }
        return out
    }

    filter(f: function(int): bool): Array<T> {
        /* 先按最大长度分配，最后把 length 收窄到实际命中数（构造期内部操作） */
        var out = this.makeLike(this.length)
        var k = 0
        var i = 0
        while i < this.length {
            var v = this.loadRaw(i)
            if f(v) {
                out.storeRaw(k, v)
                k += 1
            }
            i += 1
        }
        out.length = k
        out.cap = k
        return out
    }

    reduce(init: int, f: function(int, int): int): int {
        var acc = init
        var i = 0
        while i < this.length {
            acc = f(acc, this.loadRaw(i))
            i += 1
        }
        return acc
    }

    slice(begin: int, cnt: int): Array<T> {
        var st = begin
        if st < 0 {
            st = 0
        }
        var end = begin + cnt
        if cnt < 0 || end > this.length {
            end = this.length
        }
        var n = end - st
        if n < 0 {
            n = 0
        }
        var out = this.makeLike(n)
        var i = 0
        while i < n {
            out.storeRaw(i, this.loadRaw(st + i))
            i += 1
        }
        return out
    }

    /* 元素按文本拼接（数值元素直接格式化，引用元素按字符串内容） */
    join(sep: string): string {
        var out = ""
        var i = 0
        while i < this.length {
            if i > 0 {
                out = out + sep
            }
            out = out + this.textOf(this.loadRaw(i))
            i += 1
        }
        return out
    }

    textOf(v: int): string {
        if this.etag == RtTag.Ref {
            return Memory.asString(v)
        }
        if this.etag == RtTag.Float {
            return (string)Memory.bitsF64(v)
        }
        if this.etag == RtTag.Bool {
            return (string)(v != 0)
        }
        return (string)v
    }

    /* -------------------------------------------------------- 字节视图辅助 */

    getUint8(off: int): int {
        return this.loadRaw(off)
    }

    setUint8(off: int, v: int): void {
        this.storeRaw(off, v & 255)
    }

    /* 取某段字节的文本（不改变数组） */
    textAt(off: int, cnt: int): string {
        var st = off
        var ln = cnt
        if st < 0 {
            st = 0
        }
        if st >= this.length || ln <= 0 {
            return ""
        }
        if st + ln > this.length {
            ln = this.length - st
        }
        var o = String.alloc(ln)
        rt_memcpy(Memory.load(o, 48), this.data + st * this.esz, ln)
        return o
    }

    text(): string {
        return this.textAt(0, this.length)
    }
}

/* ---------------------------------------------------------------- 运行时入口 */

/* 数组拼接：a + b 的运行时实现（返回新的 Array 对象指针） */
export function rt_narr_concat(a: int, b: int): int {
    var al = Memory.load(a, 32)
    var bl = Memory.load(b, 32)
    var esz = Memory.load(a, 56)
    var n = al + bl
    var out = new Array<int>()
    out.length = n
    out.cap = n
    out.esz = esz
    out.etag = Memory.load(a, 64)
    var bytes = n * esz
    if bytes < 8 {
        bytes = 8
    }
    var d = rt_alloc(bytes)
    if al > 0 {
        rt_memcpy(d, Memory.load(a, 48), al * esz)
    }
    if bl > 0 {
        rt_memcpy(d + al * esz, Memory.load(b, 48), bl * esz)
    }
    out.data = d
    return out
}

/* 文本 → 字节数组（长度为字符串字节数）：字符串与 byte[] 的互转入口 */
export function bytes_ofString(s: string): byte[] {
    var n = 0
    if s != nil {
        n = Memory.load(s, 32)
    }
    var out = new Array<int>()
    out.length = n
    out.cap = n
    out.esz = 1
    out.etag = RtTag.Uint
    var bytes = n
    if bytes < 8 {
        bytes = 8
    }
    var d = rt_alloc(bytes)
    rt_memset(d, 0, bytes)
    if n > 0 {
        rt_memcpy(d, Memory.load(s, 48), n)
    }
    out.data = d
    return out
}
