// ============================================================================
// compiler / frontend —— 表达式解析
//
// 优先级爬升（precedence climbing），优先级与既有编译器保持一致：
//   || 1, && 2, | 3, ^ 4, & 5, 相等/is/as 6, 关系 7, 移位 8, 加减 9, 乘除 10
// 比二元运算更低的是：三元（?:）→ 赋值（右结合）。
//
// 两个必须保留的历史细节：
//   1) 词法不合并 ">>" / "<<"，因此这里用"相邻两个相同符号"组合成移位运算；
//      这样 Vector<Vector<int>> 的嵌套泛型才能由类型解析器逐个消费 '>'。
//   2) 行首的 '*' 视为解引用而不是续行乘法：
//          var p = &x
//          *p = 99
//      否则会解析成 &x * p。
//
// lambda 的函数体需要语句解析，而语句解析又依赖表达式解析。这里用
// StatementSource 接口打破循环：由外层 Parser 在构造完成后注入 StmtParser。
// ============================================================================

/* 语句解析契约：表达式解析器只需要"解析一个块"这一项能力。 */
import "common" { SourceLocation }

export interface StatementSource {
    parseBlock(): BlockStmt
}

export class ExprParser {
    var cursor: TokenCursor
    var typeParser: TypeParser
    var statementSource: StatementSource = nil

    init(cursor: TokenCursor, type_parser: TypeParser) {
        this.cursor = cursor
        this.typeParser = type_parser
        this.statementSource = nil
    }

    locationOf(token: Token): SourceLocation {
        if token == nil {
            return new SourceLocation(this.cursor.filePath, 1, 1, 0, 0)
        }
        return new SourceLocation(this.cursor.filePath, token.line, token.column, token.offset, token.length)
    }

    static isAssignmentOperator(op: string): bool {
        if op == "=" || op == "+=" || op == "-=" {
            return true
        }
        if op == "*=" || op == "/=" || op == "%=" {
            return true
        }
        if op == "&=" || op == "|=" || op == "^=" {
            return true
        }
        return false
    }

    /* 表达式入口：赋值层（右结合）。 */
    parseExpression(): ExprNode {
        var left = this.parseTernary()
        var token = this.cursor.current()
        if token != nil && token.tag == TokenTag.TtOperator &&
           ExprParser.isAssignmentOperator(token.text) {
            this.cursor.advance()
            var value = this.parseExpression()
            return new AssignExpr(this.locationOf(token), token.text, left, value)
        }
        return left
    }

    /* 三元：比二元运算低一级。 */
    parseTernary(): ExprNode {
        var condition = this.parseBinary(1)
        if this.cursor.checkOperator("?") {
            var token = this.cursor.advance()
            var then_expr = this.parseExpression()
            this.cursor.expectOperator(":", "三元表达式")
            var else_expr = this.parseExpression()
            return new TernaryExpr(this.locationOf(token), condition, then_expr, else_expr)
        }
        return condition
    }

    /* 运算符优先级；0 表示不是二元运算符。 */
    precedenceOf(op: string): int {
        if op == "||" {
            return 1
        }
        if op == "&&" {
            return 2
        }
        if op == "|" {
            return 3
        }
        if op == "^" {
            return 4
        }
        if op == "&" {
            return 5
        }
        if op == "==" || op == "!=" {
            return 6
        }
        if op == "<" || op == "<=" || op == ">" || op == ">=" {
            return 7
        }
        if op == "<<" || op == ">>" {
            return 8
        }
        if op == "+" || op == "-" {
            return 9
        }
        if op == "*" || op == "/" || op == "%" {
            return 10
        }
        return 0
    }

    /* 当前位置的二元运算符；相邻的 < < 或 > > 组合成移位。 */
    binaryOperatorAt(): string {
        var token = this.cursor.current()
        if token == nil || token.tag != TokenTag.TtOperator {
            return ""
        }
        var op = token.text
        if op == ">" || op == "<" {
            var next = this.cursor.peek(1)
            if next != nil && next.tag == TokenTag.TtOperator && next.text == op {
                return op + op
            }
        }
        return op
    }

