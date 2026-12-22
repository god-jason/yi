// ============================================================================
// YI 基础库（runtime）—— 链表类 List<T>
//
// 容器已并入 runtime：编译任何程序都会自动并入，不需要 import。
//
// 保持与 Vector<T> 相同的对象布局与接口，便于互换使用：
//   kind 24（2） len 32  cap 40  data 48  esz 56  etag 64
// 元素仍固定整箱（16 字节）存放，esz 恒为 16：放进这两个槽是为了与 Vector
// 布局一致（销毁容器时按 ESz/ETag 分派），List 自身不使用。
// ============================================================================

export class List<T> {
    var kind: int = 2
    var len: int = 0
    var cap: int = 0
    var data: int = 0
    var esz: int = 16
    var etag: int = 5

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
            memcpy(nd, this.data, this.len * 16)
        }
        if this.data != 0 {
            rt_free(this.data)
        }
        this.cap = nc
        this.data = nd
    }

    add(v: T): void {
        this.reserve(this.len + 1)
        coll_box_copy(this.data + this.len * 16, v)
        this.len += 1
        rt_coll_retain_box(this.data + (this.len - 1) * 16)
    }

    get(i: int): T {
        if i < 0 || i >= this.len {
            return rt_nil()
        }
        var e = this.data + i * 16
        /* 返回借用箱：补 retain，让调用方按"调用返回值自带计数"接管 */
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
        this.reserve(this.len + 1)
        var k = this.len
        while k > pos {
            coll_box_copy(this.data + k * 16, this.data + (k - 1) * 16)
            k -= 1
        }
        coll_box_copy(this.data + pos * 16, v)
        this.len += 1
        rt_coll_retain_box(this.data + pos * 16)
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

    clear(): void {
        this.len = 0
    }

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

    static from(src: Vector<T>): List<T> {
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
