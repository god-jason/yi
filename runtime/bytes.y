// ============================================================================
// YI 运行时（YI 语言实现）—— 定长字节块类 Bytes
//
// 对象布局：kind 24（6） len 32  cap 40  data 48
// ============================================================================

class Bytes {
    var kind: int = 6
    var len: int = 0
    var cap: int = 0
    var data: int = 0

    init(n: int) {
        var cnt = n
        if cnt < 0 {
            cnt = 0
        }
        this.len = cnt
        this.cap = cnt
        if cnt > 0 {
            this.data = rt_alloc(cnt)
            var i = 0
            while i < cnt {
                Memory.store8(this.data, i, 0)
                i += 1
            }
        }
    }

    length(): int {
        return this.len
    }

    get(i: int): int {
        if i < 0 || i >= this.len {
            return 0
        }
        return Memory.load8(this.data, i)
    }

    set(i: int, v: int): void {
        if i < 0 || i >= this.len {
            return
        }
        Memory.store8(this.data, i, v - (v / 256) * 256)
    }

    static fromString(s: string): Bytes {
        var n = s.length
        var o = new Bytes(n)
        if n > 0 {
            rt_memcpy(o.data, Memory.load(s, 48), n)
        }
        return o
    }
}
