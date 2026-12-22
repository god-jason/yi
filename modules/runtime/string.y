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
//     replace/split/toString/repeat
//   * 静态构造：alloc/fromCString/fromCStringN
//   * 数值/布尔与文本互转在 strconv 包（itoa/atoi/parse_float/format_float_g/bool_text）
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
        *((Ptr<byte>)((int)o.data + n)) = 0
        /* 对象头 flags 标记"字符串"：rt_destroy 据此归还 data 缓冲 */
        *((Ptr<int>)((int)o + 16)) = 1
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
        return *((Ptr<int>)((int)this + 48))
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
        return *((Ptr<byte>)((int)this.data + i))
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
            *((Ptr<byte>)((int)o.data + i)) = c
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
            *((Ptr<byte>)((int)o.data + i)) = c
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
            vec_add_str(out, this)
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
                vec_add_str(out, this.substring(last, i - last))
                i += m
                last = i
            } else {
                i += 1
            }
        }
        vec_add_str(out, this.substring(last, this.len - last))
        return out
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

/* 把字符串直接写进 Vector<string>。
 * 容器的 add 只认"16 字节装箱值地址"（运行时代码里泛型实参是位直通，不会自动装箱），
 * 所以这里临时建一个箱：add 内部会对载荷 retain，箱本身用完立即归还。 */
function vec_add_str(out: Vector<string>, s: string): void {
    var b = rt_alloc(16)
    *((Ptr<int>)((int)b + 0)) = reflect.Tag.Ref
    *((Ptr<int>)((int)b + 8)) = ((int)s)
    out.add(b)
    rt_free(b)
}
