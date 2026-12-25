// ============================================================================
// compiler / frontend —— 语法分析门面
//
// 把四个子解析器组装起来，并负责注入它们之间的依赖：
//   TokenCursor ──┬── TypeParser
//                 ├── ExprParser（依赖 TypeParser；lambda 体通过 StatementSource 回调）
//                 ├── StmtParser（实现 StatementSource；依赖 ExprParser + TypeParser）
//                 └── DeclParser（依赖上述三者）
//
// 这样每个解析器都可以独立构造与测试，单个文件也不会膨胀（旧实现是 1600 行单类）。
// ============================================================================

import "common" { DiagnosticSink, SourceFile, StringPool }

export class Parser {
    var cursor: TokenCursor
    var typeParser: TypeParser
    var exprParser: ExprParser
    var stmtParser: StmtParser
    var declParser: DeclParser
    var bag: DiagnosticSink
    var pool: StringPool

    init(source: SourceFile, bag: DiagnosticSink, pool: StringPool) {
        var tokens = Lexer.scan(source, bag, pool)
        this.bag = bag
        this.pool = pool
        this.cursor = new TokenCursor(tokens, bag, source.path)
        this.typeParser = new TypeParser(this.cursor)
        this.exprParser = new ExprParser(this.cursor, this.typeParser)
        this.stmtParser = new StmtParser(this.cursor, this.exprParser, this.typeParser)
        /* 打破循环：表达式解析 lambda 体时通过接口回到语句解析 */
        this.exprParser.statementSource = this.stmtParser
        this.declParser = new DeclParser(this.cursor, this.stmtParser,
                                         this.exprParser, this.typeParser)
    }

    /* 便捷入口：一个源文件 → 一个 ProgramDeclNode。 */
    static parseSource(source: SourceFile, bag: DiagnosticSink, pool: StringPool): ProgramDeclNode {
        var parser = new Parser(source, bag, pool)
        return parser.parse()
    }

    parse(): ProgramDeclNode {
        return this.declParser.parseProgram()
    }
}
