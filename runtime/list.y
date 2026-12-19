// ============================================================================
// YI 运行时（YI 语言实现）—— 链表类 List<T>
//
// 保持与 Vector<T> 相同的对象布局与接口，便于互换使用：
//   kind 24（2） len 32  cap 40  data 48（指向连续的 16 字节装箱值）
// ============================================================================

export class List<T> {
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
            rt_free(this.data)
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

    static from(src: Vector<any>): List<T> {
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
