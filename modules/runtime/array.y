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

import "strconv"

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

    /* 是否为空（isEmpty 的简写，与 empty 系列容器方法保持一致） */
    empty(): bool {
        return this.length == 0
    }

    /* ---------------------------------------------------- 原始值读写（内部） */

    loadRaw(i: int): int {
        if i < 0 || i >= this.length {
            return 0
        }
        var p = this.data + i * this.esz
        /* 元素按自然宽度紧凑存放：1/2/4 字节有符号时符号扩展，其余零扩展 */
        if this.esz == 1 {
            return *((Ptr<byte>)((int)p + 0))
        }
        if this.esz == 2 {
            if this.etag == Tag.Int {
                return *((Ptr<int16>)((int)p + 0))
            }
            return *((Ptr<uint16>)((int)p + 0))
        }
        if this.esz == 4 {
            if this.etag == Tag.Int {
                return *((Ptr<int32>)((int)p + 0))
            }
            return *((Ptr<uint32>)((int)p + 0))
        }
        return *((Ptr<int>)((int)p + 0))
    }

    storeRaw(i: int, v: int): void {
        if i < 0 || i >= this.length {
            return
        }
        var p = this.data + i * this.esz
        if this.esz == 1 {
            *((Ptr<byte>)((int)p + 0)) = v & 255
        } else if this.esz == 2 {
            *((Ptr<uint16>)((int)p + 0)) = v & 65535
        } else if this.esz == 4 {
            *((Ptr<uint32>)((int)p + 0)) = v & 4294967295
        } else {
            *((Ptr<int>)((int)p + 0)) = v
        }
    }

    /* 把第 i 个元素装箱后返回 16 字节箱的指针（方法返回 T 的约定） */
    boxAt(i: int): T {
        var bp = rt_alloc(16)
        *((Ptr<int>)((int)bp + 0)) = this.etag
        *((Ptr<int>)((int)bp + 8)) = this.loadRaw(i)
        /* 借用元素：补 retain，让调用方按"调用返回值自带计数"接管 */
        rt_coll_retain_box(bp)
        return bp
    }

    /* 原始值相等（引用元素按字符串内容比较） */
    sameRaw(a: int, b: int): bool {
        if a == b {
            return true
        }
        if this.etag == Tag.Ref && a != 0 && b != 0 &&
           *((Ptr<int>)((int)a + 24)) == 1 && *((Ptr<int>)((int)b + 24)) == 1 {
            var sa = rt_mem_as_string(a)
            var sb = rt_mem_as_string(b)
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
        memset(d, 0, bytes)
        out.data = d
        return out
    }

    /* -------------------------------------------------------------- 常规操作 */

    /* 复制一份：元素按 esz 整段拷贝，引用元素补一次计数（新数组是所有者） */
    clone(): Array<T> {
        var out = this.makeLike(this.length)
        if this.length > 0 {
            memcpy(out.data, this.data, this.length * this.esz)
            var i = 0
            while i < this.length {
                if this.etag == Tag.Ref {
                    rt_retain(this.loadRaw(i))
                }
                i += 1
            }
        }
        return out
    }

    get(i: int): T {
        if i < 0 || i >= this.length {
            return rt_nil()
        }
        return this.boxAt(i)
    }

    set(i: int, v: T): void {
        var raw = *((Ptr<int>)((int)v + 8))
        /* 引用元素：数组持有引用，写入时 retain（覆盖旧值不释放，避免借用逃逸） */
        if this.etag == Tag.Ref {
            rt_retain(raw)
        }
        this.storeRaw(i, raw)
    }

    last(): T {
        if this.length == 0 {
            return rt_nil()
        }
        return this.boxAt(this.length - 1)
    }

    first(): T {
        if this.length == 0 {
            return rt_nil()
        }
        return this.boxAt(0)
    }

    indexOf(v: T): int {
        var raw = *((Ptr<int>)((int)v + 8))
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

    /* 切片：从 begin 起 cnt 个元素（与 Vector.slice 一致） */
    slice(begin: int, cnt: int): Array<T> {
        var st = begin
        if st < 0 {
            st = 0
        }
        var ed = begin + cnt
        if cnt < 0 || ed > this.length {
            ed = this.length
        }
        var n = ed - st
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
        if this.etag == Tag.Ref {
            /* 字符串对象按内容取文本（rt_obj_text 只认 +16 的 flags，
             * y2 生成的字符串 flags=0，会退化成 <object>） */
            if v != 0 && rt_kind_of(v) == Kind.String {
                return rt_mem_as_string(v)
            }
            return rt_obj_text(v)
        }
        if this.etag == Tag.Float {
            return (string)strconv.bits_f64(v)
        }
        if this.etag == Tag.Bool {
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
        memcpy(*((Ptr<int>)((int)o + 48)), this.data + st * this.esz, ln)
        return o
    }

    text(): string {
        return this.textAt(0, this.length)
    }

    /* 文本形式：与 Vector<T> 的打印形式一致（[a, b, c]） */
    toString(): string {
        return "[" + this.join(", ") + "]"
    }
}

