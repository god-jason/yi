// ============================================================================
// YI 基础库（runtime）—— 动态数组类 Vector<T>
//
// 容器已并入 runtime：编译任何程序都会自动并入，不需要 import。
//
// 对象布局（与 codegen 的内联下标访问约定一致）：
//   kind 24（2） len 32  cap 40  data 48  esz 56  etag 64
//
// 元素按**自然宽度紧凑存放**，不再固定 16 字节装箱：
//   esz   元素在缓冲里的字节宽度：1/2/4/8；16 表示整箱存放（any / 泛型擦除）
//   etag  元素装箱标签（0 nil、1 bool、2 int、3 uint、4 float、5 ref），
//         紧凑存放时用它还原读出的标签
//
// 泛型参数按"擦除"处理：T 的运行时表示仍是指向 16 字节装箱值的指针，
// 类型只参与静态检查与调用点的装箱/拆箱。具体类型处创建的 Vector 由编译器
// 写入该类型的宽度与标签（codegen 的 emitVecMeta）；泛型擦除处创建时保持
// 默认 esz = 16（整箱存放）。两条路径在方法里都按 esz 分派，因此同一个
// Vector 类型在不同创建点用不同布局也不会错乱。
// ============================================================================

import "strconv"

export class Vector<T> {
    var kind: int = 2
    var len: int = 0
    var cap: int = 0
    var data: int = 0
    var esz: int = 16
    var etag: int = 5

    length(): int {
        return this.len
    }

    isEmpty(): bool {
        return this.len == 0
    }

    /* ------------------------------------------------------------ 元素读写
     * 载荷在元素地址里的偏移：整箱存放跳过 tag 字，紧凑存放从 0 开始。
     * 宽度/标签分派集中在 common.y（与 Array / 打印 / 反射共用一份）。 */

    elemAddr(i: int): int {
        return this.data + i * this.esz
    }

    /* 从装箱值（16 字节箱指针）写入第 i 个元素 */
    copyIn(i: int, b: int): void {
        var e = this.data + i * this.esz
        if this.esz == 16 {
            *((Ptr<int>)((int)e + 0)) = *((Ptr<int>)((int)b + 0))
            *((Ptr<int>)((int)e + 8)) = *((Ptr<int>)((int)b + 8))
            return
        }
        rt_coll_box_elem(b, e, this.esz, this.etag)
    }

    /* 第 i 个元素补一次引用计数（容器是元素的所有者） */
    retainElem(i: int): void {
        var e = this.data + i * this.esz
        if this.esz == 16 {
            rt_coll_retain_box(e)
        } else if this.etag == Tag.Ref {
            rt_retain(*((Ptr<int>)((int)e + 0)))
        }
    }

