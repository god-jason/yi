// ============================================================================
// YI 正式编译器 —— 源文件读取、词法单元模型与词法器
//
//   本文件包含三部分（原 source.y / token.y 已并入）：
//     1. SourceText      源文件读取与行数统计
//     2. TokenKind/Token 词法单元模型
//     3. Lexer           把源码切分为 Token 序列：标识符、关键字、整数、
//                        浮点、字符串、运算符；支持 // 行注释、/* */ 块注释、
//                        转义字符串、0x/0b 数字、.. 与 ..= 区间。
// ============================================================================

class SourceText {
    var path: string = ""
    var text: string = ""
    var present: bool = false

    init(path: string) {
        this.path = path
        this.present = fileExists(path)
        if this.present {
            this.text = fileReadText(path)
        }
    }

    isEmpty(): bool {
        return this.text.length == 0
    }

    /* 统计行数（以 '\n' 分隔） */
    lineCount(): int {
        var n = 1
        var i = 0
        var len = this.text.length
        while i < len {
            if this.text.charCodeAt(i) == '\n' {
                n += 1
            }
            i += 1
        }
        return n
    }
}

enum TokenKind: int {
    EOF = 0
    IDENT = 1
    INT = 2
    FLOAT = 3
    STRING = 4
    KEYWORD = 5
    OP = 6
}

class Token {
    var kind: TokenKind = TokenKind.EOF
    var text: string = ""
    var line: int = 1
    var col: int = 1

    init(kind: TokenKind, text: string, line: int, col: int) {
        this.kind = kind
        this.text = text
        this.line = line
        this.col = col
    }

    isWord(w: string): bool {
        return this.kind == TokenKind.KEYWORD && this.text == w
    }

    isOp(op: string): bool {
        return this.kind == TokenKind.OP && this.text == op
    }

    isName(): bool {
        return this.kind == TokenKind.IDENT
    }

    kindName(): string {
        var k = (int)this.kind
        if k == 0 {
            return "eof"
        }
        if k == 1 {
            return "ident"
        }
        if k == 2 {
            return "int"
        }
        if k == 3 {
            return "float"
        }
        if k == 4 {
            return "string"
        }
        if k == 5 {
            return "keyword"
        }
        return "op"
    }

    describe(): string {
        return (string)this.line + ":" + (string)this.col + " " + this.kindName() + " '" +
               this.text + "'"
    }
}

function isDigitCode(c: int): bool {
    return c >= '0' && c <= '9'
}

function isAlphaCode(c: int): bool {
    if c >= 'A' && c <= 'Z' {
        return true
    }
    if c >= 'a' && c <= 'z' {
        return true
    }
    return false
}

function isWordCharCode(c: int): bool {
    return isAlphaCode(c) || isDigitCode(c) || c == '_'
}

function isKeywordText(w: string): bool {
    if w == "var" {
        return true
    }
    if w == "let" {
        return true
    }
    if w == "const" {
        return true
    }
    if w == "function" {
        return true
    }
    if w == "return" {
        return true
    }
    if w == "alias" {
        return true
    }
    if w == "extern" {
        return true
    }
    if w == "if" {
        return true
    }
    if w == "else" {
        return true
    }
    if w == "switch" {
        return true
    }
    if w == "case" {
        return true
    }
    if w == "default" {
        return true
    }
    if w == "for" {
        return true
    }
    if w == "while" {
        return true
    }
    if w == "break" {
        return true
    }
    if w == "continue" {
        return true
    }
    if w == "in" {
        return true
    }
    if w == "class" {
        return true
    }
    if w == "extends" {
        return true
    }
    if w == "interface" {
        return true
    }
    if w == "this" {
        return true
    }
    if w == "super" {
        return true
    }
    if w == "new" {
        return true
    }
    if w == "public" {
        return true
    }
    if w == "private" {
        return true
    }
    if w == "protected" {
        return true
    }
    if w == "static" {
        return true
    }
    if w == "override" {
        return true
    }
    if w == "weak" {
        return true
    }
    if w == "struct" {
        return true
    }
    if w == "enum" {
        return true
    }
    if w == "async" {
        return true
    }
    if w == "inline" {
        return true
    }
    if w == "await" {
        return true
    }
    if w == "run" {
        return true
    }
    if w == "try" {
        return true
    }
    if w == "catch" {
        return true
    }
    if w == "finally" {
        return true
    }
    if w == "throw" {
        return true
    }
    if w == "defer" {
        return true
    }
    if w == "using" {
        return true
    }
    if w == "import" {
        return true
    }
    if w == "export" {
        return true
    }
    if w == "is" {
        return true
    }
    if w == "as" {
        return true
    }
    if w == "unsafe" {
        return true
    }
    if w == "where" {
        return true
    }
    if w == "test" {
        return true
    }
    if w == "true" {
        return true
    }
    if w == "false" {
        return true
    }
    if w == "nil" {
        return true
    }
    if w == "void" {
        return true
    }
    return false
}

