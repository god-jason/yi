// ============================================================================
// YI 运行时（YI 语言实现）—— 错误对象类 Error
//
// 对象布局：kind 24（8） msg 32（字符串对象指针） cap 40  data 48  aux 56
//           trace 64（抛出点采集到的调用栈文本）
//
// 异常约定：
//   * throw 只接受 Error 及其派生类；
//   * throw 会在展开前调用 capture() 采集调用栈（返回地址链），
//     捕获后用 e.stack() 取出；
//   * catch (e) 省略类型时 e 的静态类型就是 Error。
// ============================================================================

export class Error {
    var kind: int = 8
    var msg: string = ""
    var cap: int = 0
    var data: int = 0
    var aux: int = 0
    var trace: string = ""

    init(desc: int, text: string) {
        this.aux = desc
        this.msg = text
    }

    message(): string {
        return this.msg
    }

    /* 抛出时由 throw 自动调用：采集调用栈（沿 rbp 链读返回地址）。
     * 只做有界遍历（最多 32 帧、单帧跨度不超过 4MiB），避免读到栈顶后越界。 */
    capture(): void {
        var out = ""
        var fp = rt_mem_frame()
        var n = 0
        /* 跳过采集器自身两帧（capture / throw 调用点） */
        var skip = 0
        while fp != 0 && skip < 2 {
            var nx = rt_mem_load(fp, 0)
            if nx <= fp {
                this.trace = out
                return
            }
            fp = nx
            skip += 1
        }
        while fp != 0 && n < 32 {
            var next = rt_mem_load(fp, 0)
            var ra = rt_mem_load(fp, 8)
            if ra != 0 {
                out = out + "#" + rt_int_to_dec(n) + " " + rt_addr_hex(ra) + "\n"
                n += 1
            }
            if next <= fp {
                this.trace = out
                return
            }
            if next - fp > 4194304 {
                this.trace = out
                return
            }
            fp = next
        }
        this.trace = out
    }

    /* 调用栈文本：每行 "#序号 0x返回地址"，配合 .map 可还原函数名 */
    stack(): string {
        return this.trace
    }

    /* 包装已有消息（无描述符） */
    static of(text: string): Error {
        return new Error(0, text)
    }
}

/* 地址 → "0x…" 文本（小写十六进制） */
export function rt_addr_hex(v: int): string {
    var digits = "0123456789abcdef"
    var s = ""
    var x = v
    while x > 0 {
        var d = x % 16
        s = digits.substring(d, 1) + s
        x = x / 16
    }
    if s.length == 0 {
        s = "0"
    }
    return "0x" + s
}

/* 小整数 → 十进制文本（栈序号用，避免依赖格式化内置） */
export function rt_int_to_dec(v: int): string {
    var s = ""
    var x = v
    if x < 0 {
        x = 0 - x
    }
    if x == 0 {
        return "0"
    }
    while x > 0 {
        var d = x % 10
        s = rt_digit(d) + s
        x = x / 10
    }
    return s
}

export function rt_digit(d: int): string {
    return "0123456789".substring(d, 1)
}