    parseBinary(min_precedence: int): ExprNode {
        var left = this.parseUnary()
        while true {
            /* is / as 与相等运算同优先级 */
            if min_precedence <= 6 && (this.cursor.checkKeyword("is") || this.cursor.checkKeyword("as")) {
                var keyword = this.cursor.advance()
                var target_type = this.typeParser.parseType()
                if keyword.text == "is" {
                    left = new IsExpr(this.locationOf(keyword), left, target_type)
                } else {
                    left = new AsExpr(this.locationOf(keyword), left, target_type)
                }
                continue
            }
            var op = this.binaryOperatorAt()
            var precedence = this.precedenceOf(op)
            if precedence == 0 || precedence < min_precedence {
                break
            }
            /* 行首的 '*' 是解引用，不并成乘法 */
            if op == "*" && this.cursor.startsNewLine() {
                break
            }
            var token = this.cursor.advance()
            if op == ">>" || op == "<<" {
                /* 组合运算符消耗了两个字符，需要再前进一个 token */
                this.cursor.advance()
            }
            var right = this.parseBinary(precedence + 1)
            left = new BinaryExpr(this.locationOf(token), op, left, right)
        }
        return left
    }

    parseUnary(): ExprNode {
        var token = this.cursor.current()
        if token == nil {
            return new NilLiteralExpr(new SourceLocation(this.cursor.filePath, 1, 1, 0, 0))
        }
        /* async/await 语法保留但未实现：报错后按普通表达式继续，避免级联错误 */
        if token.isKeyword("await") {
            this.cursor.advance()
            this.cursor.errorAt(token, "P0004", "async/await 尚未实现（请按普通阻塞调用书写）")
            return this.parseUnary()
        }
        if token.isOperator("-") || token.isOperator("!") || token.isOperator("~") ||
           token.isOperator("+") {
            this.cursor.advance()
            var operand = this.parseUnary()
            return new UnaryExpr(this.locationOf(token), token.text, operand)
        }
        if token.isOperator("&") {
            this.cursor.advance()
            var operand_addr = this.parseUnary()
            return new AddressOfExpr(this.locationOf(token), operand_addr)
        }
        if token.isOperator("*") {
            this.cursor.advance()
            var operand_deref = this.parseUnary()
            return new DereferenceExpr(this.locationOf(token), operand_deref)
        }
        if token.isOperator("++") || token.isOperator("--") {
            this.cursor.advance()
            var operand_inc = this.parseUnary()
            return new PrefixIncDecExpr(this.locationOf(token), token.text, operand_inc)
        }
        return this.parsePostfix()
    }

    parsePostfix(): ExprNode {
        var expression = this.parsePrimary()
        while true {
            if this.cursor.checkOperator(".") {
                var dot = this.cursor.advance()
                var member_name = ""
                var member_token = this.cursor.current()
                if member_token != nil &&
                   (member_token.tag == TokenTag.TtIdentifier || member_token.tag == TokenTag.TtKeyword) {
                    member_name = member_token.text
                    this.cursor.advance()
                } else {
                    this.cursor.errorExpected("成员名")
                }
                expression = new MemberExpr(this.locationOf(dot), expression, member_name)
                continue
            }
            if this.cursor.checkOperator("(") {
                var open = this.cursor.current()
                var arguments_list = this.parseArguments()
                var call = new CallExpr(this.locationOf(open), expression)
                call.arguments = arguments_list
                expression = call
                continue
            }
            if this.cursor.checkOperator("[") {
                var bracket = this.cursor.advance()
                var index_expr = this.parseExpression()
                this.cursor.expectOperator("]", "下标")
                expression = new IndexExpr(this.locationOf(bracket), expression, index_expr)
                continue
            }
            if this.cursor.checkOperator("++") || this.cursor.checkOperator("--") {
                var post_token = this.cursor.advance()
                expression = new PostfixIncDecExpr(this.locationOf(post_token), post_token.text, expression)
                continue
            }
            break
        }
        return expression
    }

    /* 结构体字面量：`Type { field: value, ... }`（不支持按位置省略字段名） */
    parseStructLiteral(): ExprNode {
        var type_token = this.cursor.advance()
        var literal = new StructLiteralExpr(this.locationOf(type_token), type_token.text)
        this.cursor.expectOperator("{", "结构体字面量")
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            var name_token = this.cursor.current()
            var field_name = ""
            if name_token != nil &&
               (name_token.tag == TokenTag.TtIdentifier || name_token.tag == TokenTag.TtKeyword) {
                field_name = this.cursor.advance().text
            } else {
                this.cursor.errorExpected("字段名")
            }
            this.cursor.expectOperator(":", "字段值")
            var field_value = this.parseExpression()
            literal.fields.push(new ArgumentNode(this.locationOf(name_token), field_name, field_value))
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator("}", "结构体字面量结束")
        return literal
    }

