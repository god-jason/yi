// ============================================================================
// YI 正式编译器 —— 词法单元模型
// ============================================================================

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
