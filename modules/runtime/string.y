// ============================================================================
// YI 运行时（YI 语言实现）—— 字符串类 String
//
// 基础类型 string 的对象模型：字符串字面量、拼接与格式化结果在运行期都是
// String 的实例（对象头 [0] 指向 String 的类型描述符）。String 隐式继承
// Object，布局与对象头约定一致：
//   kind 24（1=String） len 32  cap 40  data 48  aux 56  aux2 64
//   aux 由数字格式化回填"原始缓冲起点"，rt_destroy 据此归还整块。
//
// 本类同时承担字符串的全部运行时实现（原先 rt_string_* 自由函数已删除）：
//   * 实例方法：length/isEmpty/charCodeAt/charAt/substring/indexOf/contains/
//     startsWith/endsWith/compareTo/equals/concat/trim/toUpperCase/toLowerCase/
//     replace/split/toInt/toFloat/toString/repeat
//   * 静态构造：alloc/fromCString/fromCStringN/fromBool/fromInt/fromFloat
// 编译器对 length / charCodeAt 保留内联快路径，其余调用直接走类方法。
// ============================================================================

export class String {
    var kind: int = 1
    var len: int = 0
    var cap: int = 0
    var data: int = 0
    var aux: int = 0
    var aux2: int = 0

    /* ---------------------------------------------------------------- 构造 */

    /* 新建指定长度（内容未初始化，末尾补 0） */
    static function alloc(n: int): String {
        var o = new String()
        o.kind = 1
        o.len = n
        o.data = rt_alloc(n + 1)
        rt_mem_store8(o.data, n, 0)
        /* 对象头 flags 标记"字符串"：rt_destroy 据此归还 data 缓冲 */
        rt_mem_store(o, 16, 1)
        return o
    }

    /* 由 p 起的前 n 个字节构造（C 缓冲 → 字符串对象） */
    static function fromCStringN(p: int, n: int): String {
        var o = String.alloc(n)
        if n > 0 {
            memcpy(o.data, p, n)
        }
        return o
    }

    /* 由 0 结尾的 C 字符串构造 */
    static function fromCString(p: int): String {
        return String.fromCStringN(p, strlen(p))
    }

    /* C 字符串指针（内部数据以 0 结尾；转发 C 接口时用） */
    cstr(): int {
        return rt_mem_load(this, 48)
    }

    static function fromBool(b: bool): String {
        if b {
            return "true"
        }
        return "false"
    }

    /* 十进制整数格式化（不依赖 printf）：一次分配，数字从缓冲区尾部向前写，
     * 最后把数据指针前移到位；aux 记原始块起点供销毁时归还。 */
    static function fromInt(v: int): String {
        var cap = 24
        var o = String.alloc(cap)
        var d = o.data
        var neg = false
        var x = v
        if x < 0 {
            neg = true
            x = 0 - x
        }
        var pos = cap
        if x == 0 {
            pos -= 1
            rt_mem_store8(d, pos, 48)
        } else {
            while x > 0 {
                pos -= 1
                rt_mem_store8(d, pos, 48 + (x - (x / 10) * 10))
                x = x / 10
            }
            if neg {
                pos -= 1
                rt_mem_store8(d, pos, 45)
            }
        }
        o.len = cap - pos
        o.data = d + pos
        o.aux = d
        return o
    }

    /* 浮点格式化收尾：复制出字符串后归还临时缓冲区 */
    static function f64Finish(buf: int, dig: int, n: int): String {
        var s = String.fromCStringN(buf, n)
        if dig != 0 {
            rt_free(dig)
        }
        rt_free(buf)
        return s
    }