    /* 预留容量：cap 不足时倍增扩容并搬运已有元素 */
    reserve(need: int): void {
        if need <= this.cap {
            return
        }
        var w = this.esz
        if w <= 0 {
            w = 16
        }
        var nc = this.cap * 2
        if nc < 8 {
            nc = 8
        }
        while nc < need {
            nc = nc * 2
        }
        var nd = rt_alloc(nc * w)
        if this.len > 0 && this.data != 0 {
            memcpy(nd, this.data, this.len * w)
        }
        if this.data != 0 {
            rt_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    add(v: T): void {
        if this.len == this.cap {
            this.reserve(this.len + 1)
        }
        this.copyIn(this.len, v)
        this.len += 1
        /* 容器持有元素：引用载荷计数 +1 */
        rt_coll_retain_box(v)
    }

    get(i: int): T {
        if i < 0 || i >= this.len {
            return rt_nil()
        }
        if this.esz == 16 {
            /* 整箱存放：直接借用缓冲里的箱子 */
            var e = this.data + i * 16
            rt_coll_retain_box(e)
            return e
        }
        /* 紧凑存放：还原成一个 16 字节箱返回（调用方按调用返回值接管） */
        var bp = rt_alloc(16)
        rt_coll_elem_box(bp, this.data + i * this.esz, this.esz, this.etag)
        rt_coll_retain_box(bp)
        return bp
    }

    set(i: int, v: T): void {
        if i < 0 || i >= this.len {
            return
        }
        this.copyIn(i, v)
        /* 覆盖旧元素只 retain 新值，不释放旧值（旧值可能已被借用逃逸） */
        rt_coll_retain_box(v)
    }

    insert(i: int, v: T): void {
        var pos = i
        if pos < 0 {
            pos = 0
        }
        if pos > this.len {
            pos = this.len
        }
        if this.len == this.cap {
            this.reserve(this.len + 1)
        }
        var w = this.esz
        var k = this.len
        while k > pos {
            memcpy(this.data + k * w, this.data + (k - 1) * w, w)
            k -= 1
        }
        this.copyIn(pos, v)
        this.len += 1
        rt_coll_retain_box(v)
    }

    remove(i: int): void {
        if i < 0 || i >= this.len {
            return
        }
        var w = this.esz
        var k = i
        while k + 1 < this.len {
            memcpy(this.data + k * w, this.data + (k + 1) * w, w)
            k += 1
        }
        this.len -= 1
    }

    /* 删除首个等值元素，返回是否删除成功 */
    removeValue(v: T): bool {
        var i = this.indexOf(v)
        if i < 0 {
            return false
        }
        this.remove(i)
        return true
    }

    clear(): void {
        this.len = 0
    }

    /* 清空并**释放**元素引用（ARC 用完就释放）。
     * 与 clear() 的区别：clear() 只把 len 归零，缓冲里每个元素仍各占一个
     * 引用计数（等价于泄漏）；releaseAll() 先把元素逐个 release，再归零 len。
     * 调用方必须保证：此后不再使用从本容器借出的元素引用。 */
    releaseAll(): void {
        if this.len > 0 && this.data != 0 {
            var w = this.esz
            /* 宽度不在 1/2/4/8/16 之内说明布局异常，按整箱（16）处理 */
            if w != 1 && w != 2 && w != 4 && w != 8 && w != 16 {
                w = 16
            }
            rt_coll_release_range_esz(this.data, this.len, w, this.etag)
        }
        this.len = 0
    }

    /* ------------------------------------------------------ 变长数组扩展接口 */

    /* 尾部追加（add 的别名，与 push/pop 成对） */
    push(v: T): void {
        this.add(v)
    }

    /* 弹出尾部元素并从数组里移除（空数组返回 nil 箱） */
    pop(): T {
        if this.len == 0 {
            return rt_nil()
        }
        var i = this.len - 1
        if this.esz == 16 {
            var e = this.data + i * 16
            rt_coll_retain_box(e)
            this.len = i
            return e
        }
        var bp = rt_alloc(16)
        rt_coll_elem_box(bp, this.data + i * this.esz, this.esz, this.etag)
        rt_coll_retain_box(bp)
        this.len = i
        return bp
    }

    /* 首元素（空数组返回 nil 箱） */
    first(): T {
        if this.len == 0 {
            return rt_nil()
        }
        return this.get(0)
    }

    /* 是否为空 */
    empty(): bool {
        return this.len == 0
    }

    /* 复制一份（与 Array.clone 同名） */
    clone(): Vector<T> {
        return this.copy()
    }

    /* ---------------------------------------------------------- 元素原始值读写 */

    loadRaw(i: int): int {
        if i < 0 || i >= this.len {
            return 0
        }
        if this.esz == 16 {
            return *((Ptr<int>)((int)(this.data + i * 16) + 8))
        }
        return rt_coll_elem_load(this.data + i * this.esz, this.esz, this.etag)
    }

    storeRaw(i: int, v: int): void {
        if i < 0 || i >= this.len {
            return
        }
        if this.esz == 16 {
            *((Ptr<int>)((int)(this.data + i * 16) + 8)) = v
            return
        }
        rt_coll_elem_store(this.data + i * this.esz, v, this.esz, this.etag)
    }

    /* 追加另一段元素（按 esz 整段拷贝；引用元素补一次计数） */
    appendFrom(src: Vector<T>, from: int, cnt: int): void {
        if src == nil || cnt <= 0 {
            return
        }
        var need = this.len + cnt
        if need > this.cap {
            this.reserve(need)
        }
        var w = this.esz
        memcpy(this.data + this.len * w, src.data + from * w, cnt * w)
        var old = this.len
        this.len = need
        if this.esz == 16 {
            var i = 0
            while i < cnt {
                rt_coll_retain_box(this.data + (old + i) * 16)
                i += 1
            }
        } else if this.etag == Tag.Ref {
            var k = 0
            while k < cnt {
                rt_retain(*((Ptr<int>)((int)(this.data + (old + k) * w))))
                k += 1
            }
        }
    }

    /* 拼接：返回新数组，原数组不变 */
    concat(other: Vector<T>): Vector<T> {
        var out = new Vector<T>()
        out.esz = this.esz
        out.etag = this.etag
        out.appendFrom(this, 0, this.len)
        if other != nil {
            out.appendFrom(other, 0, other.length)
        }
        return out
    }

    /* 切片：从 begin 起 cnt 个元素 */
    slice(begin: int, cnt: int): Vector<T> {
        var st = begin
        if st < 0 {
            st = 0
        }
        var ed = begin + cnt
        if cnt < 0 || ed > this.len {
            ed = this.len
        }
        var n = ed - st
        if n < 0 {
            n = 0
        }
        var out = new Vector<T>()
        out.esz = this.esz
        out.etag = this.etag
        out.appendFrom(this, st, n)
        return out
    }

    /* ------------------------------------------------------------ 高阶遍历
     * 回调按原始值（int）传递，与 Array<T> 保持一致：
     * 数值元素是扩展后的值，引用元素是裸指针。 */

    foreach(f: function(int): void): void {
        var i = 0
        while i < this.len {
            f(this.loadRaw(i))
            i += 1
        }
    }

    map(f: function(int): int): Vector<T> {
        var out = new Vector<T>()
        out.esz = this.esz
        out.etag = this.etag
        out.reserve(this.len)
        out.len = this.len
        var i = 0
        while i < this.len {
            out.storeRaw(i, f(this.loadRaw(i)))
            i += 1
        }
        return out
    }

    filter(f: function(int): bool): Vector<T> {
        var out = new Vector<T>()
        out.esz = this.esz
        out.etag = this.etag
        out.reserve(this.len)
        var k = 0
        var i = 0
        while i < this.len {
            var v = this.loadRaw(i)
            if f(v) {
                out.storeRaw(k, v)
                k += 1
            }
            i += 1
        }
        out.len = k
        return out
    }

    reduce(init: int, f: function(int, int): int): int {
        var acc = init
        var i = 0
        while i < this.len {
            acc = f(acc, this.loadRaw(i))
            i += 1
        }
        return acc
    }

    /* 载荷值 → 文本（引用元素按对象展开：字符串取内容，容器逐层展开） */
    textOf(v: int): string {
        if this.etag == Tag.Ref {
            /* 字符串对象按内容取文本（rt_obj_text 只认 +16 的 flags） */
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

    join(sep: string): string {
        var out = ""
        var i = 0
        while i < this.len {
            if i > 0 {
                out = out + sep
            }
            out = out + this.textOf(this.loadRaw(i))
            i += 1
        }
        return out
    }

    /* 文本形式：与打印形式一致（[a, b, c]） */
    toString(): string {
        return "[" + this.join(", ") + "]"
    }

    /* 装箱值相等（与其它容器共用同一份实现，见 common.y） */
    sameBox(a: int, b: int): bool {
        return rt_coll_same_box(a, b)
    }

    /* 载荷值相等：字符串按内容比较（与 Array.sameRaw 一致） */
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

    indexOf(v: T): int {
        var i = 0
        while i < this.len {
            if this.esz == 16 {
                if rt_coll_same_box(this.data + i * 16, v) {
                    return i
                }
            } else if this.sameRaw(
                rt_coll_elem_load(this.data + i * this.esz, this.esz, this.etag),
                *((Ptr<int>)((int)v + 8))) {
                return i
            }
            i += 1
        }
        return -1
    }

    contains(v: T): bool {
        return this.indexOf(v) >= 0
    }

    /* 反转（原地）：按元素宽度逐字节交换 */
    reverse(): void {
        var i = 0
        var j = this.len - 1
        var w = this.esz
        while i < j {
            var a = this.data + i * w
            var b = this.data + j * w
            var t = 0
            while t < w {
                var tmp = *((Ptr<byte>)((int)a + t))
                *((Ptr<byte>)((int)a + t)) = *((Ptr<byte>)((int)b + t))
                *((Ptr<byte>)((int)b + t)) = tmp
                t += 1
            }
            i += 1
            j -= 1
        }
    }

    /* 尾部元素（空数组返回 nil 箱） */
    last(): T {
        if this.len == 0 {
            return rt_nil()
        }
        return this.get(this.len - 1)
    }

    copy(): Vector<T> {
        var out = new Vector<T>()
        out.esz = this.esz
        out.etag = this.etag
        out.reserve(this.len)
        if this.len > 0 {
            memcpy(out.data, this.data, this.len * this.esz)
            out.len = this.len
            var i = 0
            while i < this.len {
                out.retainElem(i)
                i += 1
            }
        }
        return out
    }

    static from(src: Vector<T>): Vector<T> {
        var out = new Vector<T>()
        var n = src.length
        var i = 0
        while i < n {
            out.add(src[i])
            i += 1
        }
        return out
    }
}
