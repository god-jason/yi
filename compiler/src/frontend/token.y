// ============================================================================
// compiler / frontend —— 词法单元与关键字表
//
// Token 设计取舍：
//   * 只保存"类别 + 文本 + 位置 + 已解析的字面量值"，不保存指向源文件的指针，
//     这样词法阶段结束后源文件对象可以被释放（降低峰值内存）。
//   * 标识符与关键字文本来自 StringPool：同一个名字在整份源码里共享一个字符串
//     对象，重复率越高省得越多；比较时也可以直接比 id（后续可切换）。
//   * 字符字面量单独成类（TtCharacter），值放在 intValue 里；这样表达式解析
//     不必再区分"这是数字还是字符"。
//
// 关键字表：
//   deinit / get / set / implements 不在关键字表里 —— 它们是"上下文标识符"，
//   由语法分析按位置识别。这样用户可以继续把这些词当作普通变量名（兼容既有代码）。
// ============================================================================

enum TokenTag: int {
    TtEof = 0,
    TtIdentifier = 1,
    TtInteger = 2,
    TtFloat = 3,
    TtString = 4,
    TtCharacter = 5,
    TtKeyword = 6,
    TtOperator = 7
}

class Token {
    var tag: int = TokenTag.TtEof
    var text: string = ""
    var line: int = 1
    var column: int = 1
    var offset: int = 0
    var length: int = 0
    /* 整数字面量 / 字符字面量的值 */
    var intValue: int = 0
    /* 浮点字面量的值 */
    var floatValue: float = 0.0

    init(tag: int, text: string, line: int, column: int, offset: int) {
        this.tag = tag
        this.text = text
        this.line = line
        this.column = column
        this.offset = offset
        this.length = text.length
        this.intValue = 0
        this.floatValue = 0.0
    }

    /* 关键字判断（只有 TtKeyword 才可能为真） */
    isKeyword(word: string): bool {
        return this.tag == TokenTag.TtKeyword && this.text == word
    }

    /* 运算符 / 标点判断（只有 TtOperator 才可能为真） */
    isOperator(op: string): bool {
        return this.tag == TokenTag.TtOperator && this.text == op
    }

    isIdentifier(name: string): bool {
        return this.tag == TokenTag.TtIdentifier && this.text == name
    }

    isEof(): bool {
        return this.tag == TokenTag.TtEof
    }

    describe(): string {
        if this.tag == TokenTag.TtEof {
            return "<文件结尾>"
        }
        if this.tag == TokenTag.TtString {
            return "字符串 \"" + this.text + "\""
        }
        if this.tag == TokenTag.TtCharacter {
            return "字符 '" + this.text + "'"
        }
        return "'" + this.text + "'"
    }
}

/* 关键字判定：与既有编译器的关键字集合保持一致。
 * 用 if 链而不是 Map：默认 -O2 下字符串字面量比较很短，且不引入全局可变状态；
 * 若后续前端成为瓶颈，可改为"首字符 switch + 长度"的两级分派。 */
class KeywordTable {
    static isKeyword(word: string): bool {
        if word == "var" {
            return true
        }
        if word == "let" {
            return true
        }
        if word == "const" {
            return true
        }
        if word == "function" {
            return true
        }
        if word == "return" {
            return true
        }
        if word == "alias" {
            return true
        }
        if word == "extern" {
            return true
        }
        if word == "if" {
            return true
        }
        if word == "else" {
            return true
        }
        if word == "switch" {
            return true
        }
        if word == "case" {
            return true
        }
        if word == "default" {
            return true
        }
        if word == "for" {
            return true
        }
        if word == "while" {
            return true
        }
        if word == "break" {
            return true
        }
        if word == "continue" {
            return true
        }
        if word == "in" {
            return true
        }
        if word == "class" {
            return true
        }
        if word == "extends" {
            return true
        }
        if word == "interface" {
            return true
        }
        if word == "this" {
            return true
        }
        if word == "super" {
            return true
        }
        if word == "new" {
            return true
        }
        if word == "public" {
            return true
        }
        if word == "private" {
            return true
        }
        if word == "protected" {
            return true
        }
        if word == "static" {
            return true
        }
        if word == "override" {
            return true
        }
        if word == "weak" {
            return true
        }
        if word == "struct" {
            return true
        }
        if word == "enum" {
            return true
        }
        if word == "async" {
            return true
        }
        if word == "inline" {
            return true
        }
        if word == "await" {
            return true
        }
        if word == "try" {
            return true
        }
        if word == "catch" {
            return true
        }
        if word == "finally" {
            return true
        }
        if word == "throw" {
            return true
        }
        if word == "defer" {
            return true
        }
        if word == "using" {
            return true
        }
        if word == "import" {
            return true
        }
        if word == "export" {
            return true
        }
        if word == "is" {
            return true
        }
        if word == "as" {
            return true
        }
        if word == "unsafe" {
            return true
        }
        if word == "where" {
            return true
        }
        if word == "test" {
            return true
        }
        if word == "true" {
            return true
        }
        if word == "false" {
            return true
        }
        if word == "nil" {
            return true
        }
        if word == "void" {
            return true
        }
        return false
    }
}

/* 解析整数字面量：支持十进制、0x/0X 十六进制、0b/0B 二进制。
 * 溢出时按 64 位补码自然回绕（与运行时整数语义一致）。
 * 遇到非法字符就停止（词法阶段已把整个数字串吞进来，这里做宽松解析）。 */
function parse_integer_literal(text: string): int {
    if text == nil || text.length == 0 {
        return 0
    }
    var base = 10
    var start = 0
    if text.length > 1 && text.charCodeAt(0) == '0' {
        var marker = text.charCodeAt(1)
        if marker == 'x' || marker == 'X' {
            base = 16
            start = 2
        } else if marker == 'b' || marker == 'B' {
            base = 2
            start = 2
        }
    }
    var value = 0
    var index = start
    while index < text.length {
        var code = text.charCodeAt(index)
        var digit = -1
        if code >= '0' && code <= '9' {
            digit = code - '0'
        } else if code >= 'a' && code <= 'f' {
            digit = code - 'a' + 10
        } else if code >= 'A' && code <= 'F' {
            digit = code - 'A' + 10
        }
        if digit < 0 || digit >= base {
            break
        }
        value = value * base + digit
        index += 1
    }
    return value
}
