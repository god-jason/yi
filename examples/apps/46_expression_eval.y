// 46 表达式求值：词法切分 + 递归下降（支持 + - * / 与括号、一元负号）


import "strconv"
import "core"

class Parser2 {
    var toks: Vector<string> = []
    var pos: int = 0
    var failed: bool = false

    tokenize(text: string) {
        this.toks = []
        this.pos = 0
        this.failed = false
        var i = 0
        while i < text.length {
            var c = text.charCodeAt(i)
            var ch = text.substring(i, 1)
            if ch == " " || ch == "\t" {
                i += 1
                continue
            }
            if ch == "+" || ch == "-" || ch == "*" || ch == "/" ||
               ch == "(" || ch == ")" {
                this.toks.push(ch)
                i += 1
                continue
            }
            if c >= '0' && c <= '9' {
                var start = i
                while i < text.length {
                    var d = text.charCodeAt(i)
                    if (d >= '0' && d <= '9') || d == '.' {
                        i += 1
                    } else {
                        break
                    }
                }
                this.toks.push(text.substring(start, i - start))
                continue
            }
            this.failed = true
            return
        }
    }

    peek(): string {
        if this.pos >= this.toks.length {
            return ""
        }
        return this.toks[this.pos]
    }

    next(): string {
        var t = this.peek()
        this.pos += 1
        return t
    }

    same(t: string, s: string): bool {
        return t == s
    }

    parseExpr(): float64 {
        var left = this.parseTerm()
        while this.peek() == "+" || this.peek() == "-" {
            var op = this.next()
            var right = this.parseTerm()
            if op == "+" {
                left = left + right
            } else {
                left = left - right
            }
        }
        return left
    }

    parseTerm(): float64 {
        var left = this.parseUnary()
        while this.peek() == "*" || this.peek() == "/" {
            var op = this.next()
            var right = this.parseUnary()
            if op == "*" {
                left = left * right
            } else {
                if right == 0.0 {
                    this.failed = true
                    return 0.0
                }
                left = left / right
            }
        }
        return left
    }

    parseUnary(): float64 {
        if this.peek() == "-" {
            this.next()
            return 0.0 - this.parseUnary()
        }
        return this.parsePrimary()
    }

    parsePrimary(): float64 {
        var t = this.next()
        if t == "(" {
            var v = this.parseExpr()
            if this.peek() == ")" {
                this.next()
            } else {
                this.failed = true
            }
            return v
        }
        if t.length == 0 {
            this.failed = true
            return 0.0
        }
        return strconv.parse_float(t)
    }

    eval(text: string): float64 {
        this.tokenize(text)
        if this.failed {
            return 0.0
        }
        var v = this.parseExpr()
        if this.pos < this.toks.length {
            this.failed = true
        }
        return v
    }
}

function main() {
    var p = new Parser2()
    var exprs: string[] = ["1+2*3", "(1+2)*3", "10/4", "-3+10", "2*(3+(4-1))",
                                "1/0", "1+", "abc", "((1+2)"]
    for e in exprs {
        var v = p.eval(e)
        if p.failed {
            print(core.str_pad_right(e, 14, " ") + " 解析失败")
        } else {
            print(core.str_pad_right(e, 14, " ") + " = " + (string)v)
        }
    }
}
