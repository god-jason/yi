// 与 compiler/lexer.y 规则对齐的轻量词法分析器，供诊断与符号提取使用。

export enum TokenKind {
    Identifier,
    Number,
    String,
    Character,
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

// 与 compiler/src/frontend/token.y 的 KeywordTable 保持一致（46 个关键字）。
// implements / get / set / init / deinit / sizeof 是上下文关键字，按语法位置识别，
// 因此仍作为普通标识符参与词法分析。
const KEYWORDS = new Set([
    "var", "let", "const", "function", "return", "alias", "extern",
    "if", "else", "switch", "case", "default", "for", "while",
    "break", "continue", "in", "class", "extends", "interface", "this",
    "super", "new", "public", "private", "protected", "static", "override",
    "weak", "struct", "enum", "async", "inline", "await",
    "try", "catch", "finally", "throw", "import",
    "export", "is", "as", "test", "true", "false", "nil"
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

    // 跳过空白、换行与注释，停在第一个非平凡字符上（不消费它），
    // 用于判断相邻字符串字面量是否要拼接。
    private skipTriviaForConcat(): number {
        while (this.pos < this.src.length) {
            const c = this.codeAt(this.pos);
            if (c === 32 || c === 9 || c === 13 || c === 10) {
                this.advance();
                continue;
            }
            if (c === 47 && this.codeAt(this.pos + 1) === 47) {
                while (this.pos < this.src.length && this.codeAt(this.pos) !== 10) {
                    this.advance();
                }
                continue;
            }
            if (c === 47 && this.codeAt(this.pos + 1) === 42) {
                // 只有确实闭合的块注释才作为连接符跳过；未闭合的留给主循环报 L0003
                const end = this.src.indexOf("*/", this.pos + 2);
                if (end < 0) {
                    return c;
                }
                while (this.pos < end + 2) {
                    this.advance();
                }
                continue;
            }
            return c;
        }
        return -1;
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

            // 字符串字面量："..." 或 `...`
            // 新语法：允许字面换行（换行不进入值），相邻的多个字符串字面量
            //（中间只允许空白、换行与注释）自动拼成一个字符串 token。
            if (c === 34 || c === 96) {
                let continued = true;
                let closed = false;
                let literalEnd = this.pos;
                while (continued) {
                    const delimiter = this.codeAt(this.pos);
                    this.advance();
                    closed = false;
                    while (this.pos < this.src.length) {
                        const s = this.codeAt(this.pos);
                        if (s === delimiter) {
                            this.advance();
                            closed = true;
                            break;
                        }
                        if (s === 92) {
                            this.advance();
                            if (this.pos < this.src.length && this.codeAt(this.pos) !== 10) {
                                this.advance();
                            }
                            continue;
                        }
                        this.advance();
                    }
                    if (!closed) {
                        break;
                    }
                    literalEnd = this.pos;
                    const next = this.skipTriviaForConcat();
                    continued = next === 34 || next === 96;
                }
                if (!closed) {
                    this.issue(start, "L0002", "字符串未闭合");
                }
                // token 只覆盖字面量本身，跳过用于判断拼接的尾随空白/注释
                const afterTrivia = this.pos;
                this.pos = literalEnd;
                this.emit(TokenKind.String, start, line, ch);
                this.pos = afterTrivia;
                continue;
            }

            // 字符字面量：'a' / '\n' / '\'' 等，单引号内不允许字面换行
            if (c === 39) {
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
                    if (s === 39) {
                        this.advance();
                        closed = true;
                        break;
                    }
                    this.advance();
                }
                if (!closed) {
                    this.issue(start, "L0002", "字符字面量未闭合");
                }
                this.emit(TokenKind.Character, start, line, ch);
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
                while (this.pos < this.src.length) {
                    const n = this.codeAt(this.pos);
                    if (isWord(n)) {
                        this.advance();
                        continue;
                    }
                    // 小数点：".." 是区间运算符，不能当作小数点
                    if (n === 46 && this.codeAt(this.pos + 1) !== 46) {
                        this.advance();
                        continue;
                    }
                    // 十进制浮点指数：1.0e-9 / 1e+9
                    if (n === 43 || n === 45) {
                        const prev = this.src.charCodeAt(this.pos - 1);
                        if (prev === 101 || prev === 69) {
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
