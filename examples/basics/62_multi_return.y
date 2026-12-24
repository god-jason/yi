// ============================================================================
// 62 多返回值：`: (T1, T2)` 声明 + `return a, b` + `var a, b = f()` 绑定
//
// 实现方式：调用方提供一块隐藏的返回缓冲（每槽 8 字节），被调方逐值写入，
// 调用点再按槽取到各个局部变量；引用值的计数在 return 时转移给调用方。
// ============================================================================

/* 两数相除：同时返回商与余数 */
function divmod(a: int, b: int): (int, int) {
    return a / b, a % b
}

/* 混合类型：字符串 + 整数 */
function tag_and_len(text: string): (string, int) {
    return text + "!", text.length
}

/* 三个返回值 */
function min_max_sum(values: Vector<int>): (int, int, int) {
    var low = values[0]
    var high = values[0]
    var sum = 0
    for v in values {
        if v < low {
            low = v
        }
        if v > high {
            high = v
        }
        sum += v
    }
    return low, high, sum
}

/* 两个返回值；`_` 用来丢弃不用的那个 */
function first_of(a: int, b: int): (int, int) {
    return a, b
}

function main() {
    var q, r = divmod(17, 5)
    print("divmod " + (string)q + " " + (string)r)

    var text, len = tag_and_len("hi")
    print(text + " " + (string)len)

    var values = [4, 9, 2, 7]
    var low, high, sum = min_max_sum(values)
    print("min " + (string)low + " max " + (string)high + " sum " + (string)sum)

    /* `_` 丢弃第 1 个返回值 */
    var _, second = first_of(3, 8)
    print("second " + (string)second)
}
