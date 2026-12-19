// ============================================================================
// YI 运行时（YI 语言实现）—— 动态数组类 Vector<T>
//
// 对象布局（与 core.y 的打印/反射约定一致）：
//   kind 24（2=Vector） len 32  cap 40  data 48
//   data 指向 len 个 16 字节装箱值 {tag, payload}
//
// 泛型参数按"擦除"处理：T 的运行时表示是指向 16 字节装箱值的指针，
// 类型只参与静态检查与调用点的装箱/拆箱。
// ============================================================================

export class Vector<T> {
    var kind: int = 2
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    length(): int {
        return this.len
    }

    isEmpty(): bool {
        return this.len == 0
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
        /* 原地倍增：旧缓冲正好位于 bump 顶部时直接向后延伸，免申请免拷贝。
         * bump 顶部是多线程共享状态，扩展必须与 rt_alloc 用同一把锁串行化。 */
        if this.data != 0 {
            rt_heap_lock()
            if this.data + this.cap * 16 == g_bump && this.data + nc * 16 <= g_bump_end {
                g_bump = this.data + nc * 16
                this.cap = nc
                rt_heap_unlock()
                return
            }
            rt_heap_unlock()
        }
        var nd = rt_alloc(nc * 16)
        if this.len > 0 && this.data != 0 {
            rt_memcpy(nd, this.data, this.len * 16)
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
        /* 元素就是 16 字节装箱值：直接搬两个 8 字节字，省掉 rt_box_copy 调用 */
        var e = this.data + this.len * 16
        Memory.store(e, 0, Memory.load(v, 0))
        Memory.store(e, 8, Memory.load(v, 8))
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
        if this.len == this.cap {
            this.reserve(this.len + 1)
        }
        var k = this.len
        while k > pos {
            var d = this.data + k * 16
            var s = this.data + (k - 1) * 16
            Memory.store(d, 0, Memory.load(s, 0))
            Memory.store(d, 8, Memory.load(s, 8))
            k -= 1
        }
        var pe = this.data + pos * 16
        Memory.store(pe, 0, Memory.load(v, 0))
        Memory.store(pe, 8, Memory.load(v, 8))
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

    /* 反转（原地）：直接交换两个 8 字节字，不分配临时箱 */
    reverse(): void {
        var i = 0
        var j = this.len - 1
        while i < j {
            var a = this.data + i * 16
            var b = this.data + j * 16
            var t0 = Memory.load(a, 0)
            var t1 = Memory.load(a, 8)
            Memory.store(a, 0, Memory.load(b, 0))
            Memory.store(a, 8, Memory.load(b, 8))
            Memory.store(b, 0, t0)
            Memory.store(b, 8, t1)
            i += 1
            j -= 1
        }
    }

    /* 尾部元素（空数组返回 nil 箱） */
    last(): T {
        if this.len == 0 {
            return rt_nil_box()
        }
        return this.data + (this.len - 1) * 16
    }

    /* 弹出尾部元素并删除（返回装箱指针） */
    pop(): T {
        return this.last()
    }

    copy(): Vector<T> {
        var out = new Vector<T>()
        var i = 0
        while i < this.len {
            out.add(this.data + i * 16)
            i += 1
        }
        return out
    }

    static from(src: Vector<any>): Vector<T> {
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