    /* 浮点格式化：自实现 %g 风格（6 位有效数字，去掉尾随 0） */
    static function fromFloat(v: float): String {
        var buf = rt_alloc(64)
        var o = 0
        var x = v
        var neg = 0
        if x != x {
            return "nan"
        }
        if x < 0.0 {
            neg = 1
            x = 0.0 - x
        }
        if x > 1.0e308 {
            if neg == 1 {
                return "-inf"
            }
            return "inf"
        }
        if neg == 1 {
            rt_mem_store8(buf, o, 45)
            o += 1
        }
        if x == 0.0 {
            rt_mem_store8(buf, o, 48)
            o += 1
            return String.f64Finish(buf, 0, o)
        }
        /* 数量级：x = t * 10^k，t ∈ [1,10) */
        var k = 0
        var t = x
        while t >= 10.0 {
            t = t / 10.0
            k += 1
        }
        while t < 1.0 {
            t = t * 10.0
            k -= 1
        }
        /* 6 位有效数字（末位四舍五入） */
        var n = (int)(t * 100000.0 + 0.5)
        if n >= 1000000 {
            n = 100000
            k += 1
            t = t / 10.0
        }
        var dig = rt_alloc(8)
        var q = n
        var i = 5
        while i >= 0 {
            var d = q - (q / 10) * 10
            rt_mem_store8(dig, i, 48 + d)
            q = q / 10
            i -= 1
        }
        if k >= 6 || k < -4 {
            /* 科学计数法：d[.ffff]e±XX */
            rt_mem_store8(buf, o, rt_mem_load8(dig, 0))
            o += 1
            var last = 5
            while last > 0 {
                if rt_mem_load8(dig, last) != 48 {
                    break
                }
                last -= 1
            }
            if last > 0 {
                rt_mem_store8(buf, o, 46)
                o += 1
                i = 1
                while i <= last {
                    rt_mem_store8(buf, o, rt_mem_load8(dig, i))
                    o += 1
                    i += 1
                }
            }
            rt_mem_store8(buf, o, 101)
            o += 1
            if k < 0 {
                rt_mem_store8(buf, o, 45)
                o += 1
                k = 0 - k
            } else {
                rt_mem_store8(buf, o, 43)
                o += 1
            }
            var e2 = k
            if e2 < 10 {
                rt_mem_store8(buf, o, 48)
                o += 1
            }
            o = rt_put_num(buf, o, e2, 2)
            return String.f64Finish(buf, dig, o)
        }
        if k >= 0 {
            /* 定点：整数部分 k+1 位，其余为小数 */
            i = 0
            while i <= k {
                rt_mem_store8(buf, o, rt_mem_load8(dig, i))
                o += 1
                i += 1
            }
            var lastf = 5
            while lastf > k {
                if rt_mem_load8(dig, lastf) != 48 {
                    break
                }
                lastf -= 1
            }
            if lastf > k {
                rt_mem_store8(buf, o, 46)
                o += 1
                i = k + 1
                while i <= lastf {
                    rt_mem_store8(buf, o, rt_mem_load8(dig, i))
                    o += 1
                    i += 1
                }
            }
            return String.f64Finish(buf, dig, o)
        }
        /* 0.00ddd */
        rt_mem_store8(buf, o, 48)
        o += 1
        rt_mem_store8(buf, o, 46)
        o += 1
        var z = 0 - k - 1
        while z > 0 {
            rt_mem_store8(buf, o, 48)
            o += 1
            z -= 1
        }
        var lastz = 5
        while lastz > 0 {
            if rt_mem_load8(dig, lastz) != 48 {
                break
            }
            lastz -= 1
        }
        i = 0
        while i <= lastz {
            rt_mem_store8(buf, o, rt_mem_load8(dig, i))
            o += 1
            i += 1
        }
        return String.f64Finish(buf, dig, o)
    }

    /* ---------------------------------------------------------------- 长度 */

    /* 字节长度（UTF-8 文本的字节数） */
    length(): int {
        return this.len
    }

    isEmpty(): bool {
        return this.len == 0
    }

    /* 第 i 个字节的值（越界 -1） */
    charCodeAt(i: int): int {
        if i < 0 || i >= this.len {
            return -1
        }
        return rt_mem_load8(this.data, i)
    }

    /* 第 i 个字节构成的单字节子串（越界空串） */
    charAt(i: int): string {
        if i < 0 || i >= this.len {
            return ""
        }
        return this.substring(i, 1)
    }

    /* 从 start 起取 len 个字节（越界裁剪；第二参是长度不是结束下标） */
    substring(start: int, len: int): string {
        var st = start
        if st < 0 {
            st = 0
        }
        if st > this.len {
            st = this.len
        }
        var ln = len
        if ln < 0 || st + ln > this.len {
            ln = this.len - st
        }
        var o = String.alloc(ln)
        if ln > 0 {
            memcpy(o.data, this.data + st, ln)
        }
        return o
    }

