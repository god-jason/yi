import * as vscode from "vscode";
import * as path from "path";
import * as fs from "fs";
import { execFile } from "child_process";
import { checkBrackets, CompilerIssue, extractSymbols, parseCompilerOutput } from "./analyzer";
import { Lexer } from "./lexer";
import {
    SNIPPETS, YiDefinitionProvider, YiEnhancedCompletionProvider,
    YiHoverProvider, YiReferenceProvider, YiRenameProvider, YiSignatureHelpProvider
} from "./providers";

const DIAGNOSTICS = vscode.languages.createDiagnosticCollection("yi");
const timers = new Map<string, NodeJS.Timeout>();

function symbolKind(kind: string): vscode.SymbolKind {
    switch (kind) {
        case "function": return vscode.SymbolKind.Function;
        case "method": return vscode.SymbolKind.Method;
        case "class": return vscode.SymbolKind.Class;
        case "interface": return vscode.SymbolKind.Interface;
        case "enum": return vscode.SymbolKind.Enum;
        case "struct": return vscode.SymbolKind.Struct;
        case "variable": return vscode.SymbolKind.Variable;
        default: return vscode.SymbolKind.Event;
    }
}

class YiDocumentSymbolProvider implements vscode.DocumentSymbolProvider {
    provideDocumentSymbols(document: vscode.TextDocument): vscode.DocumentSymbol[] {
        const { tokens } = new Lexer(document.getText()).scan();
        return extractSymbols(tokens).map((sym) => {
            const range = new vscode.Range(
                document.positionAt(sym.start),
                document.positionAt(sym.end)
            );
            const selection = new vscode.Range(
                document.positionAt(sym.nameStart),
                document.positionAt(sym.nameEnd)
            );
            const result = new vscode.DocumentSymbol(sym.name, sym.kind, symbolKind(sym.kind), range, selection);
            result.children = sym.children.map((child) => {
                const cr = new vscode.Range(
                    document.positionAt(child.start),
                    document.positionAt(child.end)
                );
                const cs = new vscode.Range(
                    document.positionAt(child.nameStart),
                    document.positionAt(child.nameEnd)
                );
                return new vscode.DocumentSymbol(
                    child.name, child.kind, symbolKind(child.kind), cr, cs
                );
            });
            return result;
        });
    }
}

function rangeOf(document: vscode.TextDocument, start: number, end: number): vscode.Range {
    return new vscode.Range(document.positionAt(start), document.positionAt(end));
}

function internalIssues(document: vscode.TextDocument): vscode.Diagnostic[] {
    const { tokens, issues } = new Lexer(document.getText()).scan();
    const result = issues.map((issue) => {
        const d = new vscode.Diagnostic(
            rangeOf(document, issue.start, issue.end),
            issue.message + " (" + issue.code + ")",
            vscode.DiagnosticSeverity.Error
        );
        d.source = "YI 语法分析";
        d.code = issue.code;
        return d;
    });
    for (const issue of checkBrackets(tokens)) {
        const d = new vscode.Diagnostic(
            rangeOf(document, issue.start, issue.end),
            issue.message + " (" + issue.code + ")",
            vscode.DiagnosticSeverity.Error
        );
        d.source = "YI 语法分析";
        d.code = issue.code;
        result.push(d);
    }
    return result;
}

function compilerIssues(
    document: vscode.TextDocument,
    issues: CompilerIssue[]
): vscode.Diagnostic[] {
    return issues.map((issue) => {
        const line = Math.min(document.lineCount - 1, Math.max(0, issue.line - 1));
        const lineText = document.lineAt(line).text;
        const start = Math.min(Math.max(0, issue.character - 1), lineText.length);
        const end = Math.min(lineText.length, start + 1);
        const d = new vscode.Diagnostic(
            new vscode.Range(line, start, line, end),
            issue.message,
            issue.severity === "error"
                ? vscode.DiagnosticSeverity.Error
                : vscode.DiagnosticSeverity.Warning
        );
        d.source = "YI 编译器";
        d.code = issue.code;
        return d;
    });
}

