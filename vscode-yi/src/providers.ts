// 高级语言功能：Hover / Definition / SignatureHelp / Rename / References / 代码片段。

import * as vscode from "vscode";
import {
    ApiEntry, GLOBALS, KEYWORDS, MODULE_NAMES, MODULES,
    TYPE_METHODS, TYPE_NAMES, TYPES, lookupApi, lookupKeyword, lookupType
} from "./data";
import {
    collectDeclarations, collectLocals, Declaration, findCallAt,
    findReferences, findWordAt
} from "./navigation";
import { Lexer, significant } from "./lexer";

function rangeOf(document: vscode.TextDocument, start: number, end: number): vscode.Range {
    return new vscode.Range(document.positionAt(start), document.positionAt(end));
}

function declKindLabel(kind: Declaration["kind"]): string {
    switch (kind) {
        case "function": return "函数";
        case "method": return "方法";
        case "class": return "类";
        case "interface": return "接口";
        case "enum": return "枚举";
        case "struct": return "结构体";
        case "variable": return "变量";
        case "parameter": return "参数";
        case "alias": return "类型别名";
        case "test": return "测试";
        case "enumitem": return "枚举项";
    }
}

function declToDoc(decl: Declaration): vscode.MarkdownString {
    const md = new vscode.MarkdownString();
    md.appendCodeblock(`${declKindLabel(decl.kind)} ${decl.name}`, "yi");
    if (decl.container) {
        md.appendText(`所属：${decl.container}\n`);
    }
    return md;
}

// ---------------------------------------------------------------- Hover

export class YiHoverProvider implements vscode.HoverProvider {
    provideHover(
        document: vscode.TextDocument,
        position: vscode.Position
    ): vscode.Hover | undefined {
        const offset = document.offsetAt(position);
        const { tokens } = new Lexer(document.getText()).scan();
        const word = findWordAt(tokens, offset);
        if (!word) {
            return undefined;
        }
        const name = word.token.text;

        // 点号访问：os.argc
        if (word.receiver) {
            const found = lookupApi(name, word.receiver);
            if (found) {
                const md = new vscode.MarkdownString();
                md.appendCodeblock(found.entry.detail, "yi");
                if (found.entry.doc) {
                    md.appendText(found.entry.doc);
                }
                return new vscode.Hover(md);
            }
        }

        // 当前文件声明
        const decl = collectDeclarations(tokens).find(
            (d) => d.name === name && d.nameStart <= offset && offset <= d.end
        );
        if (decl) {
            return new vscode.Hover(declToDoc(decl));
        }

        const api = lookupApi(name);
        if (api) {
            const md = new vscode.MarkdownString();
            md.appendCodeblock(api.entry.detail, "yi");
                if (api.entry.doc) {
                    md.appendText(`${api.owner} · ${api.entry.doc}`);
                }
            return new vscode.Hover(md);
        }

        const kw = lookupKeyword(name);
        if (kw) {
            return new vscode.Hover(new vscode.MarkdownString(kw.doc ?? kw.detail));
        }
        const ty = lookupType(name);
        if (ty) {
            return new vscode.Hover(new vscode.MarkdownString(`${ty.detail}：${ty.doc ?? ""}`));
        }
        return undefined;
    }
}

// ---------------------------------------------------------------- Definition

export class YiDefinitionProvider implements vscode.DefinitionProvider {
    provideDefinition(
        document: vscode.TextDocument,
        position: vscode.Position
    ): vscode.Location | undefined {
        const offset = document.offsetAt(position);
        const { tokens } = new Lexer(document.getText()).scan();
        const word = findWordAt(tokens, offset);
        if (!word) {
            return undefined;
        }
        const decls = collectDeclarations(tokens);
        const decl = decls.find((d) => d.name === word.token.text);
        if (!decl) {
            return undefined;
        }
        return new vscode.Location(
            document.uri,
            rangeOf(document, decl.nameStart, decl.nameEnd)
        );
    }
}

// ---------------------------------------------------------------- SignatureHelp

export class YiSignatureHelpProvider implements vscode.SignatureHelpProvider {
    provideSignatureHelp(
        document: vscode.TextDocument,
        position: vscode.Position
    ): vscode.SignatureHelp | undefined {
        const offset = document.offsetAt(position);
        const { tokens } = new Lexer(document.getText()).scan();
        const call = findCallAt(tokens, offset);
        if (!call) {
            return undefined;
        }

        let signature: vscode.SignatureInformation | undefined;

        // 当前文件定义的函数
        const decl = collectDeclarations(tokens).find(
            (d) => d.name === call.name && (d.kind === "function" || d.kind === "method")
        );
        if (decl) {
            signature = new vscode.SignatureInformation(`${decl.name}(...)`, declToDoc(decl));
        } else {
            // API 函数
            const dot = call.name.indexOf(".");
            const found = dot >= 0
                ? lookupApi(call.name.slice(dot + 1), call.name.slice(0, dot))
                : lookupApi(call.name);
            if (found) {
                const sigText = found.entry.detail;
                const parameters: vscode.ParameterInformation[] = [];
                const m = /\(([^)]*)\)/.exec(sigText);
                if (m && m[1].trim()) {
                    for (const part of m[1].split(",")) {
                        const label = part.trim();
                        if (label) {
                            parameters.push(new vscode.ParameterInformation(label));
                        }
                    }
                }
                signature = new vscode.SignatureInformation(
                    sigText,
                    new vscode.MarkdownString(found.entry.doc ?? "")
                );
                signature.parameters = parameters;
            }
        }

