// ============================================================================
// YI 基础库（runtime）—— 哈希集合类 Set<T>
//
// 容器已并入 runtime：编译任何程序都会自动并入，不需要 import。
//
// 对象布局：kind 24（4） len 32  cap 40  data 48
//   data 指向 cap 个 32 字节条目（只用前 16 字节存值，空槽 tag = -1）。
// ============================================================================

export class Set<T> {
    var kind: int = 4
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    size(): int {
        return this.len
    }

    /* 文本形式：{a, b}（与打印一致） */
    toString(): string {
        return rt_obj_text((int)this)
    }

    isEmpty(): bool {
        return this.len == 0
    }

    /* 装箱值哈希：与其它容器共用同一份实现（见 common.y） */
    hashBox(b: T): int {
        return rt_coll_hash_box(b)
    }

    /* 装箱值相等：与其它容器共用同一份实现（见 common.y） */
    sameBox(a: int, b: int): bool {
        return rt_coll_same_box(a, b)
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
            if *((Ptr<int>)((int)e + 0)) == -1 {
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
            if *((Ptr<int>)((int)e + 0)) == -1 {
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
            *((Ptr<int>)((int)nd + (i * 32))) = -1
            i += 1
        }
        this.cap = nc
        this.data = nd
        i = 0
        while i < oldCap {
            var e = old + i * 32
            if *((Ptr<int>)((int)e + 0)) != -1 {
                var slot = this.slotOf(e)
                if slot >= 0 {
                    coll_box_copy(nd + slot * 32, e)
                }
            }
            i += 1
        }
        if old != 0 {
            rt_free(old)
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
        coll_box_copy(this.data + slot * 32, v)
        rt_coll_retain_box(this.data + slot * 32)
        this.len += 1
    }

    remove(v: T): void {
        var slot = this.findSlot(v)
        if slot < 0 {
            return
        }
        *((Ptr<int>)((int)(this.data + slot * 32) + 0)) = -1
        this.len -= 1
    }

    has(v: T): bool {
        return this.findSlot(v) >= 0
    }

    clear(): void {
        /* 只清空槽位，不释放元素：借出去的元素可能仍被调用方持有 */
        var i = 0
        while i < this.cap {
            *((Ptr<int>)((int)this.data + (i * 32))) = -1
            i += 1
        }
        this.len = 0
    }

    values(): Vector<T> {
        var out = new Vector<T>()
        var i = 0
        while i < this.cap {
            if *((Ptr<int>)((int)(this.data + i * 32) + 0)) != -1 {
                out.add(this.data + i * 32)
            }
            i += 1
        }
        return out
    }

    static from(src: Vector<T>): Set<T> {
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

/* ---------------------------------------------------------------- 装箱桥接
 * 参数是 16 字节装箱值的地址（见 map.y 的说明：int → 泛型形参位直通）。 */
export function coll_set_put(sp: int, vb: int): void {
    var s = sp as Set<string>
    s.add(vb)
}