function checkDocument(document: vscode.TextDocument): void {
    if (document.languageId !== "yi") {
        return;
    }
    const cfg = vscode.workspace.getConfiguration("yi");
    const diagnostics: vscode.Diagnostic[] = [];

    if (cfg.get<boolean>("showInternalDiagnostics", true)) {
        diagnostics.push(...internalIssues(document));
    }

    DIAGNOSTICS.set(document.uri, diagnostics);

    if (!cfg.get<boolean>("enableCompilerDiagnostics", true)) {
        return;
    }

    const root = vscode.workspace.workspaceFolders?.[0]?.uri.fsPath;
    if (!root) {
        return;
    }
    const configured = cfg.get<string>("compilerPath", "bin/y.exe");
    const compiler = path.isAbsolute(configured) ? configured : path.join(root, configured);
    if (!fs.existsSync(compiler)) {
        return;
    }

    const version = document.version;
    const timeout = cfg.get<number>("compilerTimeoutMs", 5000);
    execFile(
        compiler,
        ["--emit=check", document.fileName],
        { cwd: root, timeout, encoding: "utf8" },
        (error, stdout, stderr) => {
            if (document.version !== version || document.isClosed) {
                return;
            }
            const output = String(stdout || "") + "\n" + String(stderr || "");
            const parsed = parseCompilerOutput(output, path.basename(document.fileName));
            const current = cfg.get<boolean>("showInternalDiagnostics", true)
                ? internalIssues(document)
                : [];
            DIAGNOSTICS.set(document.uri, current.concat(compilerIssues(document, parsed)));
            if (error && parsed.length === 0 && !output.trim()) {
                // 编译器无法启动时不覆盖已有诊断
                return;
            }
        }
    );
}

function schedule(document: vscode.TextDocument): void {
    const key = document.uri.toString();
    const previous = timers.get(key);
    if (previous) {
        clearTimeout(previous);
    }
    const cfg = vscode.workspace.getConfiguration("yi");
    const delay = cfg.get<number>("diagnosticsDelayMs", 300);
    timers.set(key, setTimeout(() => {
        timers.delete(key);
        checkDocument(document);
    }, delay));
}

export function activate(context: vscode.ExtensionContext): void {
    context.subscriptions.push(DIAGNOSTICS);

    context.subscriptions.push(
        vscode.languages.registerCompletionItemProvider(
            "yi", new YiEnhancedCompletionProvider(), "."
        )
    );
    context.subscriptions.push(
        vscode.languages.registerCompletionItemProvider("yi", {
            provideCompletionItems: () => SNIPPETS
        })
    );
    context.subscriptions.push(
        vscode.languages.registerDocumentSymbolProvider("yi", new YiDocumentSymbolProvider())
    );
    context.subscriptions.push(
        vscode.languages.registerHoverProvider("yi", new YiHoverProvider())
    );
    context.subscriptions.push(
        vscode.languages.registerDefinitionProvider("yi", new YiDefinitionProvider())
    );
    context.subscriptions.push(
        vscode.languages.registerSignatureHelpProvider(
            "yi", new YiSignatureHelpProvider(), "(", ","
        )
    );
    context.subscriptions.push(
        vscode.languages.registerRenameProvider("yi", new YiRenameProvider())
    );
    context.subscriptions.push(
        vscode.languages.registerReferenceProvider("yi", new YiReferenceProvider())
    );

    context.subscriptions.push(
        vscode.workspace.onDidOpenTextDocument((doc) => schedule(doc)),
        vscode.workspace.onDidChangeTextDocument((e) => schedule(e.document)),
        vscode.workspace.onDidSaveTextDocument((doc) => schedule(doc)),
        vscode.workspace.onDidCloseTextDocument((doc) => {
            const key = doc.uri.toString();
            const timer = timers.get(key);
            if (timer) {
                clearTimeout(timer);
                timers.delete(key);
            }
            DIAGNOSTICS.delete(doc.uri);
        })
    );

    context.subscriptions.push(
        vscode.commands.registerCommand("yi.checkDocument", () => {
            const editor = vscode.window.activeTextEditor;
            if (editor) {
                checkDocument(editor.document);
            }
        })
    );

    for (const doc of vscode.workspace.textDocuments) {
        schedule(doc);
    }
}

export function deactivate(): void {
    for (const timer of timers.values()) {
        clearTimeout(timer);
    }
    timers.clear();
}