    /* ---------------------------------------------------------------- 查找 */

    indexOf(sub: string): int {
        var m = 0
        if sub != nil {
            m = sub.length
        }
        if m == 0 {
            return 0
        }
        if m > this.len {
            return -1
        }
        var i = 0
        while i + m <= this.len {
            var k = 0
            var ok = true
            while k < m {
                if this.charCodeAt(i + k) != sub.charCodeAt(k) {
                    ok = false
                    break
                }
                k += 1
            }
            if ok {
                return i
            }
            i += 1
        }
        return -1
    }

    contains(sub: string): bool {
        return this.indexOf(sub) >= 0
    }

    startsWith(pre: string): bool {
        var m = 0
        if pre != nil {
            m = pre.length
        }
        if m > this.len {
            return false
        }
        var i = 0
        while i < m {
            if this.charCodeAt(i) != pre.charCodeAt(i) {
                return false
            }
            i += 1
        }
        return true
    }

    endsWith(suf: string): bool {
        var m = 0
        if suf != nil {
            m = suf.length
        }
        if m > this.len {
            return false
        }
        var off = this.len - m
        var i = 0
        while i < m {
            if this.charCodeAt(off + i) != suf.charCodeAt(i) {
                return false
            }
            i += 1
        }
        return true
    }

    /* 字典序比较：小于返回 -1，相等 0，大于 1 */
    compareTo(other: string): int {
        var m = 0
        if other != nil {
            m = other.length
        }
        var n = this.len
        if m < n {
            n = m
        }
        var i = 0
        while i < n {
            var ca = this.charCodeAt(i)
            var cb = other.charCodeAt(i)
            if ca < cb {
                return -1
            }
            if ca > cb {
                return 1
            }
            i += 1
        }
        if this.len < m {
            return -1
        }
        if this.len > m {
            return 1
        }
        return 0
    }

    /* 内容相等（nil 与空串不相等，与旧运行时一致） */
    equals(other: string): bool {
        if this == nil {
            if other == nil {
                return true
            }
            return false
        }
        if other == nil {
            return false
        }
        var m = other.length
        if m != this.len {
            return false
        }
        var i = 0
        while i < this.len {
            if this.charCodeAt(i) != other.charCodeAt(i) {
                return false
            }
            i += 1
        }
        return true
    }

    /* ---------------------------------------------------------------- 拼接 */

    concat(other: string): string {
        var lb = 0
        if other != nil {
            lb = other.length
        }
        var o = String.alloc(this.len + lb)
        var d = o.data
        if this.len > 0 {
            memcpy(d, this.data, this.len)
        }
        if lb > 0 {
            memcpy(d + this.len, other.data, lb)
        }
        return o
    }

    /* ---------------------------------------------------------------- 变换 */