class Lexer {
    var path: string = ""
    var src: string = ""
    var pos: int = 0
    var line: int = 1
    var col: int = 1
    var toks: Vector<Token>
    var bag: DiagBag
    var ops3: Vector<string>
    var ops2: Vector<string>
    var ops1: Vector<string>

    init(path: string, src: string, bag: DiagBag) {
        this.path = path
        this.src = src
        this.bag = bag
        this.toks = []
        this.ops3 = ["..=", "..."]
        this.ops2 = ["==", "!=", "<=", ">=", "&&", "||", "++", "--", "+=", "-=", "*=", "/=",
                     "%=", "=>", "..", "->", "::", "&=", "|=", "^="]
        this.ops1 = ["+", "-", "*", "/", "%", "=", "<", ">", "!", "&", "|", "^", "~", "?", ":",
                     ";", ",", ".", "(", ")", "[", "]", "{", "}", "@", "#"]
    }

    atEnd(): bool {
        return this.pos >= this.src.length
    }

    peek(off: int): int {
        var i = this.pos + off
        if i < 0 || i >= this.src.length {
            return -1
        }
        return this.src.charCodeAt(i)
    }

    advance(): int {
        if this.atEnd() {
            return -1
        }
        var c = this.src.charCodeAt(this.pos)
        this.pos += 1
        if c == '\n' {
            this.line += 1
            this.col = 1
        } else {
            this.col += 1
        }
        return c
    }

    matchOp(op: string): bool {
        if this.src.length - this.pos < op.length {
            return false
        }
        var i = 0
        while i < op.length {
            if this.src.charCodeAt(this.pos + i) != op.charCodeAt(i) {
                return false
            }
            i += 1
        }
        return true
    }

    emitOp(op: string, atLine: int, atCol: int): void {
        var i = 0
        while i < op.length {
            this.advance()
            i += 1
        }
        this.toks.add(new Token(TokenKind.OP, op, atLine, atCol))
    }

    skipLineComment(): void {
        while !this.atEnd() {
            if this.peek(0) == '\n' {
                return
            }
            this.advance()
        }
    }

