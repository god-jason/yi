// 35 逆波兰表达式计算器：栈 + 词法切分 + 双精度运算


import "strconv"

class EvalError {
    var message: string = ""

    init(message: string) {
        this.message = message
    }
}

class Rpn {
    var stack: Vector<float> = []

    push(v: float): void {
        this.stack.add(v)
    }

    pop(): float {
        if this.stack.length == 0 {
            return 0.0
        }
        var v = this.stack[this.stack.length - 1]
        this.stack.remove(this.stack.length - 1)
        return v
    }

    /* 返回 0 表示成功，非 0 表示错误码 */
    eval(expr: string): int {
        this.stack = []
        for tok in expr.split(" ") {
            if tok.length == 0 {
                continue
            }
            var c = tok.charCodeAt(0)
            var isNum = (c >= '0' && c <= '9') || (c == '-' && tok.length > 1)
            if isNum {
                this.push(strconv.parse_float(tok))
                continue
            }
            if tok == "+" || tok == "-" || tok == "*" || tok == "/" {
                if this.stack.length < 2 {
                    return 2
                }
                var b = this.pop()
                var a = this.pop()
                if tok == "+" {
                    this.push(a + b)
                } else if tok == "-" {
                    this.push(a - b)
                } else if tok == "*" {
                    this.push(a * b)
                } else {
                    if b == 0.0 {
                        return 3
                    }
                    this.push(a / b)
                }
            } else {
                return 1
            }
        }
        if this.stack.length != 1 {
            return 4
        }
        return 0
    }

    value(): float {
        return this.pop()
    }
}

function describe(code: int): string {
    var text = ""
    switch code {
        case 0:
            text = "成功"
        case 1:
            text = "未知记号"
        case 2:
            text = "操作数不足"
        case 3:
            text = "除零"
        case 4:
            text = "表达式不完整"
        default:
            text = "错误 " + (string)code
    }
    return text
}

function evalPrint(calc: Rpn, expr: string): void {
    var code = calc.eval(expr)
    if code == 0 {
        print(expr + " = " + (string)calc.value())
    } else {
        print(expr + " -> " + describe(code))
    }
}

function main(): void {
    var calc = new Rpn()
    evalPrint(calc, "3 4 +")
    evalPrint(calc, "5 1 2 + 4 * + 3 -")
    evalPrint(calc, "2 3 4 * +")
    evalPrint(calc, "10 4 -")
    evalPrint(calc, "7 0 /")
    evalPrint(calc, "1 +")
    evalPrint(calc, "1 2")
    evalPrint(calc, "1 2 %")
    evalPrint(calc, "1.5 2.5 +")
}