    trim(): string {
        var a = 0
        while a < this.len {
            var c = this.charCodeAt(a)
            if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
                break
            }
            a += 1
        }
        var b = this.len
        while b > a {
            var c2 = this.charCodeAt(b - 1)
            if c2 != ' ' && c2 != '\t' && c2 != '\n' && c2 != '\r' {
                break
            }
            b -= 1
        }
        return this.substring(a, b - a)
    }

    toUpperCase(): string {
        var o = String.alloc(this.len)
        var i = 0
        while i < this.len {
            var c = this.charCodeAt(i)
            if c >= 'a' && c <= 'z' {
                c = c - 32
            }
            rt_mem_store8(o.data, i, c)
            i += 1
        }
        return o
    }

    toLowerCase(): string {
        var o = String.alloc(this.len)
        var i = 0
        while i < this.len {
            var c = this.charCodeAt(i)
            if c >= 'A' && c <= 'Z' {
                c = c + 32
            }
            rt_mem_store8(o.data, i, c)
            i += 1
        }
        return o
    }

    replace(from: string, to: string): string {
        var m = 0
        if from != nil {
            m = from.length
        }
        if m == 0 {
            return this
        }
        var acc = ""
        var i = 0
        var last = 0
        while i + m <= this.len {
            var k = 0
            var hit = true
            while k < m {
                if this.charCodeAt(i + k) != from.charCodeAt(k) {
                    hit = false
                    break
                }
                k += 1
            }
            if hit {
                acc = acc.concat(this.substring(last, i - last))
                acc = acc.concat(to)
                i += m
                last = i
            } else {
                i += 1
            }
        }
        acc = acc.concat(this.substring(last, this.len - last))
        return acc
    }

    split(sep: string): Vector<string> {
        var out: Vector<string> = []
        var m = 0
        if sep != nil {
            m = sep.length
        }
        if m == 0 {
            out.add(str_box(this))
            return out
        }
        var i = 0
        var last = 0
        while i + m <= this.len {
            var k = 0
            var hit = true
            while k < m {
                if this.charCodeAt(i + k) != sep.charCodeAt(k) {
                    hit = false
                    break
                }
                k += 1
            }
            if hit {
                out.add(str_box(this.substring(last, i - last)))
                i += m
                last = i
            } else {
                i += 1
            }
        }
        out.add(str_box(this.substring(last, this.len - last)))
        return out
    }

    /* ---------------------------------------------------------------- 解析 */

    toInt(): int {
        var i = 0
        while i < this.len {
            var c = this.charCodeAt(i)
            if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
                i += 1
            } else {
                break
            }
        }
        var neg = false
        var c0 = this.charCodeAt(i)
        if c0 == '-' {
            neg = true
            i += 1
        } else if c0 == '+' {
            i += 1
        }
        var r = 0
        while i < this.len {
            var c2 = this.charCodeAt(i)
            if c2 < '0' || c2 > '9' {
                break
            }
            r = r * 10 + (c2 - 48)
            i += 1
        }
        if neg {
            return 0 - r
        }
        return r
    }

    toFloat(): float {
        var i = 0
        while i < this.len {
            var c = this.charCodeAt(i)
            if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
                i += 1
            } else {
                break
            }
        }
        var neg = false
        if this.charCodeAt(i) == '-' {
            neg = true
            i += 1
        } else if this.charCodeAt(i) == '+' {
            i += 1
        }
        var v = 0.0
        var digits = 0
        while i < this.len {
            var c2 = this.charCodeAt(i)
            if c2 < '0' || c2 > '9' {
                break
            }
            v = v * 10.0 + (float)(c2 - 48)
            digits += 1
            i += 1
        }
        if this.charCodeAt(i) == '.' {
            i += 1
            var scale = 0.1
            while i < this.len {
                var c3 = this.charCodeAt(i)
                if c3 < '0' || c3 > '9' {
                    break
                }
                v = v + (float)(c3 - 48) * scale
                scale = scale * 0.1
                digits += 1
                i += 1
            }
        }
        var e = this.charCodeAt(i)
        if digits > 0 && (e == 'e' || e == 'E') {
            i += 1
            var eneg = false
            if this.charCodeAt(i) == '-' {
                eneg = true
                i += 1
            } else if this.charCodeAt(i) == '+' {
                i += 1
            }
            var ev = 0
            while i < this.len {
                var c4 = this.charCodeAt(i)
                if c4 < '0' || c4 > '9' {
                    break
                }
                if ev < 1000 {
                    ev = ev * 10 + (c4 - 48)
                }
                i += 1
            }
            while ev > 0 {
                if eneg {
                    v = v / 10.0
                } else {
                    v = v * 10.0
                }
                ev -= 1
            }
        }
        if neg {
            if v == 0.0 {
                /* 负零：0.0 - 0.0 仍是 +0.0，用除以 -1 取得 -0.0 */
                return 0.0 / (0.0 - 1.0)
            }
            return 0.0 - v
        }
        return v
    }

    /* ---------------------------------------------------------------- 其它 */

    toString(): string {
        return this
    }

    /* 重复 n 次（n <= 0 得到空串） */
    repeat(n: int): string {
        if n <= 0 {
            return ""
        }
        var total = this.len * n
        var o = String.alloc(total)
        var dst = o.data
        var i = 0
        while i < n {
            if this.len > 0 {
                memcpy(dst + i * this.len, this.data, this.len)
            }
            i += 1
        }
        return o
    }
}

/* 把一个字符串引用打包成 16 字节装箱值（{tag=Ref, payload}），
 * 供 split() 之类的接口返回 Vector<any> 元素时使用。 */
function str_box(s: int): int {
    var b = rt_alloc(16)
    rt_mem_store(b, 0, RtTag.Ref)
    rt_mem_store(b, 8, rt_mem_ptr(s))
    return b
}