    skipBlockComment(): void {
        var sl = this.line
        var sc = this.col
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
            this.bag.error(this.path, sl, sc, "L0003", "未结束的块注释")
        }
    }

    scanNumber(): void {
        var sl = this.line
        var sc = this.col
        var start = this.pos
        var marker = this.peek(1)
        if this.peek(0) == '0' && (marker == 'x' || marker == 'X' || marker == 'b' || marker == 'B') {
            this.advance()
            this.advance()
        }
        var floaty = false
        while !this.atEnd() {
            var c = this.peek(0)
            if c == '.' {
                if this.peek(1) == '.' {
                    break
                }
                if floaty {
                    break
                }
                floaty = true
                this.advance()
                continue
            }
            if isWordCharCode(c) {
                this.advance()
                continue
            }
            break
        }
        var text = this.src.substring(start, this.pos - start)
        if floaty {
            this.toks.add(new Token(TokenKind.FLOAT, text, sl, sc))
        } else {
            this.toks.add(new Token(TokenKind.INT, text, sl, sc))
        }
    }

    scanIdent(): void {
        var sl = this.line
        var sc = this.col
        var start = this.pos
        while !this.atEnd() {
            if !isWordCharCode(this.peek(0)) {
                break
            }
            this.advance()
        }
        var text = this.src.substring(start, this.pos - start)
        if isKeywordText(text) {
            this.toks.add(new Token(TokenKind.KEYWORD, text, sl, sc))
        } else {
            this.toks.add(new Token(TokenKind.IDENT, text, sl, sc))
        }
    }

    scanString(): void {
        var sl = this.line
        var sc = this.col
        var quote = this.advance()
        var out = ""
        var closed = false
        while !this.atEnd() {
            var c = this.peek(0)
            if c == quote {
                this.advance()
                closed = true
                break
            }
            if c == '\n' {
                break
            }
            if c == '\\' {
                this.advance()
                var e = this.advance()
                if e == 'n' {
                    out = out + "\n"
                } else if e == 'r' {
                    out = out + "\r"
                } else if e == 't' {
                    out = out + "\t"
                } else if e == '\\' {
                    out = out + "\\"
                } else if e == '"' {
                    out = out + "\""
                } else if e == '\'' {
                    out = out + "'"
                } else if e > 0 {
                    out = out + this.src.substring(this.pos - 1, 1)
                }
                continue
            }
            out = out + this.src.substring(this.pos, 1)
            this.advance()
        }
        if !closed {
            this.bag.error(this.path, sl, sc, "L0002", "未结束的字符串字面量")
        }
        this.toks.add(new Token(TokenKind.STRING, out, sl, sc))
    }

    /* 单引号字符字面量：'a' / '\n' / '\\' / '\''，产出 ASCII 码（INT） */
    scanChar(): void {
        var sl = this.line
        var sc = this.col
        this.advance()
        var code = 0
        if this.atEnd() || this.peek(0) == '\n' {
            this.bag.error(this.path, sl, sc, "L0003", "未结束的字符字面量")
            this.toks.add(new Token(TokenKind.INT, "0", sl, sc))
            return
        }
        var c = this.peek(0)
        if c == '\\' {
            this.advance()
            var e = this.advance()
            if e == 'n' {
                code = 10
            } else if e == 'r' {
                code = 13
            } else if e == 't' {
                code = 9
            } else if e == '0' {
                code = 0
            } else if e >= 0 {
                code = e
            }
        } else {
            code = this.advance()
        }
        if this.peek(0) == '\'' {
            this.advance()
        } else {
            this.bag.error(this.path, sl, sc, "L0004", "字符字面量只能包含一个字符")
            while !this.atEnd() && this.peek(0) != '\'' && this.peek(0) != '\n' {
                this.advance()
            }
            if this.peek(0) == '\'' {
                this.advance()
            }
        }
        this.toks.add(new Token(TokenKind.INT, (string)code, sl, sc))
    }

    scanOp(): void {
        var sl = this.line
        var sc = this.col
        for op in this.ops3 {
            if this.matchOp(op) {
                this.emitOp(op, sl, sc)
                return
            }
        }
        for op in this.ops2 {
            if this.matchOp(op) {
                this.emitOp(op, sl, sc)
                return
            }
        }
        for op in this.ops1 {
            if this.matchOp(op) {
                this.emitOp(op, sl, sc)
                return
            }
        }
        var bad = this.advance()
        this.bag.error(this.path, sl, sc, "L0001", "非法字符 '" + this.src.substring(this.pos - 1, 1) +
                       "'（码 " + (string)bad + "）")
    }

    scanAll(): void {
        while !this.atEnd() {
            var c = this.peek(0)
            if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
                this.advance()
                continue
            }
            if c == '/' {
                var n = this.peek(1)
                if n == '/' {
                    this.skipLineComment()
                    continue
                }
                if n == '*' {
                    this.skipBlockComment()
                    continue
                }
            }
            if isDigitCode(c) {
                this.scanNumber()
                continue
            }
            if isAlphaCode(c) || c == '_' {
                this.scanIdent()
                continue
            }
            if c == '"' {
                this.scanString()
                continue
            }
            if c == '\'' {
                this.scanChar()
                continue
            }
            this.scanOp()
        }
        this.toks.add(new Token(TokenKind.EOF, "", this.line, this.col))
    }
}