        if (!signature) {
            return undefined;
        }

        const help = new vscode.SignatureHelp();
        help.signatures = [signature];
        help.activeSignature = 0;

        // 计算当前参数序号：按顶层逗号计数
        const list = significant(tokens);
        let depth = 0;
        let active = 0;
        for (let i = call.openIndex + 1; i < list.length; i++) {
            const t = list[i];
            if (t.start > offset) {
                break;
            }
            if (t.text === "(" || t.text === "[" || t.text === "{") {
                depth += 1;
            } else if (t.text === ")" || t.text === "]" || t.text === "}") {
                depth -= 1;
            } else if (t.text === "," && depth === 0) {
                active += 1;
            }
        }
        help.activeParameter = Math.min(active, Math.max(0, signature.parameters.length - 1));
        return help;
    }
}

// ---------------------------------------------------------------- Completion 增强

export class YiEnhancedCompletionProvider implements vscode.CompletionItemProvider {
    provideCompletionItems(
        document: vscode.TextDocument,
        position: vscode.Position
    ): vscode.CompletionItem[] {
        const offset = document.offsetAt(position);
        const line = document.lineAt(position.line).text.slice(0, position.character);
        const { tokens } = new Lexer(document.getText()).scan();

        // 成员访问：补全 API 方法 + 当前类的方法
        const dot = /([A-Za-z_][A-Za-z0-9_]*)\s*\.\s*([A-Za-z0-9_]*)$/.exec(line);
        if (dot) {
            const receiver = dot[1];
            const items: vscode.CompletionItem[] = [];

            if (receiver === "this" || receiver === "super") {
                const decls = collectDeclarations(tokens);
                for (const d of decls) {
                    if (d.kind === "method" || (d.kind === "variable" && d.container)) {
                        const item = new vscode.CompletionItem(
                            d.name,
                            d.kind === "method"
                                ? vscode.CompletionItemKind.Method
                                : vscode.CompletionItemKind.Field
                        );
                        item.detail = `${declKindLabel(d.kind)} ${d.name}`;
                        items.push(item);
                    }
                }
            }

            const table = TYPE_METHODS[receiver] ?? MODULES[receiver];
            if (table) {
                for (const entry of table) {
                    const item = new vscode.CompletionItem(entry.label, vscode.CompletionItemKind.Method);
                    item.detail = entry.detail;
                    if (entry.doc) {
                        item.documentation = new vscode.MarkdownString(entry.doc);
                    }
                    item.insertText = entry.label;
                    items.push(item);
                }
            }
            if (items.length > 0) {
                return items;
            }
            // 未知接收者：合并所有方法名
            const seen = new Set<string>();
            for (const name of TYPE_NAMES) {
                for (const entry of TYPE_METHODS[name]) {
                    if (!seen.has(entry.label)) {
                        seen.add(entry.label);
                        const item = new vscode.CompletionItem(entry.label, vscode.CompletionItemKind.Method);
                        item.detail = entry.detail;
                        item.insertText = entry.label;
                        items.push(item);
                    }
                }
            }
            return items;
        }

        const items: vscode.CompletionItem[] = [];

        // 当前文档声明的符号
        for (const d of collectDeclarations(tokens)) {
            const kind = d.kind === "function" ? vscode.CompletionItemKind.Function
                : d.kind === "method" ? vscode.CompletionItemKind.Method
                : d.kind === "class" || d.kind === "interface" || d.kind === "enum" || d.kind === "struct"
                    ? vscode.CompletionItemKind.Class
                    : vscode.CompletionItemKind.Variable;
            const item = new vscode.CompletionItem(d.name, kind);
            item.detail = `${declKindLabel(d.kind)} ${d.name}` + (d.container ? ` (${d.container})` : "");
            item.sortText = "0_" + d.name; // 文档符号排在前面
            items.push(item);
        }

        // 局部变量 / 参数（按光标位置过滤）
        for (const local of collectLocals(tokens, offset)) {
            const item = new vscode.CompletionItem(local.name, vscode.CompletionItemKind.Variable);
            item.detail = `${declKindLabel(local.kind)} ${local.name}`;
            item.sortText = "0_" + local.name;
            items.push(item);
        }

        // 关键字、类型、全局函数、模块名
        for (const kw of KEYWORDS) {
            const item = new vscode.CompletionItem(kw.label, vscode.CompletionItemKind.Keyword);
            item.detail = kw.detail;
            item.sortText = "5_" + kw.label;
            items.push(item);
        }
        for (const ty of TYPES) {
            const item = new vscode.CompletionItem(ty.label, vscode.CompletionItemKind.Class);
            item.detail = ty.detail;
            item.sortText = "4_" + ty.label;
            items.push(item);
        }
        for (const fn of GLOBALS) {
            const item = new vscode.CompletionItem(fn.label, vscode.CompletionItemKind.Function);
            item.detail = fn.detail;
            item.insertText = fn.label;
            item.sortText = "3_" + fn.label;
            items.push(item);
        }
        for (const name of MODULE_NAMES) {
            const item = new vscode.CompletionItem(name, vscode.CompletionItemKind.Module);
            item.detail = "命名空间 / 包";
            item.sortText = "2_" + name;
            items.push(item);
        }

        return items;
    }
}

