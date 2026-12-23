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

import "strconv"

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
     * fp 由 codegen 在调用点传入（当前帧指针）；只做有界遍历（最多 32 帧、
     * 单帧跨度不超过 4MiB），避免读到栈顶后越界。 */
    capture(fp: int): void {
        var out = ""
        var cur = fp
        var p: Ptr<int> = (Ptr<int>)cur
        var n = 0
        /* 跳过采集器自身两帧（capture / throw 调用点） */
        var skip = 0
        while cur != 0 && skip < 2 {
            var nx = *p
            if nx <= cur {
                this.trace = out
                return
            }
            cur = nx
            p = (Ptr<int>)cur
            skip += 1
        }
        while cur != 0 && n < 32 {
            var next = *p
            var ra = *(p + 1)
            if ra != 0 {
                out = out + "#" + strconv.itoa(n) + " 0x" + strconv.itoa_base(ra, 16) + "\n"
                n += 1
            }
            if next <= cur {
                this.trace = out
                return
            }
            if next - cur > 4194304 {
                this.trace = out
                return
            }
            cur = next
            p = (Ptr<int>)cur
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

/* 语言规范里的内置错误族（§5.3）：catch 子句可以按这些类型筛选。
 * 都继承 Error 的构造与 message()，kind 字段沿用父类的 8。 */
export class RuntimeError extends Error {
}

export class RangeError extends Error {
}

export class TypeError extends Error {
}

export class AssertionError extends Error {
}

export class IOError extends Error {
}

export class OverflowError extends Error {
}
