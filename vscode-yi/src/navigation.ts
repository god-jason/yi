// 导航分析层：声明收集、光标处标识符定位、引用查找。
// 供 Hover / Definition / SignatureHelp / Rename / References 共用。

import { Token, TokenKind, significant } from "./lexer";

export interface Declaration {
    name: string;
    kind: "function" | "method" | "class" | "interface" | "enum" | "struct"
        | "variable" | "parameter" | "alias" | "test" | "enumitem";
    nameStart: number;
    nameEnd: number;
    start: number;
    end: number;
    container?: string;
}

function isOp(t: Token | undefined, text: string): boolean {
    return !!t && t.kind === TokenKind.Operator && t.text === text;
}

function findBlockEnd(tokens: Token[], from: number): number {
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

// 括号配对：返回 start 下标对应闭合括号的下标，找不到返回 -1
function matchingClose(tokens: Token[], openIndex: number): number {
    const open = tokens[openIndex].text;
    const close: Record<string, string> = { "(": ")", "[": "]", "{": "}" };
    let depth = 0;
    for (let i = openIndex; i < tokens.length; i++) {
        const t = tokens[i];
        if (t.kind !== TokenKind.Operator) {
            continue;
        }
        if (t.text === open) {
            depth += 1;
        } else if (t.text === close[open]) {
            depth -= 1;
            if (depth === 0) {
                return i;
            }
        }
    }
    return -1;
}

export function collectDeclarations(tokens: Token[]): Declaration[] {
    const list = significant(tokens);
    const result: Declaration[] = [];
    let braceDepth = 0;
    let currentType: string | undefined;
    let currentFunction: string | undefined;

    for (let i = 0; i < list.length; i++) {
        const t = list[i];

        if (isOp(t, "{")) {
            braceDepth += 1;
            continue;
        }
        if (isOp(t, "}")) {
            braceDepth -= 1;
            if (braceDepth <= 0) {
                braceDepth = 0;
                currentType = undefined;
            }
            if (braceDepth <= 1) {
                currentFunction = undefined;
            }
            continue;
        }

        if (t.kind === TokenKind.Keyword) {
            const isTypeDecl = t.text === "class" || t.text === "interface" ||
                t.text === "struct" || t.text === "enum";
            if (isTypeDecl || t.text === "function" || t.text === "alias") {
                const name = list[i + 1];
                if (name && name.kind === TokenKind.Identifier) {
                    let kind: Declaration["kind"] = "function";
                    if (t.text === "class") { kind = "class"; }
                    if (t.text === "interface") { kind = "interface"; }
                    if (t.text === "enum") { kind = "enum"; }
                    if (t.text === "struct") { kind = "struct"; }
                    if (t.text === "alias") { kind = "alias"; }

                    let open = i + 2;
                    while (open < list.length && !isOp(list[open], "{")) {
                        open += 1;
                    }
                    const end = open < list.length ? findBlockEnd(list, open) : name.end;

                    result.push({
                        name: name.text, kind,
                        nameStart: name.start, nameEnd: name.end,
                        start: t.start, end, container: undefined
                    });

                    if (isTypeDecl) {
                        currentType = name.text;
                    }
                    if (kind === "function") {
                        currentFunction = name.text;
                        // 函数参数：括号内 " ident :" 形式
                        const paren = i + 2;
                        if (isOp(list[paren], "(")) {
                            const closeIdx = matchingClose(list, paren);
                            const limit = closeIdx > 0 ? closeIdx : list.length;
                            for (let p = paren + 1; p < limit; p++) {
                                const pt = list[p];
                                if (pt.kind === TokenKind.Identifier) {
                                    const after = list[p + 1];
                                    const before = list[p - 1];
                                    // 参数名形如 " ident : type "，位于 ( / , / ... 之后、: 之前
                                    if (isOp(after, ":") &&
                                        (isOp(before, "(") || isOp(before, ",") || isOp(before, "..."))) {
                                        result.push({
                                            name: pt.text, kind: "parameter",
                                            nameStart: pt.start, nameEnd: pt.end,
                                            start: pt.start, end: pt.end,
                                            container: name.text
                                        });
                                    }
                                }
                            }
                        }
                    }
                }
                continue;
            }

            if (t.text === "var" || t.text === "let" || t.text === "const") {
                const name = list[i + 1];
                if (name && name.kind === TokenKind.Identifier) {
                    result.push({
                        name: name.text, kind: "variable",
                        nameStart: name.start, nameEnd: name.end,
                        start: t.start, end: name.end,
                        container: currentFunction ?? currentType
                    });
                }
                continue;
            }

            if (t.text === "for" || t.text === "catch") {
                // for x in ... / for k, v in ... / catch (e: ...)
                const isCatch = t.text === "catch";
                let j = i + 1;
                if (isOp(list[j], "(")) { j += 1; }
                const name = list[j];
                if (name && name.kind === TokenKind.Identifier) {
                    result.push({
                        name: name.text, kind: "variable",
                        nameStart: name.start, nameEnd: name.end,
                        start: name.start, end: name.end,
                        container: currentFunction ?? currentType
                    });
                    if (!isCatch && isOp(list[j + 1], ",")) {
                        const second = list[j + 2];
                        if (second && second.kind === TokenKind.Identifier) {
                            result.push({
                                name: second.text, kind: "variable",
                                nameStart: second.start, nameEnd: second.end,
                                start: second.start, end: second.end,
                                container: currentFunction ?? currentType
                            });
                        }
                    }
                }
                continue;
            }
        }

        // 方法 / 枚举项：类型体内深度 1 的标识符后跟 ( 或 = 或 ,
        if (braceDepth === 1 && currentType && t.kind === TokenKind.Identifier) {
            const next = list[i + 1];
            if (isOp(next, "(") &&
                t.text !== "if" && t.text !== "while" && t.text !== "for" &&
                t.text !== "return" && t.text !== "switch" && t.text !== "catch") {
                let open = i + 1;
                while (open < list.length && !isOp(list[open], "{")) {
                    open += 1;
                }
                const end = open < list.length ? findBlockEnd(list, open) : next.end;
                result.push({
                    name: t.text, kind: "method",
                    nameStart: t.start, nameEnd: t.end,
                    start: t.start, end, container: currentType
                });
            } else if (isOp(next, "=") || isOp(next, ",")) {
                result.push({
                    name: t.text, kind: "enumitem",
                    nameStart: t.start, nameEnd: t.end,
                    start: t.start, end: t.end, container: currentType
                });
            }
        }
    }

    return result;
}

export interface WordAt {
    token: Token;
    index: number;
    // 点号访问的接收者，如 os.argc 中的 os
    receiver?: string;
}

export function findWordAt(tokens: Token[], offset: number): WordAt | undefined {
    const list = significant(tokens);
    for (let i = 0; i < list.length; i++) {
        const t = list[i];
        if (offset >= t.start && offset < t.end) {
            if (t.kind !== TokenKind.Identifier && t.kind !== TokenKind.Keyword) {
                return undefined;
            }
            let receiver: string | undefined;
            if (isOp(list[i - 1], ".") && list[i - 2] &&
                list[i - 2].kind === TokenKind.Identifier) {
                receiver = list[i - 2].text;
            }
            return { token: t, index: i, receiver };
        }
    }
    return undefined;
}

// 光标所在位置之前最近的括号调用：返回被调用函数名与参数起始 token 下标
export function findCallAt(tokens: Token[], offset: number): { name: string; openIndex: number } | undefined {
    const list = significant(tokens);
    let best: { name: string; openIndex: number } | undefined;
    for (let i = 1; i < list.length; i++) {
        if (!isOp(list[i], "(")) {
            continue;
        }
        const close = matchingClose(list, i);
        if (close < 0) {
            continue;
        }
        // 光标落在括号内，或紧邻括号前的函数名上
        const nameStart = list[i - 1]?.start ?? list[i].start;
        if (offset < nameStart || offset > list[close].end) {
            continue;
        }
        // 普通调用：ident( 或 ident . ident(
        let name = list[i - 1]?.text;
        if (list[i - 1]?.kind !== TokenKind.Identifier) {
            continue;
        }
        if (isOp(list[i - 2], ".") && list[i - 3]?.kind === TokenKind.Identifier) {
            name = list[i - 3].text + "." + name;
        }
        best = { name, openIndex: i };
    }
    return best;
}

export function findReferences(tokens: Token[], name: string): Token[] {
    return significant(tokens).filter(
        (t) => t.kind === TokenKind.Identifier && t.text === name
    );
}

export function collectLocals(tokens: Token[], offset: number): Declaration[] {
    return collectDeclarations(tokens).filter(
        (d) => d.nameStart <= offset && (d.kind === "variable" || d.kind === "parameter")
    );
}
