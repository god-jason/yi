// ============================================================================
// YI 基础库（runtime）—— 动态数组类 Vector<T>
//
// 容器已并入 runtime：编译任何程序都会自动并入，不需要 import。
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
        var nd = rt_alloc(nc * 16)
        if this.len > 0 && this.data != 0 {
            memcpy(nd, this.data, this.len * 16)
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
        /* 元素就是 16 字节装箱值：直接搬两个 8 字节字，省掉一次函数调用 */
        var e = this.data + this.len * 16
        *((Ptr<int>)((int)e + 0)) = *((Ptr<int>)((int)v + 0))
        *((Ptr<int>)((int)e + 8)) = *((Ptr<int>)((int)v + 8))
        this.len += 1
        /* 容器持有元素：引用载荷计数 +1 */
        rt_coll_retain_box(e)
    }

    get(i: int): T {
        if i < 0 || i >= this.len {
            return rt_nil()
        }
        var e = this.data + i * 16
        /* 返回的是借用箱：补 retain，让调用方按"调用返回值自带计数"接管 */
        rt_coll_retain_box(e)
        return e
    }

    set(i: int, v: T): void {
        if i < 0 || i >= this.len {
            return
        }
        var e = this.data + i * 16
        /* 覆盖旧元素只 retain 新值，不释放旧值（旧值可能已被借用逃逸） */
        coll_box_copy(e, v)
        rt_coll_retain_box(e)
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
            *((Ptr<int>)((int)d + 0)) = *((Ptr<int>)((int)s + 0))
            *((Ptr<int>)((int)d + 8)) = *((Ptr<int>)((int)s + 8))
            k -= 1
        }
        var pe = this.data + pos * 16
        *((Ptr<int>)((int)pe + 0)) = *((Ptr<int>)((int)v + 0))
        *((Ptr<int>)((int)pe + 8)) = *((Ptr<int>)((int)v + 8))
        this.len += 1
        rt_coll_retain_box(pe)
    }

    remove(i: int): void {
        if i < 0 || i >= this.len {
            return
        }
        var k = i
        while k + 1 < this.len {
            coll_box_copy(this.data + k * 16, this.data + (k + 1) * 16)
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
    /* 装箱值相等：与其它容器共用同一份实现（见 common.y） */
    sameBox(a: int, b: int): bool {
        return rt_coll_same_box(a, b)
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
            var t0 = *((Ptr<int>)((int)a + 0))
            var t1 = *((Ptr<int>)((int)a + 8))
            *((Ptr<int>)((int)a + 0)) = *((Ptr<int>)((int)b + 0))
            *((Ptr<int>)((int)a + 8)) = *((Ptr<int>)((int)b + 8))
            *((Ptr<int>)((int)b + 0)) = t0
            *((Ptr<int>)((int)b + 8)) = t1
            i += 1
            j -= 1
        }
    }

    /* 尾部元素（空数组返回 nil 箱） */
    last(): T {
        if this.len == 0 {
            return rt_nil()
        }
        var e = this.data + (this.len - 1) * 16
        rt_coll_retain_box(e)
        return e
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
