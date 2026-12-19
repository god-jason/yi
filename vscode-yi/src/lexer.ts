// 与 compiler/lexer.y 规则对齐的轻量词法分析器，供诊断与符号提取使用。

export enum TokenKind {
    Identifier,
    Number,
    String,
    Keyword,
    Operator,
    Comment,
    Whitespace,
    Unknown
}

export interface Token {
    kind: TokenKind;
    text: string;
    start: number;
    end: number;
    line: number;
    character: number;
}

export interface LexIssue {
    start: number;
    end: number;
    message: string;
    code: string;
}

const KEYWORDS = new Set([
    "var", "let", "const", "function", "return", "alias", "extern",
    "if", "else", "switch", "case", "default", "for", "while",
    "break", "continue", "in", "class", "extends", "interface", "this",
    "super", "new", "public", "private", "protected", "static", "override",
    "weak", "struct", "enum", "async", "inline", "await", "run",
    "try", "catch", "finally", "throw", "defer", "using", "import",
    "export", "is", "as", "unsafe", "where", "test", "true", "false", "nil", "void"
]);

const OPS3 = ["...", "..="];
const OPS2 = [
    "==", "!=", "<=", ">=", "&&", "||", "++", "--", "+=", "-=",
    "*=", "/=", "%=", "=>", "..", "->", "::", "&=", "|=", "^="
];
const OPS1 = "+-*/%=<>!&|^~?:;,.()[]{}@#";

function isDigit(c: number): boolean {
    return c >= 48 && c <= 57;
}

function isAlpha(c: number): boolean {
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95;
}

function isWord(c: number): boolean {
    return isAlpha(c) || isDigit(c);
}

export class Lexer {
    private src: string;
    private pos = 0;
    private line = 0;
    private ch = 0;
    private tokens: Token[] = [];
    private issues: LexIssue[] = [];

    constructor(source: string) {
        this.src = source;
    }

    private codeAt(i: number): number {
        return i < this.src.length ? this.src.charCodeAt(i) : -1;
    }

    private advance(): void {
        if (this.pos >= this.src.length) {
            return;
        }
        if (this.src.charCodeAt(this.pos) === 10) {
            this.line += 1;
            this.ch = 0;
        } else {
            this.ch += 1;
        }
        this.pos += 1;
    }

    private emit(kind: TokenKind, start: number, line: number, ch: number): void {
        this.tokens.push({
            kind,
            text: this.src.slice(start, this.pos),
            start,
            end: this.pos,
            line,
            character: ch
        });
    }

    private issue(start: number, code: string, message: string): void {
        this.issues.push({ start, end: Math.max(start + 1, this.pos), code, message });
    }

    scan(): { tokens: Token[]; issues: LexIssue[] } {
        while (this.pos < this.src.length) {
            const c = this.codeAt(this.pos);
            const start = this.pos;
            const line = this.line;
            const ch = this.ch;

            if (c === 32 || c === 9 || c === 13 || c === 10) {
                while (this.pos < this.src.length) {
                    const w = this.codeAt(this.pos);
                    if (w !== 32 && w !== 9 && w !== 13 && w !== 10) {
                        break;
                    }
                    this.advance();
                }
                this.emit(TokenKind.Whitespace, start, line, ch);
                continue;
            }

            if (c === 47 && this.codeAt(this.pos + 1) === 47) {
                while (this.pos < this.src.length && this.codeAt(this.pos) !== 10) {
                    this.advance();
                }
                this.emit(TokenKind.Comment, start, line, ch);
                continue;
            }

            if (c === 47 && this.codeAt(this.pos + 1) === 42) {
                this.advance();
                this.advance();
                let closed = false;
                while (this.pos < this.src.length) {
                    if (this.codeAt(this.pos) === 42 && this.codeAt(this.pos + 1) === 47) {
                        this.advance();
                        this.advance();
                        closed = true;
                        break;
                    }
                    this.advance();
                }
                if (!closed) {
                    this.issue(start, "L0003", "块注释未闭合（缺少 */）");
                }
                this.emit(TokenKind.Comment, start, line, ch);
                continue;
            }

            if (c === 34 || c === 39) {
                const quote = c;
                this.advance();
                let closed = false;
                while (this.pos < this.src.length) {
                    const s = this.codeAt(this.pos);
                    if (s === 10) {
                        break;
                    }
                    if (s === 92) {
                        this.advance();
                        if (this.pos < this.src.length && this.codeAt(this.pos) !== 10) {
                            this.advance();
                        }
                        continue;
                    }
                    if (s === quote) {
                        this.advance();
                        closed = true;
                        break;
                    }
                    this.advance();
                }
                if (!closed) {
                    this.issue(start, "L0002", "字符串未闭合");
                }
                this.emit(TokenKind.String, start, line, ch);
                continue;
            }

            if (isDigit(c)) {
                if (c === 48) {
                    const n = this.codeAt(this.pos + 1);
                    if (n === 120 || n === 88 || n === 98 || n === 66) {
                        this.advance();
                        this.advance();
                        while (this.pos < this.src.length && isWord(this.codeAt(this.pos))) {
                            this.advance();
                        }
                        this.emit(TokenKind.Number, start, line, ch);
                        continue;
                    }
                }
                let floaty = false;
                while (this.pos < this.src.length) {
                    const n = this.codeAt(this.pos);
                    if (isWord(n)) {
                        this.advance();
                        continue;
                    }
                    if (n === 46 && this.codeAt(this.pos + 1) !== 46) {
                        floaty = true;
                        this.advance();
                        continue;
                    }
                    if ((n === 43 || n === 45) && this.pos > start) {
                        const prev = this.src.charCodeAt(this.pos - 1);
                        if (prev === 101 || prev === 69 || (floaty && (prev === 120 || prev === 88))) {
                            this.advance();
                            continue;
                        }
                    }
                    break;
                }
                this.emit(TokenKind.Number, start, line, ch);
                continue;
            }

            if (isAlpha(c)) {
                while (this.pos < this.src.length && isWord(this.codeAt(this.pos))) {
                    this.advance();
                }
                const text = this.src.slice(start, this.pos);
                this.emit(KEYWORDS.has(text) ? TokenKind.Keyword : TokenKind.Identifier, start, line, ch);
                continue;
            }

            let matched = false;
            for (const op of OPS3) {
                if (this.src.startsWith(op, this.pos)) {
                    this.pos += 3;
                    this.ch += 3;
                    this.emit(TokenKind.Operator, start, line, ch);
                    matched = true;
                    break;
                }
            }
            if (matched) {
                continue;
            }
            for (const op of OPS2) {
                if (this.src.startsWith(op, this.pos)) {
                    this.pos += 2;
                    this.ch += 2;
                    this.emit(TokenKind.Operator, start, line, ch);
                    matched = true;
                    break;
                }
            }
            if (matched) {
                continue;
            }
            if (OPS1.indexOf(String.fromCharCode(c)) >= 0) {
                this.advance();
                this.emit(TokenKind.Operator, start, line, ch);
                continue;
            }

            this.advance();
            this.emit(TokenKind.Unknown, start, line, ch);
            this.issue(start, "L0001", "无法识别的字符 " + JSON.stringify(String.fromCharCode(c)));
        }

        return { tokens: this.tokens, issues: this.issues };
    }
}

export function significant(tokens: Token[]): Token[] {
    return tokens.filter((t) => t.kind !== TokenKind.Whitespace && t.kind !== TokenKind.Comment);
}
