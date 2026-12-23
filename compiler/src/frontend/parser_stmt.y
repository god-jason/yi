// ============================================================================
// compiler / frontend —— 语句解析
//
// 覆盖：块、局部变量（var/let/const/weak）、表达式语句、if/else、while、
//       C 风格 for、for-in、switch、return/break/continue、throw、
//       try/catch/finally、defer、using、unsafe。
//
// 与既有编译器一致的两个细节：
//   * return 只有在同一行跟随表达式时才带返回值（换行即视为无返回值）；
//   * for 支持三种写法：for x in e / for k, v in e / for var x in e。
//
// 语句之间用换行分隔，分号可选；因此这里不强制消费分号，只把空语句跳过。
// ============================================================================

class StmtParser implements StatementSource {
    var cursor: TokenCursor
    var exprParser: ExprParser
    var typeParser: TypeParser

    init(cursor: TokenCursor, expr_parser: ExprParser, type_parser: TypeParser) {
        this.cursor = cursor
        this.exprParser = expr_parser
        this.typeParser = type_parser
    }

    locationOf(token: Token): SourceLocation {
        if token == nil {
            return new SourceLocation(this.cursor.filePath, 1, 1, 0, 0)
        }
        return new SourceLocation(this.cursor.filePath, token.line, token.column, token.offset, token.length)
    }

    isVariableKeyword(): bool {
        return this.cursor.checkKeyword("var") || this.cursor.checkKeyword("let") ||
               this.cursor.checkKeyword("const")
    }

