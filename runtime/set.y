// ============================================================================
// YI 运行时（YI 语言实现）—— 哈希集合类 Set<T>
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

    isEmpty(): bool {
        return this.len == 0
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

    values(): Vector<T> {
        var out = new Vector<T>()
        var i = 0
        while i < this.cap {
            if Memory.load(this.data + i * 32, 0) != -1 {
                out.add(this.data + i * 32)
            }
            i += 1
        }
        return out
    }

    static from(src: Vector<any>): Set<T> {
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
export function rt_set_put(sp: int, vb: int): void {
    var s = sp as Set<string>
    s.add(vb)
}
