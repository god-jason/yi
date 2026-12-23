// ============================================================================
// compiler / frontend —— Token 游标
//
// 语法分析的所有子解析器（类型/表达式/语句/声明）共用同一个游标对象：
//   * 统一维护"当前 token 位置"与错误上报，避免各解析器各自持有下标；
//   * 提供回溯能力（save/restore），用于强转判定等需要试探的地方；
//   * 提供错误恢复入口（跳过语句、跳到下一个声明），保证一次解析能报多个错误。
//
// 错误码约定：P 前缀 = 解析阶段（Parse）。
// ============================================================================

class TokenCursor {
    var tokens: Vector<Token> = []
    var position: int = 0
    var bag: DiagnosticSink
    var filePath: string = ""

    init(tokens: Vector<Token>, bag: DiagnosticSink, file_path: string) {
        this.tokens = tokens
        this.position = 0
        this.bag = bag
        this.filePath = file_path
    }

    /* 当前 token；到达末尾后固定返回最后一个（一定是 EOF）。 */
    current(): Token {
        if this.tokens.length == 0 {
            return nil
        }
        if this.position >= this.tokens.length {
            return this.tokens[this.tokens.length - 1]
        }
        return this.tokens[this.position]
    }

    /* 向前看第 offset 个 token（不会越界）。 */
    peek(offset: int): Token {
        if this.tokens.length == 0 {
            return nil
        }
        var index = this.position + offset
        if index < 0 {
            index = 0
        }
        if index >= this.tokens.length {
            index = this.tokens.length - 1
        }
        return this.tokens[index]
    }

    atEnd(): bool {
        return this.current() == nil || this.current().tag == TokenTag.TtEof
    }

    /* 前进一个 token 并返回旧值。EOF 处不再前进，防止越界。 */
    advance(): Token {
        var token = this.current()
        if this.position < this.tokens.length - 1 {
            this.position += 1
        }
        return token
    }

    save(): int {
        return this.position
    }

    restore(mark: int): void {
        if mark >= 0 && mark < this.tokens.length {
            this.position = mark
        }
    }

    checkOperator(op: string): bool {
        var token = this.current()
        return token != nil && token.isOperator(op)
    }

    checkKeyword(word: string): bool {
        var token = this.current()
        return token != nil && token.isKeyword(word)
    }

    checkIdentifier(name: string): bool {
        var token = this.current()
        return token != nil && token.isIdentifier(name)
    }

    /* 标识符或"上下文关键字"（deinit / get / set / implements）。
     * 这些词不在关键字表里，但出现在特定语法位置时按关键字处理。 */
    checkContextWord(word: string): bool {
        var token = this.current()
        if token == nil {
            return false
        }
        return (token.tag == TokenTag.TtIdentifier || token.tag == TokenTag.TtKeyword) &&
               token.text == word
    }

    matchOperator(op: string): bool {
        if this.checkOperator(op) {
            this.advance()
            return true
        }
        return false
    }

    matchKeyword(word: string): bool {
        if this.checkKeyword(word) {
            this.advance()
            return true
        }
        return false
    }

    matchContextWord(word: string): bool {
        if this.checkContextWord(word) {
            this.advance()
            return true
        }
        return false
    }

    expectOperator(op: string, what: string): bool {
        if this.matchOperator(op) {
            return true
        }
        this.errorExpected("'" + op + "'（" + what + "）")
        return false
    }

    expectKeyword(word: string, what: string): bool {
        if this.matchKeyword(word) {
            return true
        }
        this.errorExpected("'" + word + "'（" + what + "）")
        return false
    }

    expectIdentifier(what: string): string {
        var token = this.current()
        if token != nil && token.tag == TokenTag.TtIdentifier {
            this.advance()
            return token.text
        }
        this.errorExpected(what)
        return ""
    }

    /* 当前位置是否可以作为"名字"：标识符、void（类型名）或上下文关键字。 */
    isName(): bool {
        var token = this.current()
        if token == nil {
            return false
        }
        return token.tag == TokenTag.TtIdentifier || token.tag == TokenTag.TtKeyword
    }

    isIdentifier(): bool {
        var token = this.current()
        return token != nil && token.tag == TokenTag.TtIdentifier
    }

    /* 当前 token 是否与上一个 token 不在同一行。
     * 用于区分"行首的 *p 解引用"与"续行的乘法"：
     *     var p = &x
     *     *p = 99        // 这里的 * 不能并入上一行
     */
    startsNewLine(): bool {
        if this.position <= 0 {
            return false
        }
        var previous = this.tokens[this.position - 1]
        var token = this.current()
        if previous == nil || token == nil {
            return false
        }
        return token.line > previous.line
    }

    error(code: string, message: string): void {
        var token = this.current()
        var line = 1
        var column = 1
        if token != nil {
            line = token.line
            column = token.column
        }
        this.bag.error(this.filePath, line, column, code, message)
    }

    errorAt(token: Token, code: string, message: string): void {
        var line = 1
        var column = 1
        if token != nil {
            line = token.line
            column = token.column
        }
        this.bag.error(this.filePath, line, column, code, message)
    }

    errorExpected(what: string): void {
        var token = this.current()
        var actual = "<文件结尾>"
        if token != nil {
            actual = token.describe()
        }
        this.error("P0001", "期望" + what + "，实际是 " + actual)
    }

    /* 跳到行尾或分号（语句级恢复的最小单位）。 */
    skipToLineEnd(): void {
        if this.atEnd() {
            return
        }
        var start_line = this.current().line
        while !this.atEnd() {
            var token = this.current()
            if token.line != start_line {
                return
            }
            this.advance()
            if token.isOperator(";") {
                return
            }
        }
    }

    /* 跳过一个平衡的 open/close 对（open 是当前 token）。 */
    skipBalanced(open: string, close: string): void {
        var depth = 0
        while !this.atEnd() {
            var token = this.current()
            if token.isOperator(open) {
                depth += 1
            }
            if token.isOperator(close) {
                depth -= 1
            }
            this.advance()
            if depth <= 0 {
                return
            }
        }
    }

    /* 语句级同步：跳到下一个 ';' 之后，或跳到 '}' 之前（不消费 '}'）。 */
    synchronizeStatement(): void {
        while !this.atEnd() {
            var token = this.current()
            if token.isOperator(";") {
                this.advance()
                return
            }
            if token.isOperator("}") {
                return
            }
            if token.isOperator("{") {
                this.skipBalanced("{", "}")
                return
            }
            this.advance()
        }
    }

    /* 声明级同步：跳到下一个可能开启顶层声明的 token。 */
    synchronizeDeclaration(): void {
        while !this.atEnd() {
            var token = this.current()
            if token.tag == TokenTag.TtKeyword {
                if token.text == "function" || token.text == "class" || token.text == "struct" ||
                   token.text == "interface" || token.text == "enum" || token.text == "alias" ||
                   token.text == "import" || token.text == "test" || token.text == "export" ||
                   token.text == "extern" || token.text == "var" || token.text == "let" ||
                   token.text == "const" || token.text == "private" || token.text == "public" {
                    return
                }
            }
            this.advance()
        }
    }
}
