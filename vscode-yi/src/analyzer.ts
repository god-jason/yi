// 结构分析与编译器诊断解析。

import { LexIssue, significant, Token, TokenKind } from "./lexer";

export type SymbolKind =
    | "function" | "method" | "class" | "interface" | "enum"
    | "struct" | "variable" | "test" | "alias";

export interface SymbolInfo {
    name: string;
    kind: SymbolKind;
    start: number;
    end: number;
    nameStart: number;
    nameEnd: number;
    children: SymbolInfo[];
}

const OPENERS: Record<string, string> = { "(": ")", "[": "]", "{": "}" };
const CLOSERS: Record<string, string> = { ")": "(", "]": "[", "}": "{" };

export function checkBrackets(tokens: Token[]): LexIssue[] {
    const issues: LexIssue[] = [];
    const list = significant(tokens);
    const stack: Token[] = [];

    for (const t of list) {
        if (t.kind !== TokenKind.Operator) {
            continue;
        }
        if (OPENERS[t.text]) {
            stack.push(t);
            continue;
        }
        if (CLOSERS[t.text]) {
            const top = stack[stack.length - 1];
            if (!top) {
                issues.push({
                    start: t.start,
                    end: t.end,
                    code: "S0001",
                    message: "多余的闭合括号 " + t.text
                });
                continue;
            }
            if (top.text !== CLOSERS[t.text]) {
                issues.push({
                    start: t.start,
                    end: t.end,
                    code: "S0002",
                    message: "括号不匹配：" + top.text + " 应由 " + OPENERS[top.text] + " 闭合"
                });
                stack.pop();
                continue;
            }
            stack.pop();
        }
    }

    for (const t of stack) {
        issues.push({
            start: t.start,
            end: t.end,
            code: "S0003",
            message: "括号未闭合：" + t.text + " 缺少 " + OPENERS[t.text]
        });
    }

    return issues;
}

function blockEnd(tokens: Token[], from: number): number {
    let depth = 0;
    for (let i = from; i < tokens.length; i++) {
        const t = tokens[i];
        if (t.kind !== TokenKind.Operator) {
            continue;
        }
        if (t.text === "{") {
            depth += 1;
        } else if (t.text === "}") {
            depth -= 1;
            if (depth === 0) {
                return t.end;
            }
        }
    }
    return tokens[tokens.length - 1]?.end ?? 0;
}

export function extractSymbols(tokens: Token[]): SymbolInfo[] {
    const list = significant(tokens);
    const roots: SymbolInfo[] = [];
    let depth = 0;
    let currentType: SymbolInfo | undefined;

    for (let i = 0; i < list.length; i++) {
        const t = list[i];

        if (t.kind === TokenKind.Operator && t.text === "{") {
            depth += 1;
            continue;
        }
        if (t.kind === TokenKind.Operator && t.text === "}") {
            depth -= 1;
            if (depth <= 0) {
                currentType = undefined;
                depth = 0;
            }
            continue;
        }

        if (t.kind !== TokenKind.Keyword && t.kind !== TokenKind.Identifier) {
            continue;
        }

        if (depth === 0) {
            if (t.text === "function" || t.text === "class" || t.text === "interface" ||
                t.text === "enum" || t.text === "struct" || t.text === "alias") {
                const nameTok = list[i + 1];
                if (!nameTok || nameTok.kind !== TokenKind.Identifier) {
                    continue;
                }
                let kind: SymbolKind = "function";
                if (t.text === "class") { kind = "class"; }
                if (t.text === "interface") { kind = "interface"; }
                if (t.text === "enum") { kind = "enum"; }
                if (t.text === "struct") { kind = "struct"; }
                if (t.text === "alias") { kind = "alias"; }

                let open = i + 2;
                while (open < list.length && !(list[open].kind === TokenKind.Operator && list[open].text === "{")) {
                    open += 1;
                }
                const end = open < list.length ? blockEnd(list, open) : nameTok.end;
                const sym: SymbolInfo = {
                    name: nameTok.text,
                    kind,
                    start: t.start,
                    end,
                    nameStart: nameTok.start,
                    nameEnd: nameTok.end,
                    children: []
                };
                roots.push(sym);
                if (kind === "class" || kind === "interface" || kind === "struct" || kind === "enum") {
                    currentType = sym;
                }
                continue;
            }

            if (t.text === "var" || t.text === "let" || t.text === "const") {
                const nameTok = list[i + 1];
                if (nameTok && nameTok.kind === TokenKind.Identifier) {
                    let end = nameTok.end;
                    for (let j = i + 2; j < list.length; j++) {
                        if (list[j].kind === TokenKind.Operator && list[j].text === ";") {
                            end = list[j].end;
                            break;
                        }
                        if (list[j].line > nameTok.line) {
                            break;
                        }
                        end = list[j].end;
                    }
                    roots.push({
                        name: nameTok.text,
                        kind: "variable",
                        start: t.start,
                        end,
                        nameStart: nameTok.start,
                        nameEnd: nameTok.end,
                        children: []
                    });
                }
                continue;
            }

            if (t.text === "test") {
                const nameTok = list[i + 1];
                if (nameTok && nameTok.kind === TokenKind.String) {
                    let open = i + 2;
                    while (open < list.length && !(list[open].kind === TokenKind.Operator && list[open].text === "{")) {
                        open += 1;
                    }
                    const end = open < list.length ? blockEnd(list, open) : nameTok.end;
                    roots.push({
                        name: nameTok.text,
                        kind: "test",
                        start: t.start,
                        end,
                        nameStart: nameTok.start,
                        nameEnd: nameTok.end,
                        children: []
                    });
                }
            }
            continue;
        }

        if (depth === 1 && currentType && t.kind === TokenKind.Identifier) {
            const next = list[i + 1];
            if (next && next.kind === TokenKind.Operator && next.text === "(" &&
                t.text !== "if" && t.text !== "while" && t.text !== "for" && t.text !== "return") {
                let open = i + 1;
                while (open < list.length && !(list[open].kind === TokenKind.Operator && list[open].text === "{")) {
                    open += 1;
                }
                const end = open < list.length ? blockEnd(list, open) : next.end;
                currentType.children.push({
                    name: t.text,
                    kind: "method",
                    start: t.start,
                    end,
                    nameStart: t.start,
                    nameEnd: t.end,
                    children: []
                });
            }
        }
    }

    return roots;
}

export interface CompilerIssue {
    line: number;
    character: number;
    message: string;
    severity: "error" | "warning";
    code: string;
}

const DIAG_RE = /^(.*?):(\d+):(\d+):\s*(error|warning)\[([^\]]+)\]:\s*(.*)$/;

export function parseCompilerOutput(output: string, fileName: string): CompilerIssue[] {
    const result: CompilerIssue[] = [];
    const target = fileName.replace(/\\/g, "/").split("/").pop();
    for (const line of output.split(/\r?\n/)) {
        const m = DIAG_RE.exec(line.trim());
        if (!m) {
            continue;
        }
        const file = m[1].replace(/\\/g, "/").split("/").pop();
        if (target && file !== target) {
            continue;
        }
        result.push({
            line: Math.max(1, Number(m[2])),
            character: Math.max(1, Number(m[3])),
            severity: m[4] === "error" ? "error" : "warning",
            code: m[5],
            message: m[6] + " (" + m[5] + ")"
        });
    }
    return result;
}
