// ============================================================================
// YI 基础库（runtime）—— 哈希映射类 Map<K, V>
//
// 容器已并入 runtime：编译任何程序都会自动并入，不需要 import。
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

    /* 文本形式：{k: v, ...}（与打印一致） */
    toString(): string {
        return rt_obj_text((int)this)
    }

    isEmpty(): bool {
        return this.len == 0
    }

    /* 装箱值哈希：字符串 FNV-1a，其余按载荷混合 */
    /* 装箱值哈希：与其它容器共用同一份实现（见 common.y） */
    hashBox(b: K): int {
        return rt_coll_hash_box(b)
    }

    /* 装箱值相等：与其它容器共用同一份实现（见 common.y） */
    sameBox(a: int, b: int): bool {
        return rt_coll_same_box(a, b)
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
            var tag = *((Ptr<int>)((int)e + 0))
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
        var kt = *((Ptr<int>)((int)kb + 0))
        var kv = *((Ptr<int>)((int)kb + 8))
        var hv = 0
        if kt == 5 {
            if kv != 0 && *((Ptr<int>)((int)kv + 24)) == 1 {
                var hn = *((Ptr<int>)((int)kv + 32))
                var hd = *((Ptr<int>)((int)kv + 48))
                hv = 2166136261
                var hi = 0
                while hi < hn {
                    hv = (hv * 16777619) + *((Ptr<byte>)((int)hd + hi))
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
            var tag = *((Ptr<int>)((int)e + 0))
            if tag == -1 {
                return i * 2
            }
            if tag == kt {
                var ev = *((Ptr<int>)((int)e + 8))
                if ev == kv {
                    return i * 2 + 1
                }
                /* 只有两侧都是字符串对象时才按内容比较：查询键可能是其它
                 * 引用类型（容器/对象），把它们当字符串读会越界取字段。 */
                if kt == 5 && ev != 0 && kv != 0 && *((Ptr<int>)((int)ev + 24)) == 1 &&
                   *((Ptr<int>)((int)kv + 24)) == 1 {
                    var se = rt_mem_as_string(ev)
                    var sk = rt_mem_as_string(kv)
                    if se.equals(sk) {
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
                    coll_box_copy(nd + slot * 32 + 16, e + 16)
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
        if (pr & 1) == 1 {
            var ev = this.data + slot * 32 + 16
            coll_box_copy(ev, v)
            rt_coll_retain_box(ev)
            return
        }
        var e = this.data + slot * 32
        coll_box_copy(e, k)
        coll_box_copy(e + 16, v)
        rt_coll_retain_box(e)
        rt_coll_retain_box(e + 16)
        this.len += 1
    }

    get(k: K): V {
        var pr = this.probe(k)
        if pr < 0 {
            return rt_nil()
        }
        if (pr & 1) == 0 {
            return rt_nil()
        }
        var e = this.data + (pr >> 1) * 32 + 16
        /* 返回的是借用箱：补 retain，让调用方按"调用返回值自带计数"接管 */
        rt_coll_retain_box(e)
        return e
    }

    has(k: K): bool {
        var pr = this.probe(k)
        if pr < 0 {
            return false
        }
        return (pr & 1) == 1
    }

    delete(k: K): void {
        var pr = this.probe(k)
        if pr < 0 {
            return
        }
        if (pr & 1) == 0 {
            return
        }
        var e2 = this.data + (pr >> 1) * 32
        *((Ptr<int>)((int)e2 + 0)) = -1
        this.len -= 1
    }

    clear(): void {
        /* 只清空槽位，不释放元素：借出去的键/值可能仍被调用方持有 */
        var i = 0
        while i < this.cap {
            *((Ptr<int>)((int)this.data + (i * 32))) = -1
            i += 1
        }
        this.len = 0
    }

    /* 清空并**释放**键/值引用（ARC 用完就释放）。
     * 与 clear() 的区别：clear() 只把槽位标记为空，键和值仍各占一个引用计数；
     * releaseAll() 逐个 release 后再标记为空。
     * 调用方必须保证：此后不再使用从本容器借出的键/值引用。 */
    releaseAll(): void {
        var i = 0
        while i < this.cap {
            var e = this.data + i * 32
            if *((Ptr<int>)((int)e + 0)) != -1 {
                rt_coll_release_box(e)
                rt_coll_release_box(e + 16)
                *((Ptr<int>)((int)e + 0)) = -1
            }
            i += 1
        }
        this.len = 0
    }

    keys(): Vector<K> {
        var out = new Vector<K>()
        var i = 0
        while i < this.cap {
            if *((Ptr<int>)((int)(this.data + i * 32) + 0)) != -1 {
                rt_vec_add_box((int)out, this.data + i * 32)
            }
            i += 1
        }
        return out
    }

    values(): Vector<V> {
        var out = new Vector<V>()
        var i = 0
        while i < this.cap {
            if *((Ptr<int>)((int)(this.data + i * 32) + 0)) != -1 {
                rt_vec_add_box((int)out, this.data + i * 32 + 16)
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
export function coll_map_put(mp: int, kb: int, vb: int): void {
    rt_map_set_box(mp, kb, vb)
}

/* 按键装箱值查找，返回值的装箱地址；没有则返回 0 */
export function coll_map_find(mp: int, kb: int): int {
    var m = mp as Map<string, string>
    var k = m.probe(kb)
    if k < 0 {
        return 0
    }
    return m.data + (k >> 1) * 32 + 16
}
