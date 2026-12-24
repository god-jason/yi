// ============================================================================
// 示例：递归下降表达式求值器（词法 + 语法 + 求值，面向对象）
// 支持 + - * / % 括号 一元负号，整数与浮点。
//   build/yi.exe examples/calc.y -o build/calc.exe
//   build/calc.exe "1 + 2 * (3 - 4)"
// ============================================================================

import "os"
import "strconv"

enum TKind: int {
    NUM = 0
    OP = 1
    END = 2
}

class Tk {
    var kind: TKind = TKind.END
    var text: string = ""
    var value: float64 = 0.0

    init(kind: TKind, text: string, value: float64) {
        this.kind = kind
        this.text = text
        this.value = value
    }
}

class Scanner {
    var src: string = ""
    var pos: int = 0
    var toks: Vector<Tk>

    init(src: string) {
        this.src = src
        this.toks = []
    }

    isDigit(c: int): bool {
        return c >= '0' && c <= '9'
    }

    isSpace(c: int): bool {
        return c == ' ' || c == '\t' || c == '\r' || c == '\n'
    }

    scanAll(): Vector<Tk> {
        while this.pos < this.src.length {
            var c = this.src.charCodeAt(this.pos)
            if this.isSpace(c) {
                this.pos += 1
            } else if this.isDigit(c) || c == '.' {
                this.scanNumber()
            } else {
                this.toks.push(new Tk(TKind.OP, this.src.substring(this.pos, 1), 0.0))
                this.pos += 1
            }
        }
        this.toks.push(new Tk(TKind.END, "", 0.0))
        return this.toks
    }

    scanNumber() {
        var start = this.pos
        var dot = false
        while this.pos < this.src.length {
            var c = this.src.charCodeAt(this.pos)
            if this.isDigit(c) {
                this.pos += 1
            } else if c == '.' && !dot {
                dot = true
                this.pos += 1
            } else {
                break
            }
        }
        var text = this.src.substring(start, this.pos - start)
        this.toks.push(new Tk(TKind.NUM, text, strconv.parse_float(text)))
    }
}

// 语法分析 + 立即求值
class Parser {
    var toks: Vector<Tk>
    var i: int = 0
    var error: string = ""

    init(toks: Vector<Tk>) {
        this.toks = toks
    }

    cur(): Tk {
        return this.toks[this.i]
    }

    take(): Tk {
        var t = this.toks[this.i]
        this.i += 1
        return t
    }

    expr(): float64 {
        var left = this.term()
        while this.error.length == 0 && this.cur().kind == TKind.OP {
            var op = this.cur().text
            if op != "+" && op != "-" {
                break
            }
            this.take()
            var right = this.term()
            if op == "+" {
                left = left + right
            } else {
                left = left - right
            }
        }
        return left
    }

    term(): float64 {
        var left = this.unary()
        while this.error.length == 0 && this.cur().kind == TKind.OP {
            var op = this.cur().text
            if op != "*" && op != "/" && op != "%" {
                break
            }
            this.take()
            var right = this.unary()
            if op == "*" {
                left = left * right
            } else if op == "/" {
                if right == 0.0 {
                    this.error = "除数为 0"
                    return 0.0
                }
                left = left / right
            } else {
                left = left % right
            }
        }
        return left
    }

    unary(): float64 {
        if this.cur().kind == TKind.OP && this.cur().text == "-" {
            this.take()
            return -this.unary()
        }
        return this.primary()
    }

    primary(): float64 {
        var t = this.take()
        if t.kind == TKind.NUM {
            return t.value
        }
        if t.kind == TKind.OP && t.text == "(" {
            var v = this.expr()
            var close = this.take()
            if !(close.kind == TKind.OP && close.text == ")") {
                this.error = "缺少 ')'"
            }
            return v
        }
        this.error = "意外的记号 '" + t.text + "'"
        return 0.0
    }

    evaluateAll(): float64 {
        var v = this.expr()
        if this.error.length == 0 {
            var t = this.cur()
            if t.kind != TKind.END {
                this.error = "多余的记号 '" + t.text + "'"
            }
        }
        return v
    }
}

function evaluate(text: string): float64 {
    var sc = new Scanner(text)
    var ps = new Parser(sc.scanAll())
    var v = ps.evaluateAll()
    if ps.error.length > 0 {
        print("错误: " + ps.error)
        return 0.0
    }
    return v
}

function main() {
    var args = os.argc()
    if args > 1 {
        var text = os.argv(1)
        print(text + " = " + (string)evaluate(text))
        return
    }
    var samples: Vector<string> = ["1 + 2 * 3", "(1 + 2) * 3", "-4 + 10 % 3", "2 * (3 + 4) - 5 / 2"]
    for s in samples {
        print(s + " = " + (string)evaluate(s))
    }
}
