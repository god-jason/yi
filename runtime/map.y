// ============================================================================
// YI 运行时（YI 语言实现）—— 哈希映射类 Map<K, V>
//
// 对象布局：kind 24（3） len 32  cap 40  data 48
//   data 指向 cap 个 32 字节条目（键 16 字节装箱 + 值 16 字节装箱），
//   空条目以 tag = -1 标记（与 core.y 的遍历/打印约定一致）。
// ============================================================================

export class Map<K, V> {
    var kind: int = 3
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    size(): int {
        return this.len
    }

    isEmpty(): bool {
        return this.len == 0
    }

    /* 装箱值哈希：字符串 FNV-1a，其余按载荷混合 */
    hashBox(b: K): int {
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

    /* 插入位置：空槽或同键槽；表满返回 -1
     * cap 恒为 2 的幂，用掩码代替除法取模 */
    slotOf(kb: K): int {
        if this.cap == 0 {
            return -1
        }
        var hv = this.hashBox(kb)
        var start = hv & (this.cap - 1)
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
        var start = hv & (this.cap - 1)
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

    /* 一次探测完成"找同键槽 / 找空槽"：
     * 返回值 = 槽下标*2 + 命中标志；-1 表示表满（无空槽）。
     * 命中时该槽就是同键槽，未命中时返回可插入的空槽。
     * 这里把 hashBox / sameBox 内联进来，每次查找只留一次方法调用。 */
    probe(kb: K): int {
        if this.cap == 0 {
            return -1
        }
        var kt = Memory.load(kb, 0)
        var kv = Memory.load(kb, 8)
        var hv = 0
        if kt == 5 {
            if kv != 0 && Memory.load(kv, 24) == 1 {
                var hn = Memory.load(kv, 32)
                var hd = Memory.load(kv, 48)
                hv = 2166136261
                var hi = 0
                while hi < hn {
                    hv = (hv * 16777619) + Memory.load8(hd, hi)
                    hi += 1
                }
            } else {
                hv = kv
            }
        } else if kt != 0 {
            hv = kv * 31
        }
        var i = hv & (this.cap - 1)
        var probes = 0
        while probes < this.cap {
            var e = this.data + i * 32
            var tag = Memory.load(e, 0)
            if tag == -1 {
                return i * 2
            }
            if tag == kt {
                var ev = Memory.load(e, 8)
                if ev == kv {
                    return i * 2 + 1
                }
                if kt == 5 && ev != 0 && kv != 0 && Memory.load(ev, 24) == 1 {
                    if rt_string_eq(ev, kv) != 0 {
                        return i * 2 + 1
                    }
                }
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
            rt_free(old)
        }
    }

    set(k: K, v: V): void {
        if this.cap == 0 || this.len * 2 >= this.cap {
            this.grow()
        }
        var pr = this.probe(k)
        if pr < 0 {
            return
        }
        var slot = pr >> 1
        if pr & 1 == 1 {
            rt_box_copy(this.data + slot * 32 + 16, v)
            return
        }
        var e = this.data + slot * 32
        rt_box_copy(e, k)
        rt_box_copy(e + 16, v)
        this.len += 1
    }

    get(k: K): V {
        var pr = this.probe(k)
        if pr < 0 {
            return rt_nil_box()
        }
        if pr & 1 == 0 {
            return rt_nil_box()
        }
        return this.data + (pr >> 1) * 32 + 16
    }

    has(k: K): bool {
        var pr = this.probe(k)
        if pr < 0 {
            return false
        }
        return pr & 1 == 1
    }

    delete(k: K): void {
        var pr = this.probe(k)
        if pr < 0 {
            return
        }
        if pr & 1 == 0 {
            return
        }
        Memory.store(this.data + (pr >> 1) * 32, 0, -1)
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

    keys(): Vector<K> {
        var out = new Vector<K>()
        var i = 0
        while i < this.cap {
            if Memory.load(this.data + i * 32, 0) != -1 {
                out.add(this.data + i * 32)
            }
            i += 1
        }
        return out
    }

    values(): Vector<V> {
        var out = new Vector<V>()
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

/* ---------------------------------------------------------------- 装箱桥接
 * 反射/编码模块拿到的是对象指针（int）与 16 字节装箱值地址（int）。
 * 只有运行时代码里 int 才会"位直通"给泛型形参（cur_rt），因此桥接函数
 * 必须留在 runtime 包内。 */

/* 按装箱键值插入（kb / vb 指向 16 字节箱：[0]=标签 [8]=载荷） */
export function rt_map_put(mp: int, kb: int, vb: int): void {
    var m = mp as Map<string, string>
    m.set(kb, vb)
}

/* 按键装箱值查找，返回值的装箱地址；没有则返回 0 */
export function rt_map_find(mp: int, kb: int): int {
    var m = mp as Map<string, string>
    var k = m.probe(kb)
    if k < 0 {
        return 0
    }
    return m.data + (k >> 1) * 32 + 16
}