    /* 块：{ 语句* } */
    parseBlock(): BlockStmt {
        var open = this.cursor.current()
        var block = new BlockStmt(this.locationOf(open))
        if !this.cursor.expectOperator("{", "语句块") {
            return block
        }
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            var statement = this.parseStatement()
            if statement != nil {
                block.statements.add(statement)
            }
        }
        this.cursor.expectOperator("}", "语句块结束")
        return block
    }

    /* 局部变量声明，同时供 for 初始化与 using 复用。
     * 返回 StmtNode：普通声明是 VarDeclStmt，解构声明是 TupleVarDeclStmt。 */
    parseVarDeclaration(): StmtNode {
        var keyword = this.cursor.advance()
        /* 解构声明：var (a, b, c) = expr */
        if this.cursor.checkOperator("(") {
            this.cursor.advance()
            var names: Vector<string> = []
            while !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
                names.add(this.cursor.expectIdentifier("解构变量名"))
                if !this.cursor.matchOperator(",") {
                    break
                }
            }
            this.cursor.expectOperator(")", "解构变量列表")
            /* 类型标注（可选）当前只做语法接受，元素类型由初始化表达式推断 */
            if this.cursor.matchOperator(":") {
                this.typeParser.parseType()
            }
            this.cursor.expectOperator("=", "解构初始化")
            var tuple_initializer = this.exprParser.parseExpression()
            var tuple_decl = new TupleVarDeclStmt(this.locationOf(keyword), tuple_initializer)
            tuple_decl.names = names
            return tuple_decl
        }
        var name = this.cursor.expectIdentifier("变量名")
        var declared_type: TypeRefNode = nil
        var initializer: ExprNode = nil
        if this.cursor.matchOperator(":") {
            declared_type = this.typeParser.parseType()
        }
        if this.cursor.matchOperator("=") {
            initializer = this.exprParser.parseExpression()
        }
        var node = new VarDeclStmt(this.locationOf(keyword), name, declared_type, initializer)
        /* let / const 视为不可变；语义阶段对"不可变变量被赋值"报错 */
        node.isMutable = keyword.text == "var"
        return node
    }

    parseStatement(): StmtNode {
        var token = this.cursor.current()
        if token == nil || this.cursor.atEnd() {
            return nil
        }
        /* 空语句 */
        if this.cursor.matchOperator(";") {
            return nil
        }
        if this.cursor.checkOperator("{") {
            return this.parseBlock()
        }
        if this.isVariableKeyword() {
            return this.parseVarDeclaration()
        }
        if this.cursor.checkKeyword("weak") {
            var next = this.cursor.peek(1)
            if next != nil && (next.isKeyword("var") || next.isKeyword("let") || next.isKeyword("const")) {
                this.cursor.advance()
                var weak_decl = this.parseVarDeclaration()
                if weak_decl is VarDeclStmt {
                    var plain_decl = weak_decl as VarDeclStmt
                    plain_decl.isWeak = true
                }
                return weak_decl
            }
        }
        if this.cursor.checkKeyword("if") {
            return this.parseIfStatement()
        }
        if this.cursor.checkKeyword("while") {
            var keyword = this.cursor.advance()
            var condition = this.exprParser.parseExpression()
            var body = this.parseBlock()
            return new WhileStmt(this.locationOf(keyword), condition, body)
        }
        if this.cursor.checkKeyword("for") {
            return this.parseForStatement()
        }
        if this.cursor.checkKeyword("switch") {
            return this.parseSwitchStatement()
        }
        if this.cursor.checkKeyword("return") {
            var keyword_ret = this.cursor.advance()
            var value: ExprNode = nil
            /* 换行/块结束表示无返回值 */
            if !this.cursor.checkOperator("}") && !this.cursor.atEnd() && !this.cursor.startsNewLine() {
                value = this.exprParser.parseExpression()
            }
            return new ReturnStmt(this.locationOf(keyword_ret), value)
        }
        if this.cursor.checkKeyword("break") {
            var keyword_break = this.cursor.advance()
            return new BreakStmt(this.locationOf(keyword_break))
        }
        if this.cursor.checkKeyword("continue") {
            var keyword_continue = this.cursor.advance()
            return new ContinueStmt(this.locationOf(keyword_continue))
        }
        if this.cursor.checkKeyword("throw") {
            var keyword_throw = this.cursor.advance()
            var thrown = this.exprParser.parseExpression()
            return new ThrowStmt(this.locationOf(keyword_throw), thrown)
        }
        if this.cursor.checkKeyword("try") {
            return this.parseTryStatement()
        }
        if this.cursor.checkKeyword("defer") {
            return this.parseDeferStatement()
        }
        if this.cursor.checkKeyword("using") {
            return this.parseUsingStatement()
        }
        if this.cursor.checkKeyword("unsafe") {
            var keyword_unsafe = this.cursor.advance()
            var body_unsafe = this.parseBlock()
            return new UnsafeStmt(this.locationOf(keyword_unsafe), body_unsafe)
        }
        if this.cursor.checkKeyword("test") {
            this.cursor.error("P0010", "test 声明只能出现在顶层")
            this.cursor.advance()
            if this.cursor.current() != nil && this.cursor.current().tag == TokenTag.TtString {
                this.cursor.advance()
            }
            this.parseBlock()
            return nil
        }
        /* 表达式语句（含赋值） */
        var expression = this.exprParser.parseExpression()
        return new ExprStmt(this.locationOf(token), expression)
    }

    parseIfStatement(): StmtNode {
        var keyword = this.cursor.advance()
        var condition = this.exprParser.parseExpression()
        var then_branch = this.parseBlock()
        var else_branch: StmtNode = nil
        if this.cursor.matchKeyword("else") {
            if this.cursor.checkKeyword("if") {
                else_branch = this.parseIfStatement()
            } else {
                else_branch = this.parseBlock()
            }
        }
        return new IfStmt(this.locationOf(keyword), condition, then_branch, else_branch)
    }

    /* for 的三种形态判定，避免先解析表达式再回退。 */
    parseForStatement(): StmtNode {
        var keyword = this.cursor.advance()
        /* for x in e */
        if this.cursor.isIdentifier() && this.cursor.peek(1) != nil &&
           this.cursor.peek(1).isKeyword("in") {
            var value_name = this.cursor.advance().text
            this.cursor.advance()
            var iterable = this.exprParser.parseExpression()
            var body = this.parseBlock()
            return new ForeachStmt(this.locationOf(keyword), "", value_name, iterable, body)
        }
        /* for k, v in e */
        if this.cursor.isIdentifier() && this.cursor.peek(1) != nil &&
           this.cursor.peek(1).isOperator(",") && this.cursor.peek(2) != nil &&
           this.cursor.peek(2).tag == TokenTag.TtIdentifier && this.cursor.peek(3) != nil &&
           this.cursor.peek(3).isKeyword("in") {
            var key_name = this.cursor.advance().text
            this.cursor.advance()
            var value_name2 = this.cursor.advance().text
            this.cursor.advance()
            var iterable2 = this.exprParser.parseExpression()
            var body2 = this.parseBlock()
            return new ForeachStmt(this.locationOf(keyword), key_name, value_name2, iterable2, body2)
        }
        /* for var x in e */
        if this.isVariableKeyword() && this.cursor.peek(1) != nil &&
           this.cursor.peek(1).tag == TokenTag.TtIdentifier && this.cursor.peek(2) != nil &&
           this.cursor.peek(2).isKeyword("in") {
            this.cursor.advance()
            var iteration_name = this.cursor.advance().text
            this.cursor.advance()
            var iterable3 = this.exprParser.parseExpression()
            var body3 = this.parseBlock()
            return new ForeachStmt(this.locationOf(keyword), "", iteration_name, iterable3, body3)
        }
        /* C 风格 for */
        var initializer: StmtNode = nil
        if !this.cursor.checkOperator(";") {
            if this.isVariableKeyword() {
                initializer = this.parseVarDeclaration()
            } else {
                var init_token = this.cursor.current()
                initializer = new ExprStmt(this.locationOf(init_token),
                                           this.exprParser.parseExpression())
            }
        }
        this.cursor.expectOperator(";", "for 头部")
        var condition: ExprNode = nil
        if !this.cursor.checkOperator(";") {
            condition = this.exprParser.parseExpression()
        }
        this.cursor.expectOperator(";", "for 头部")
        var update: ExprNode = nil
        if !this.cursor.checkOperator("{") {
            update = this.exprParser.parseExpression()
        }
        var for_body = this.parseBlock()
        return new ForStmt(this.locationOf(keyword), initializer, condition, update, for_body)
    }

    parseSwitchStatement(): StmtNode {
        var keyword = this.cursor.advance()
        var subject = this.exprParser.parseExpression()
        this.cursor.expectOperator("{", "switch 体")
        var cases: Vector<SwitchCaseNode> = []
        var default_body: BlockStmt = nil
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            if this.cursor.checkKeyword("case") {
                var case_token = this.cursor.advance()
                var case_node = new SwitchCaseNode(this.locationOf(case_token),
                                                   new BlockStmt(this.locationOf(case_token)))
                case_node.values.add(this.exprParser.parseExpression())
                while this.cursor.matchOperator(",") {
                    case_node.values.add(this.exprParser.parseExpression())
                }
                this.cursor.expectOperator(":", "case 分隔")
                while !this.cursor.atEnd() && !this.cursor.checkOperator("}") &&
                      !this.cursor.checkKeyword("case") && !this.cursor.checkKeyword("default") {
                    var statement = this.parseStatement()
                    if statement != nil {
                        case_node.body.statements.add(statement)
                    }
                }
                cases.add(case_node)
                continue
            }
            if this.cursor.checkKeyword("default") {
                var default_token = this.cursor.advance()
                this.cursor.matchOperator(":")
                var default_block = new BlockStmt(this.locationOf(default_token))
                while !this.cursor.atEnd() && !this.cursor.checkOperator("}") &&
                      !this.cursor.checkKeyword("case") && !this.cursor.checkKeyword("default") {
                    var statement_default = this.parseStatement()
                    if statement_default != nil {
                        default_block.statements.add(statement_default)
                    }
                }
                default_body = default_block
                continue
            }
            if this.cursor.matchOperator(";") {
                continue
            }
            this.cursor.error("P0011", "switch 体中只允许 case / default")
            this.cursor.synchronizeStatement()
        }
        this.cursor.expectOperator("}", "switch 体结束")
        var node = new SwitchStmt(this.locationOf(keyword), subject, default_body)
        node.cases = cases
        return node
    }

    parseTryStatement(): StmtNode {
        var keyword = this.cursor.advance()
        var try_body = this.parseBlock()
        var node = new TryStmt(this.locationOf(keyword), try_body, nil)
        while this.cursor.checkKeyword("catch") {
            var catch_token = this.cursor.advance()
            var error_type: TypeRefNode = nil
            var variable_name = ""
            /* catch (e: Error) 与裸 catch 都接受 */
            if this.cursor.matchOperator("(") {
                variable_name = this.cursor.expectIdentifier("异常变量名")
                if this.cursor.matchOperator(":") {
                    error_type = this.typeParser.parseType()
                }
                this.cursor.expectOperator(")", "catch 参数")
            }
            var catch_body = this.parseBlock()
            node.catches.add(new CatchClauseNode(this.locationOf(catch_token), error_type,
                                                 variable_name, catch_body))
        }
        if this.cursor.matchKeyword("finally") {
            node.finallyBody = this.parseBlock()
        }
        return node
    }

    parseDeferStatement(): StmtNode {
        var keyword = this.cursor.advance()
        var body: StmtNode = nil
        if this.cursor.checkOperator("{") {
            body = this.parseBlock()
        } else {
            body = new ExprStmt(this.locationOf(keyword), this.exprParser.parseExpression())
        }
        return new DeferStmt(this.locationOf(keyword), body)
    }

    parseUsingStatement(): StmtNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("资源名")
        var declared_type: TypeRefNode = nil
        if this.cursor.matchOperator(":") {
            declared_type = this.typeParser.parseType()
        }
        this.cursor.expectOperator("=", "using 初始化")
        var initializer = this.exprParser.parseExpression()
        var declaration = new VarDeclStmt(this.locationOf(keyword), name, declared_type, initializer)
        /* 块可以省略：`using r = open()` 与 defer 同义，资源在所在作用域结束时清理。 */
        var body: BlockStmt = nil
        if this.cursor.checkOperator("{") {
            body = this.parseBlock()
        }
        return new UsingStmt(this.locationOf(keyword), declaration, body)
    }
}
