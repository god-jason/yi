// ============================================================================
// compiler / frontend —— 词法分析器
//
// 输入：SourceFile（完整源码文本）
// 输出：Vector<Token>（以 EOF 结尾）
//
// 词法规则（与原编译器保持一致，保证既有代码可直接编译）：
//   * 空白：空格 / 制表 / 回车 / 换行；换行不产生 token
//   * 注释：// 行注释、/* ... *\/ 块注释（不嵌套）
//   * 标识符：[A-Za-z_][A-Za-z0-9_]*
//   * 关键字：见 KeywordTable
//   * 数字：十进制 / 0x 十六进制 / 0b 二进制；带小数点且不是 ".." 的视为浮点
//   * 字符串："..."，支持 \n \r \t \\ \" \' 与 \0
//   * 字符：'a' / '\n' / '\\' / '\''，产出 ASCII 码
//   * 运算符：按 3 字符 → 2 字符 → 1 字符做最长匹配
//
// 位置：line / column 从 1 开始，column 按字节计（与诊断格式一致）。
// 内存：标识符与关键字文本走 StringPool 驻留；字符串字面量用 Buffer 增量构造，
//       避免 "out = out + ch" 造成的二次方拷贝。
// ============================================================================

import "strconv"

class Lexer {
    var source: SourceFile = nil
    var text: string = ""
    var position: int = 0
    var line: int = 1
    var column: int = 1
    var bag: DiagnosticSink = nil
    var pool: StringPool = nil
    var tokens: Vector<Token> = []
    var operators3: Vector<string> = []
    var operators2: Vector<string> = []
    var operators1: Vector<string> = []

    init(source: SourceFile, bag: DiagnosticSink, pool: StringPool) {
        this.source = source
        this.text = source.content
        this.position = 0
        this.line = 1
        this.column = 1
        this.bag = bag
        this.pool = pool
        this.tokens = []
        this.operators3 = ["..=", "..."]
        /* 注意：这里刻意不包含 "<<" 与 ">>"。
         * 若词法把它们合成一个 token，Vector<Vector<int>> 这类嵌套泛型的结尾
         * 就会被吞成一个 ">>"，类型解析无法正确闭合。
         * 表达式层的移位移交给 ExprParser 用"相邻两个相同符号"组合处理。 */
        this.operators2 = ["==", "!=", "<=", ">=", "&&", "||", "++", "--",
                           "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=",
                           "=>", "..", "->", "::"]
        this.operators1 = ["+", "-", "*", "/", "%", "=", "<", ">", "!", "&", "|", "^", "~",
                           "?", ":", ";", ",", ".", "(", ")", "[", "]", "{", "}", "@", "#"]
    }

    /* 便捷入口：一次扫描全部并返回 token 列表。 */
    static scan(source: SourceFile, bag: DiagnosticSink, pool: StringPool): Vector<Token> {
        var lexer = new Lexer(source, bag, pool)
        return lexer.scanAll()
    }

    atEnd(): bool {
        return this.position >= this.text.length
    }

    /* 向前看第 offset 个字节；越界返回 -1。 */
    peek(offset: int): int {
        var index = this.position + offset
        if index < 0 || index >= this.text.length {
            return -1
        }
        return this.text.charCodeAt(index)
    }

    /* 前进一个字节，维护行列号。 */
    advance(): int {
        if this.atEnd() {
            return -1
        }
        var code = this.text.charCodeAt(this.position)
        this.position += 1
        if code == '\n' {
            this.line += 1
            this.column = 1
        } else {
            this.column += 1
        }
        return code
    }

    /* 判断当前位置是否以 op 开头（不前进）。 */
    matches(op: string): bool {
        if this.text.length - this.position < op.length {
            return false
        }
        var index = 0
        while index < op.length {
            if this.text.charCodeAt(this.position + index) != op.charCodeAt(index) {
                return false
            }
            index += 1
        }
        return true
    }

    emit(tag: int, token_text: string, at_line: int, at_column: int, at_offset: int): Token {
        var token = new Token(tag, token_text, at_line, at_column, at_offset)
        this.tokens.push(token)
        return token
    }

    /* 消费一个运算符并产出 token。 */
    emitOperator(op: string, at_line: int, at_column: int, at_offset: int) {
        var index = 0
        while index < op.length {
            this.advance()
            index += 1
        }
        this.emit(TokenTag.TtOperator, op, at_line, at_column, at_offset)
    }

    skipLineComment() {
        while !this.atEnd() {
            if this.peek(0) == '\n' {
                return
            }
            this.advance()
        }
    }

    skipBlockComment(at_line: int, at_column: int) {
        /* 跳过开头的 "/*" */
        this.advance()
        this.advance()
        var closed = false
        while !this.atEnd() {
            if this.peek(0) == '*' && this.peek(1) == '/' {
                this.advance()
                this.advance()
                closed = true
                break
            }
            this.advance()
        }
        if !closed {
            this.bag.error(this.source.path, at_line, at_column, "L0003", "未结束的块注释")
        }
    }