    parseArguments(): Vector<ArgumentNode> {
        var arguments_list: Vector<ArgumentNode> = []
        this.cursor.expectOperator("(", "实参列表")
        while !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
            var token = this.cursor.current()
            /* 命名实参：name: value */
            if token != nil && token.tag == TokenTag.TtIdentifier &&
               this.cursor.peek(1) != nil && this.cursor.peek(1).isOperator(":") {
                var name = this.cursor.advance().text
                this.cursor.advance()
                var value = this.parseExpression()
                arguments_list.push(new ArgumentNode(this.locationOf(token), name, value))
            } else {
                var value_pos = this.parseExpression()
                arguments_list.push(new ArgumentNode(this.locationOf(token), "", value_pos))
            }
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator(")", "实参列表结束")
        return arguments_list
    }

    /* lambda 参数：只写形参名，类型由调用上下文自动推导。 */
    parseLambdaParameters(): Vector<ParameterNode> {
        var parameters: Vector<ParameterNode> = []
        this.cursor.expectOperator("(", "lambda 参数列表")
        while !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
            var token = this.cursor.current()
            var name = this.cursor.expectIdentifier("参数名")
            if this.cursor.matchOperator(":") {
                this.cursor.errorAt(token, "P0006", "lambda 参数不能声明类型，由调用上下文自动推导")
                if !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
                    this.typeParser.parseType()
                }
            }
            parameters.push(new ParameterNode(this.locationOf(token), name, nil, nil))
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator(")", "lambda 参数列表结束")
        return parameters
    }

    /* 判断 "(" 后面是否是一个强转目标（白名单 + 必须匹配 ')'）。 */
    tryParseCast(): ExprNode {
        var open = this.cursor.current()
        var next = this.cursor.peek(1)
        if next == nil {
            return nil
        }
        var candidate = next.text
        if !TypeParser.isCastTypeName(candidate) {
            return nil
        }
        var mark = this.cursor.save()
        this.cursor.advance()
        var target_type = this.typeParser.parseType()
        if !this.cursor.checkOperator(")") {
            this.cursor.restore(mark)
            return nil
        }
        this.cursor.advance()
        var operand = this.parseUnary()
        return new CastExpr(this.locationOf(open), target_type, operand)
    }

    parsePrimary(): ExprNode {
        var token = this.cursor.current()
        if token == nil {
            return new NilLiteralExpr(new SourceLocation(this.cursor.filePath, 1, 1, 0, 0))
        }

        /* sizeof(T) */
        if token.tag == TokenTag.TtIdentifier && token.text == "sizeof" &&
           this.cursor.peek(1) != nil && this.cursor.peek(1).isOperator("(") {
            this.cursor.advance()
            this.cursor.advance()
            var target_type = this.typeParser.parseType()
            this.cursor.expectOperator(")", "sizeof 参数")
            return new SizeofExpr(this.locationOf(token), target_type)
        }

        if token.tag == TokenTag.TtInteger {
            this.cursor.advance()
            return new IntLiteralExpr(this.locationOf(token), token.intValue)
        }
        if token.tag == TokenTag.TtFloat {
            this.cursor.advance()
            return new FloatLiteralExpr(this.locationOf(token), token.floatValue)
        }
        if token.tag == TokenTag.TtString {
            this.cursor.advance()
            return new StringLiteralExpr(this.locationOf(token), token.text)
        }
        if token.tag == TokenTag.TtCharacter {
            this.cursor.advance()
            return new CharacterLiteralExpr(this.locationOf(token), token.intValue)
        }
        if token.isKeyword("true") || token.isKeyword("false") {
            this.cursor.advance()
            return new BoolLiteralExpr(this.locationOf(token), token.text == "true")
        }
        if token.isKeyword("nil") {
            this.cursor.advance()
            return new NilLiteralExpr(this.locationOf(token))
        }
        if token.isKeyword("this") {
            this.cursor.advance()
            return new ThisExpr(this.locationOf(token))
        }
        if token.isKeyword("super") {
            this.cursor.advance()
            return new SuperExpr(this.locationOf(token))
        }
        if token.isKeyword("new") {
            return this.parseNewExpression()
        }
        if token.isOperator("(") {
            var lambda = this.tryParseLambda()
            if lambda != nil {
                return lambda
            }
            var cast = this.tryParseCast()
            if cast != nil {
                return cast
            }
            this.cursor.advance()
            var inner = this.parseExpression()
            this.cursor.expectOperator(")", "括号表达式")
            return inner
        }
        if token.isOperator("[") {
            return this.parseArrayLiteral()
        }
        if token.isOperator("{") {
            return this.parseMapLiteral()
        }
        if token.tag == TokenTag.TtIdentifier {
            /* 结构体字面量 `Vec3 { x: 1.0, y: 2.0 }`：只有
             * "标识符 { (标识符|关键字) :" 这个形状才按字面量解析，
             * 其它情况（if flag { ... }）仍是普通标识符。 */
            var brace_token = this.cursor.peek(1)
            var name_token = this.cursor.peek(2)
            var colon_token = this.cursor.peek(3)
            if brace_token != nil && brace_token.isOperator("{") &&
               name_token != nil &&
               (name_token.tag == TokenTag.TtIdentifier || name_token.tag == TokenTag.TtKeyword) &&
               colon_token != nil && colon_token.isOperator(":") {
                return this.parseStructLiteral()
            }
            this.cursor.advance()
            return new IdentifierExpr(this.locationOf(token), token.text)
        }

        this.cursor.errorAt(token, "P0006", "无法解析的表达式起始 " + token.describe())
        if !this.cursor.atEnd() {
            this.cursor.advance()
        }
        return new NilLiteralExpr(this.locationOf(token))
    }

    /* new T(args) / new T[](n) / new T[n] */
    parseNewExpression(): ExprNode {
        var keyword = this.cursor.advance()
        var target_type = this.typeParser.parseType()
        var node = new NewExpr(this.locationOf(keyword), target_type)
        if this.cursor.checkOperator("(") {
            node.arguments = this.parseArguments()
        }
        return node
    }

    /* lambda 语法（不使用 function 关键字，必须使用 `=>`，参数与返回值类型全部自动推导）：
     *   (x) => x * 2               表达式体
     *   (x, y) => x + y             多参数
     *   (x) => { ... }              语句块体
     *   () => { ... }               无参
     * 只有 "(" 后紧跟 ")"，或 "标识符 (, 或 ) 或 :)" 时才按 lambda 尝试解析；
     * 失败则恢复游标，交给括号表达式 / 强转处理，避免误伤 (a + b)。 */
    tryParseLambda(): ExprNode {
        var open = this.cursor.current()
        var first = this.cursor.peek(1)
        if first == nil {
            return nil
        }
        var candidate = false
        if first.isOperator(")") {
            candidate = true
        } else if (first.tag == TokenTag.TtIdentifier || first.tag == TokenTag.TtKeyword) &&
                  this.cursor.peek(2) != nil &&
                  (this.cursor.peek(2).isOperator(",") || this.cursor.peek(2).isOperator(")") ||
                   this.cursor.peek(2).isOperator(":")) {
            candidate = true
        }
        if !candidate {
            return nil
        }
        var mark = this.cursor.save()
        var parameters = this.parseLambdaParameters()
        if this.cursor.checkOperator(":") {
            var colon_token = this.cursor.current()
            this.cursor.advance()
            this.cursor.errorAt(colon_token, "P0006",
                               "lambda 返回值类型不能声明，由函数体自动推导")
            if !this.cursor.atEnd() && !this.cursor.checkOperator("=>") {
                this.typeParser.parseType()
            }
        }
        if !this.cursor.checkOperator("=>") {
            if this.cursor.checkOperator("{") && this.statementSource != nil {
                this.cursor.errorAt(this.cursor.current(), "P0006",
                                   "lambda 必须使用 '=>'，不能写裸块体 '(参数) { ... }'")
                var bad_location = this.locationOf(open)
                var bad_body = this.statementSource.parseBlock()
                var bad_lambda = new LambdaExpr(bad_location, nil, bad_body)
                bad_lambda.parameters = parameters
                bad_lambda.isExpressionBody = false
                return bad_lambda
            }
            this.cursor.restore(mark)
            return nil
        }
        this.cursor.advance()
        var location = this.locationOf(open)
        var body: StmtNode = nil
        var is_expression_body = false
        if this.cursor.checkOperator("{") && this.statementSource != nil {
            body = this.statementSource.parseBlock()
        } else {
            var block = new BlockStmt(location)
            var value = this.parseExpression()
            block.statements.push(new ReturnStmt(location, value))
            body = block
            is_expression_body = true
        }
        var lambda = new LambdaExpr(location, nil, body)
        lambda.parameters = parameters
        lambda.isExpressionBody = is_expression_body
        return lambda
    }

    parseArrayLiteral(): ExprNode {
        var bracket = this.cursor.advance()
        var literal = new ArrayLiteralExpr(this.locationOf(bracket))
        while !this.cursor.atEnd() && !this.cursor.checkOperator("]") {
            literal.elements.push(this.parseExpression())
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator("]", "数组字面量")
        return literal
    }

    parseMapLiteral(): ExprNode {
        var brace = this.cursor.advance()
        var literal = new MapLiteralExpr(this.locationOf(brace))
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            var key_token = this.cursor.current()
            var key = this.parseExpression()
            this.cursor.expectOperator(":", "映射键值")
            var value = this.parseExpression()
            literal.entries.push(new MapEntryNode(this.locationOf(key_token), key, value))
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator("}", "映射字面量")
        return literal
    }
}