// ---------------------------------------------------------------- Rename

export class YiRenameProvider implements vscode.RenameProvider {
    provideRenameEdits(
        document: vscode.TextDocument,
        position: vscode.Position,
        newName: string
    ): vscode.WorkspaceEdit | undefined {
        const offset = document.offsetAt(position);
        const { tokens } = new Lexer(document.getText()).scan();
        const word = findWordAt(tokens, offset);
        if (!word) {
            return undefined;
        }
        const refs = findReferences(tokens, word.token.text);
        if (refs.length === 0) {
            return undefined;
        }
        const edit = new vscode.WorkspaceEdit();
        for (const ref of refs) {
            edit.replace(document.uri, rangeOf(document, ref.start, ref.end), newName);
        }
        return edit;
    }
}

// ---------------------------------------------------------------- References

export class YiReferenceProvider implements vscode.ReferenceProvider {
    provideReferences(
        document: vscode.TextDocument,
        position: vscode.Position
    ): vscode.Location[] {
        const offset = document.offsetAt(position);
        const { tokens } = new Lexer(document.getText()).scan();
        const word = findWordAt(tokens, offset);
        if (!word) {
            return [];
        }
        return findReferences(tokens, word.token.text).map(
            (ref) => new vscode.Location(document.uri, rangeOf(document, ref.start, ref.end))
        );
    }
}

// ---------------------------------------------------------------- 代码片段

export const SNIPPETS: vscode.CompletionItem[] = [
    snippet("function", "function ${1:name}(${2:args}): ${3:int} {\n\t$0\n}", "函数（省略返回类型即无返回值）"),
    snippet("variadic function", "function ${1:name}(...${2:args}: ${3:int}): ${4:int} {\n\t$0\n}", "可变参数函数"),
    snippet("override function", "override function ${1:name}(${2:args}): ${3:int} {\n\t$0\n}", "重写父类方法"),
    snippet("lambda", "function(${1:v}: ${2:int}): ${3:int} {\n\treturn $0\n}", "闭包 / 函数值"),
    snippet("async function", "async function ${1:name}(${2:args}): ${3:int} {\n\t$0\n}", "异步函数（保留关键字）"),
    snippet("class", "class ${1:Name} {\n\t$0\n}", "类"),
    snippet("class implements", "class ${1:Name} implements ${2:Interface} {\n\t$0\n}", "实现接口的类"),
    snippet("interface", "interface ${1:Name} {\n\t$0\n}", "接口"),
    snippet("interface extends", "interface ${1:Name} extends ${2:Base} {\n\t$0\n}", "接口聚合"),
    snippet("for", "for ${1:i} in ${2:0..10} {\n\t$0\n}", "for 循环"),
    snippet("while", "while ${1:cond} {\n\t$0\n}", "while 循环"),
    snippet("if", "if ${1:cond} {\n\t$0\n}", "if 语句"),
    snippet("test", "test \"${1:描述}\" {\n\t$0\n}", "测试块"),
    snippet("try", "try {\n\t$1\n} catch (e: ${2:Error}) {\n\t$3\n} finally {\n\t$0\n}", "异常处理"),
    snippet("init", "function init() {\n\t$0\n}", "模块初始化函数"),
    snippet("deinit", "deinit() {\n\t$0\n}", "析构方法"),
    snippet("sizeof", "sizeof(${1:int})", "类型字节宽度"),
    snippet("main", "function main() {\n\t$0\n}", "main 函数")
];

function snippet(label: string, body: string, detail: string): vscode.CompletionItem {
    const item = new vscode.CompletionItem(label, vscode.CompletionItemKind.Snippet);
    item.detail = detail;
    item.insertText = new vscode.SnippetString(body);
    item.sortText = "1_" + label;
    return item;
}