    /* 数字：整数或浮点。允许字母（用于 0x 十六进制），与既有编译器一致。
     * 浮点还支持指数部分（e/E 后可选 +/- 再跟数字）：没有这一步时
     * "1.0e-9" 会被切成 "1.0e" 和 "-9"，所有负指数字面量都被静默截断。 */
    scanNumber() {
        var start_line = this.line
        var start_column = this.column
        var start_offset = this.position
        var marker = this.peek(1)
        var is_radix_literal = false
        if this.peek(0) == '0' && (marker == 'x' || marker == 'X' || marker == 'b' || marker == 'B') {
            is_radix_literal = true
            this.advance()
            this.advance()
        }
        var has_dot = false
        var has_exponent = false
        while !this.atEnd() {
            var code = this.peek(0)
            if code == '.' {
                /* ".." 是区间运算符，不能当作小数点 */
                if this.peek(1) == '.' {
                    break
                }
                if has_dot {
                    break
                }
                has_dot = true
                this.advance()
                continue
            }
            /* 指数：只有十进制字面量才有（0x1E 的 E 是数字） */
            if !is_radix_literal && (code == 'e' || code == 'E') {
                var sign_code = this.peek(1)
                var digit_code = sign_code
                if sign_code == '+' || sign_code == '-' {
                    digit_code = this.peek(2)
                }
                if digit_code >= '0' && digit_code <= '9' {
                    this.advance()
                    if sign_code == '+' || sign_code == '-' {
                        this.advance()
                    }
                    has_exponent = true
                    continue
                }
                break
            }
            if (code >= '0' && code <= '9') || (code >= 'a' && code <= 'z') ||
               (code >= 'A' && code <= 'Z') || code == '_' {
                this.advance()
                continue
            }
            break
        }
        var literal = this.source.textBetween(start_offset, this.position)
        if has_dot || has_exponent {
            var token = this.emit(TokenTag.TtFloat, literal, start_line, start_column, start_offset)
            token.floatValue = strconv.parse_float(literal)
        } else {
            var token = this.emit(TokenTag.TtInteger, literal, start_line, start_column, start_offset)
            token.intValue = parse_integer_literal(literal)
        }
    }

    /* 标识符 / 关键字。文本经 StringPool 驻留，重复名字共享同一对象。 */
    scanIdentifier() {
        var start_line = this.line
        var start_column = this.column
        var start_offset = this.position
        while !this.atEnd() {
            var code = this.peek(0)
            var is_word = (code >= 'a' && code <= 'z') || (code >= 'A' && code <= 'Z') ||
                          (code >= '0' && code <= '9') || code == '_'
            if !is_word {
                break
            }
            this.advance()
        }
        var raw = this.source.textBetween(start_offset, this.position)
        var interned = this.pool.intern(raw)
        var word = this.pool.text(interned)
        if KeywordTable.isKeyword(word) {
            this.emit(TokenTag.TtKeyword, word, start_line, start_column, start_offset)
        } else {
            this.emit(TokenTag.TtIdentifier, word, start_line, start_column, start_offset)
        }
    }

    /* 字符串字面量：双引号或反引号；转义按 C 风格。
     * 两条新规则：
     *   * 字面换行不进入字符串值（跨行书写等价于首尾相接，需要换行请写 \n）；
     *   * 紧邻的字符串字面量（中间只允许空白、换行与注释）自动拼成一个 token。 */
    scanString() {
        var start_line = this.line
        var start_column = this.column
        var start_offset = this.position
        var buffer = new Buffer()
        var closed = false
        var continued = true
        while continued {
            var delimiter = this.peek(0)
            this.advance()
            closed = false
            while !this.atEnd() {
                var code = this.peek(0)
                if code == delimiter {
                    this.advance()
                    closed = true
                    break
                }
                if code == '\n' {
                    /* 跨行：换行本身不进入字符串值 */
                    this.advance()
                    continue
                }
                if code == '\\' {
                    this.advance()
                    var escaped = this.advance()
                    if escaped == 'n' {
                        buffer.writeUint8(10)
                    } else if escaped == 'r' {
                        buffer.writeUint8(13)
                    } else if escaped == 't' {
                        buffer.writeUint8(9)
                    } else if escaped == '0' {
                        buffer.writeUint8(0)
                    } else if escaped == '\\' {
                        buffer.writeUint8('\\')
                    } else if escaped == '"' {
                        buffer.writeUint8('"')
                    } else if escaped == '\'' {
                        buffer.writeUint8('\'')
                    } else if escaped > 0 {
                        buffer.writeUint8(escaped)
                    }
                    continue
                }
                buffer.writeUint8(code)
                this.advance()
            }
            if !closed {
                this.bag.error(this.source.path, start_line, start_column, "L0002", "未结束的字符串字面量")
                break
            }
            /* 相邻字面量拼接：跳过空白与注释后，若下一个字符仍是引号就继续 */
            var next_code = this.skipTriviaForConcat()
            if next_code != '"' && next_code != '`' {
                continued = false
            }
        }
        this.emit(TokenTag.TtString, buffer.text(), start_line, start_column, start_offset)
    }

    /* 跳过空白/换行/注释，把游标停在第一个非平凡字符上（不消费它）。
     * 用于判断相邻字符串字面量是否要拼接。 */
    skipTriviaForConcat(): int {
        while !this.atEnd() {
            var code = this.peek(0)
            if code == ' ' || code == '\t' || code == '\r' || code == '\n' {
                this.advance()
                continue
            }
            if code == '/' {
                var next = this.peek(1)
                if next == '/' {
                    this.skipLineComment()
                    continue
                }
                if next == '*' {
                    this.skipBlockComment(this.line, this.column)
                    continue
                }
            }
            return code
        }
        return -1
    }

    /* 字符字面量：'a' / '\n' / '\\' / '\''，值放进 intValue。 */
    scanCharacter() {
        var start_line = this.line
        var start_column = this.column
        var start_offset = this.position
        this.advance()
        var code = 0
        if this.atEnd() || this.peek(0) == '\n' {
            this.bag.error(this.source.path, start_line, start_column, "L0004", "未结束的字符字面量")
            this.emit(TokenTag.TtCharacter, "", start_line, start_column, start_offset)
            return
        }
        if this.peek(0) == '\\' {
            this.advance()
            var escaped = this.advance()
            if escaped == 'n' {
                code = 10
            } else if escaped == 'r' {
                code = 13
            } else if escaped == 't' {
                code = 9
            } else if escaped == '0' {
                code = 0
            } else if escaped >= 0 {
                code = escaped
            }
        } else {
            code = this.advance()
        }
        if this.peek(0) == '\'' {
            this.advance()
        } else {
            this.bag.error(this.source.path, start_line, start_column, "L0005", "字符字面量只能包含一个字符")
            while !this.atEnd() && this.peek(0) != '\'' && this.peek(0) != '\n' {
                this.advance()
            }
            if this.peek(0) == '\'' {
                this.advance()
            }
        }
        var token = this.emit(TokenTag.TtCharacter, "", start_line, start_column, start_offset)
        token.intValue = code
    }

    /* 运算符：最长匹配。 */
    scanOperator() {
        var start_line = this.line
        var start_column = this.column
        var start_offset = this.position
        for op in this.operators3 {
            if this.matches(op) {
                this.emitOperator(op, start_line, start_column, start_offset)
                return
            }
        }
        for op in this.operators2 {
            if this.matches(op) {
                this.emitOperator(op, start_line, start_column, start_offset)
                return
            }
        }
        for op in this.operators1 {
            if this.matches(op) {
                this.emitOperator(op, start_line, start_column, start_offset)
                return
            }
        }
        var bad = this.advance()
        var text_bad = ""
        if bad >= 0 {
            text_bad = this.source.textBetween(this.position - 1, this.position)
        }
        this.bag.error(this.source.path, start_line, start_column, "L0001",
                       "非法字符 '" + text_bad + "'（码 " + (string)bad + "）")
    }

    /* 主循环。 */
    scanAll(): Vector<Token> {
        /* 跳过 UTF-8 BOM，避免第一个 token 位置偏移 */
        if this.text.length >= 3 && this.text.charCodeAt(0) == 0xEF &&
           this.text.charCodeAt(1) == 0xBB && this.text.charCodeAt(2) == 0xBF {
            this.position = 3
            this.column = 1
        }
        while !this.atEnd() {
            var code = this.peek(0)
            if code == ' ' || code == '\t' || code == '\r' || code == '\n' {
                this.advance()
                continue
            }
            if code == '/' {
                var next = this.peek(1)
                if next == '/' {
                    this.skipLineComment()
                    continue
                }
                if next == '*' {
                    this.skipBlockComment(this.line, this.column)
                    continue
                }
            }
            if code >= '0' && code <= '9' {
                this.scanNumber()
                continue
            }
            if (code >= 'a' && code <= 'z') || (code >= 'A' && code <= 'Z') || code == '_' {
                this.scanIdentifier()
                continue
            }
            if code == '"' || code == '`' {
                this.scanString()
                continue
            }
            if code == '\'' {
                this.scanCharacter()
                continue
            }
            this.scanOperator()
        }
        this.emit(TokenTag.TtEof, "", this.line, this.column, this.position)
        return this.tokens
    }
}
