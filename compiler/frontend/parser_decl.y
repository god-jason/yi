// ============================================================================
// compiler / frontend —— 顶层声明解析
//
// 覆盖：import、function、extern function、class、struct、interface、enum、
//       alias、全局 var/let/const、test。
//
// 声明修饰符（顺序任意）：@注解、export、private、protected、public、
//   static、weak、override、inline、async（async 只报"未实现"）。
//
// 与既有编译器保持一致：
//   * class / struct 走同一套解析，只用 isStruct 标记；
//   * interface A extends B, C 的额外父接口记入 interfaceNames；
//   * implements 是"上下文标识符"（不在关键字表里）；
//   * get / set / init / deinit 也按上下文标识符识别；
//   * 方法可以带可选的 function 前缀。
// ============================================================================

/* 声明修饰符集合：语法阶段临时载体，字段 snake_case。 */
import "common" { SourceLocation }

export class DeclarationModifiers {
    var visibility: int = Visibility.VtPublic
    var is_private: bool = false
    var is_static: bool = false
    var is_weak: bool = false
    var is_override: bool = false
    var is_inline: bool = false
    var annotations: Vector<string> = []

    init() {
        this.visibility = Visibility.VtPublic
        this.is_private = false
        this.is_static = false
        this.is_weak = false
        this.is_override = false
        this.is_inline = false
        this.annotations = []
    }
}

export class DeclParser {
    var cursor: TokenCursor
    var stmtParser: StmtParser
    var exprParser: ExprParser
    var typeParser: TypeParser

    init(cursor: TokenCursor, stmt_parser: StmtParser, expr_parser: ExprParser,
         type_parser: TypeParser) {
        this.cursor = cursor
        this.stmtParser = stmt_parser
        this.exprParser = expr_parser
        this.typeParser = type_parser
    }

    locationOf(token: Token): SourceLocation {
        if token == nil {
            return new SourceLocation(this.cursor.filePath, 1, 1, 0, 0)
        }
        return new SourceLocation(this.cursor.filePath, token.line, token.column, token.offset, token.length)
    }

    /* 整个文件：声明* */
    parseProgram(): ProgramDeclNode {
        var start = new SourceLocation(this.cursor.filePath, 1, 1, 0, 0)
        var program = new ProgramDeclNode(start, this.cursor.filePath)
        while !this.cursor.atEnd() {
            if this.cursor.matchOperator(";") {
                continue
            }
            var before = this.cursor.save()
            var declaration = this.parseTopDeclaration()
            if declaration != nil {
                program.declarations.push(declaration)
                continue
            }
            /* 恢复：至少前进一个 token，避免死循环 */
            if this.cursor.save() == before {
                this.cursor.advance()
            }
            this.cursor.synchronizeDeclaration()
        }
        return program
    }

    /* 解析修饰符前缀；top_level 为 true 时允许 export。 */
    parseModifiers(top_level: bool): DeclarationModifiers {
        var modifiers = new DeclarationModifiers()
        var changed = true
        while changed {
            changed = false
            if this.cursor.checkOperator("@") {
                this.cursor.advance()
                modifiers.annotations.push(this.cursor.expectIdentifier("注解名"))
                changed = true
                continue
            }
            if this.cursor.checkKeyword("export") {
                this.cursor.advance()
                modifiers.visibility = Visibility.VtExport
                changed = true
                continue
            }
            if this.cursor.checkKeyword("private") {
                this.cursor.advance()
                modifiers.is_private = true
                modifiers.visibility = Visibility.VtPrivate
                changed = true
                continue
            }
            if this.cursor.checkKeyword("protected") {
                this.cursor.advance()
                modifiers.visibility = Visibility.VtProtected
                changed = true
                continue
            }
            if this.cursor.checkKeyword("public") {
                this.cursor.advance()
                modifiers.visibility = Visibility.VtPublic
                changed = true
                continue
            }
            if this.cursor.checkKeyword("static") {
                this.cursor.advance()
                modifiers.is_static = true
                changed = true
                continue
            }
            if this.cursor.checkKeyword("weak") {
                this.cursor.advance()
                modifiers.is_weak = true
                changed = true
                continue
            }
            if this.cursor.checkKeyword("override") {
                this.cursor.advance()
                modifiers.is_override = true
                changed = true
                continue
            }
            if this.cursor.checkKeyword("inline") {
                this.cursor.advance()
                modifiers.is_inline = true
                changed = true
                continue
            }
            if this.cursor.checkKeyword("async") {
                var async_token = this.cursor.advance()
                this.cursor.errorAt(async_token, "P0020", "async/await 尚未实现（请按普通阻塞函数书写）")
                changed = true
                continue
            }
        }
        return modifiers
    }

    applyModifiers(declaration: DeclNode, modifiers: DeclarationModifiers) {
        declaration.visibility = modifiers.visibility
        declaration.isPrivate = modifiers.is_private
        declaration.annotations = modifiers.annotations
    }

    parseTopDeclaration(): DeclNode {
        var start_token = this.cursor.current()
        if start_token == nil || this.cursor.atEnd() {
            return nil
        }
        var modifiers = this.parseModifiers(true)
        var token = this.cursor.current()
        if token == nil || this.cursor.atEnd() {
            return nil
        }
        if token.isKeyword("function") {
            var function_decl = this.parseFunctionDeclaration(false, "")
            function_decl.isInline = modifiers.is_inline
            this.applyModifiers(function_decl, modifiers)
            return function_decl
        }
        if token.isKeyword("class") || token.isKeyword("struct") {
            var class_decl = this.parseClassDeclaration(token.isKeyword("struct"))
            this.applyModifiers(class_decl, modifiers)
            return class_decl
        }
        if token.isKeyword("interface") {
            var interface_decl = this.parseInterfaceDeclaration()
            this.applyModifiers(interface_decl, modifiers)
            return interface_decl
        }
        if token.isKeyword("enum") {
            var enum_decl = this.parseEnumDeclaration()
            this.applyModifiers(enum_decl, modifiers)
            return enum_decl
        }
        if token.isKeyword("alias") {
            var alias_decl = this.parseAliasDeclaration()
            this.applyModifiers(alias_decl, modifiers)
            return alias_decl
        }
        if token.isKeyword("var") || token.isKeyword("let") || token.isKeyword("const") {
            var global_decl = this.parseGlobalVarDeclaration()
            global_decl.isWeak = modifiers.is_weak
            this.applyModifiers(global_decl, modifiers)
            return global_decl
        }
        if token.isKeyword("extern") {
            return this.parseExternDeclaration(modifiers)
        }
        if token.isKeyword("import") {
            return this.parseImportDeclaration()
        }
        if token.isKeyword("test") {
            return this.parseTestDeclaration()
        }
        this.cursor.error("P0021", "顶层只允许声明，实际是 " + token.describe())
        return nil
    }

    /* 参数列表：支持 ...可变参数、类型标注与默认值。 */
    parseParameters(): Vector<ParameterNode> {
        var parameters: Vector<ParameterNode> = []
        this.cursor.expectOperator("(", "参数列表")
        while !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
            var variadic = this.cursor.matchOperator("...")
            var token = this.cursor.current()
            var name = this.cursor.expectIdentifier("参数名")
            var declared_type: TypeRefNode = nil
            if this.cursor.matchOperator(":") {
                declared_type = this.typeParser.parseType()
            }
            var default_value: ExprNode = nil
            if this.cursor.matchOperator("=") {
                default_value = this.exprParser.parseExpression()
            }
            var parameter = new ParameterNode(this.locationOf(token), name, declared_type, default_value)
            parameter.isVariadic = variadic
            parameters.push(parameter)
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator(")", "参数列表结束")
        return parameters
    }

    /* 类型参数列表 <T, U> */
    parseTypeParameters(): Vector<TypeParameterNode> {
        var parameters: Vector<TypeParameterNode> = []
        if !this.cursor.checkOperator("<") {
            return parameters
        }
        this.cursor.advance()
        while !this.cursor.atEnd() && !this.cursor.checkOperator(">") {
            var token = this.cursor.current()
            var name = this.cursor.expectIdentifier("类型参数名")
            parameters.push(new TypeParameterNode(this.locationOf(token), name, ""))
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator(">", "类型参数列表结束")
        return parameters
    }

    /* where 约束语法已从语言删除（`where` 也不是关键字了）。 */
    parseWhereConstraints(parameters: Vector<TypeParameterNode>) {
    }

    /* 成员名：标识符或关键字（关键字可以作字段/方法/属性名）。 */
    acceptMemberName(what: string): string {
        var token = this.cursor.current()
        if token != nil && (token.tag == TokenTag.TtIdentifier || token.tag == TokenTag.TtKeyword) {
            this.cursor.advance()
            return token.text
        }
        var actual = "<文件结尾>"
        if token != nil {
            actual = token.describe()
        }
        this.cursor.error("P0002", "期望" + what + "，实际是 " + actual)
        return ""
    }

    /* 返回类型：`: T` 或 `: (T1, T2, ...)`。多返回值时第 1 个存 returnType，
     * 其余存 extraReturnTypes。 */
    parseReturnType(declaration: FunctionDeclNode) {
        if !this.cursor.matchOperator(":") {
            return
        }
        if !this.cursor.checkOperator("(") {
            declaration.returnType = this.typeParser.parseType()
            return
        }
        this.cursor.advance()
        while !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
            var one = this.typeParser.parseType()
            if declaration.returnType == nil {
                declaration.returnType = one
            } else {
                declaration.extraReturnTypes.push(one)
            }
            if !this.cursor.matchOperator(",") {
                break
            }
        }
        this.cursor.expectOperator(")", "返回类型列表结束")
    }

    parseFunctionDeclaration(is_extern: bool, extern_abi: string): FunctionDeclNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("函数名")
        var type_parameters = this.parseTypeParameters()
        var parameters = this.parseParameters()
        var declaration = new FunctionDeclNode(this.locationOf(keyword), name)
        declaration.typeParameters = type_parameters
        declaration.parameters = parameters
        this.parseReturnType(declaration)
        declaration.isExtern = is_extern
        declaration.externAbi = extern_abi
        if is_extern {
            this.cursor.matchOperator(";")
        } else {
            declaration.body = this.stmtParser.parseBlock()
        }
        return declaration
    }

    parseExternDeclaration(modifiers: DeclarationModifiers): DeclNode {
        this.cursor.advance()
        var abi = ""
        var token = this.cursor.current()
        if token != nil && token.tag == TokenTag.TtString {
            abi = this.cursor.advance().text
        }
        if !this.cursor.checkKeyword("function") {
            this.cursor.error("P0023", "extern 后只支持 function 声明")
            return nil
        }
        var declaration = this.parseFunctionDeclaration(true, abi)
        this.applyModifiers(declaration, modifiers)
        return declaration
    }

    parseClassDeclaration(is_struct: bool): ClassDeclNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("类名")
        var type_parameters = this.parseTypeParameters()
        var base_type_name = ""
        var interface_names: Vector<string> = []
        if this.cursor.matchKeyword("extends") {
            base_type_name = this.typeParser.parseTypeName()
            /* interface A extends B, C：逗号后的都是额外父接口 */
            while this.cursor.matchOperator(",") {
                interface_names.push(this.typeParser.parseTypeName())
            }
        }
        if this.cursor.checkContextWord("implements") {
            this.cursor.advance()
            interface_names.push(this.typeParser.parseTypeName())
            while this.cursor.matchOperator(",") {
                interface_names.push(this.typeParser.parseTypeName())
            }
        }
        this.parseWhereConstraints(type_parameters)
        var declaration = new ClassDeclNode(this.locationOf(keyword), name)
        declaration.typeParameters = type_parameters
        declaration.baseTypeName = base_type_name
        declaration.interfaceNames = interface_names
        declaration.isStruct = is_struct
        this.cursor.expectOperator("{", "类体")
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            var before_member = this.cursor.save()
            this.parseClassMember(declaration, name)
            /* 防御：成员解析没有任何进展时强制前进，避免死循环 */
            if this.cursor.save() == before_member {
                this.cursor.advance()
            }
        }
        this.cursor.expectOperator("}", "类体结束")
        return declaration
    }

    parseInterfaceDeclaration(): InterfaceDeclNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("接口名")
        var declaration = new InterfaceDeclNode(this.locationOf(keyword), name)
        /* interface A extends B, C：父接口名列表，语义阶段合并其方法集 */
        if this.cursor.matchKeyword("extends") {
            while this.cursor.isIdentifier() {
                declaration.baseInterfaceNames.push(this.cursor.advance().text)
                if !this.cursor.matchOperator(",") {
                    break
                }
            }
        }
        this.cursor.expectOperator("{", "接口体")
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            if this.cursor.matchOperator(";") || this.cursor.matchOperator(",") {
                continue
            }
            /* 接口聚合：`interface Rect { Shape  Angle }` —— 裸写的接口名表示
             * 把该接口的方法集并入本接口（与 `interface Rect extends Shape, Angle` 等价）。 */
            if this.cursor.isIdentifier() && (this.cursor.peek(1) == nil ||
               !this.cursor.peek(1).isOperator("(")) {
                declaration.baseInterfaceNames.push(this.cursor.advance().text)
                continue
            }
            if this.cursor.checkKeyword("function") {
                this.cursor.advance()
            }
            var member_token = this.cursor.current()
            var member_name = this.acceptMemberName("接口方法名")
            var parameters = this.parseParameters()
            var return_type: TypeRefNode = nil
            if this.cursor.matchOperator(":") {
                return_type = this.typeParser.parseType()
            }
            this.cursor.matchOperator(";")
            var signature = new InterfaceMethodNode(this.locationOf(member_token), member_name)
            signature.parameters = parameters
            signature.returnType = return_type
            declaration.methods.push(signature)
        }
        this.cursor.expectOperator("}", "接口体结束")
        return declaration
    }

    /* 类成员：字段 / init / deinit / get / set / 方法。
     * 直接写入目标类节点，避免"返回基类再向下转换"带来的类型不安全。 */
    parseClassMember(target: ClassDeclNode, owner_name: string) {
        var modifiers = this.parseModifiers(false)
        var token = this.cursor.current()
        if token == nil || this.cursor.atEnd() {
            return
        }
        if this.cursor.matchOperator(";") {
            return
        }
        if is_variable_keyword_token(token) {
            var field_keyword = this.cursor.advance()
            var field_name = this.acceptMemberName("字段名")
            var field_type: TypeRefNode = nil
            var field_initializer: ExprNode = nil
            if this.cursor.matchOperator(":") {
                field_type = this.typeParser.parseType()
            }
            if this.cursor.matchOperator("=") {
                field_initializer = this.exprParser.parseExpression()
            }
            var field = new FieldDeclNode(this.locationOf(field_keyword), field_name,
                                         field_type, field_initializer)
            field.isWeak = modifiers.is_weak
            field.isStatic = modifiers.is_static
            this.applyModifiers(field, modifiers)
            target.fields.push(field)
            return
        }
        /* 字段省略 var：`x: int = 0`（结构体字段按语言规范一律这个写法）。
         * 方法名后面一定跟 '('，字段名后面一定跟 ':'，用 NEXT 区分即可。
         * 成员名允许关键字（`in: int`、`new: int`）。 */
        if (token.tag == TokenTag.TtIdentifier || token.tag == TokenTag.TtKeyword) &&
           this.cursor.peek(1) != nil && this.cursor.peek(1).isOperator(":") {
            var bare_field_token = this.cursor.advance()
            var bare_field_name = bare_field_token.text
            this.cursor.expectOperator(":", "字段类型")
            var bare_field_type = this.typeParser.parseType()
            var bare_field_initializer: ExprNode = nil
            if this.cursor.matchOperator("=") {
                bare_field_initializer = this.exprParser.parseExpression()
            }
            var bare_field = new FieldDeclNode(this.locationOf(bare_field_token), bare_field_name,
                                               bare_field_type, bare_field_initializer)
            bare_field.isWeak = modifiers.is_weak
            bare_field.isStatic = modifiers.is_static
            this.applyModifiers(bare_field, modifiers)
            target.fields.push(bare_field)
            return
        }
        /* init 构造 */
        if this.cursor.checkContextWord("init") {
            var init_token = this.cursor.advance()
            var init_parameters = this.parseParameters()
            var init_decl = new MethodDeclNode(this.locationOf(init_token), "init")
            init_decl.parameters = init_parameters
            init_decl.isConstructor = true
            init_decl.ownerClassName = owner_name
            init_decl.isStatic = modifiers.is_static
            init_decl.isOverride = modifiers.is_override
            this.applyModifiers(init_decl, modifiers)
            init_decl.body = this.stmtParser.parseBlock()
            target.methods.push(init_decl)
            return
        }
        /* deinit 析构 */
        if this.cursor.checkContextWord("deinit") {
            var deinit_token = this.cursor.advance()
            this.cursor.expectOperator("(", "deinit")
            this.cursor.expectOperator(")", "deinit")
            var deinit_decl = new MethodDeclNode(this.locationOf(deinit_token), "deinit")
            deinit_decl.parameters = []
            deinit_decl.isDestructor = true
            deinit_decl.ownerClassName = owner_name
            this.applyModifiers(deinit_decl, modifiers)
            deinit_decl.body = this.stmtParser.parseBlock()
            target.methods.push(deinit_decl)
            return
        }
        /* get 属性 */
        if this.cursor.checkContextWord("get") && this.cursor.peek(1) != nil &&
           (this.cursor.peek(1).tag == TokenTag.TtIdentifier ||
            this.cursor.peek(1).tag == TokenTag.TtKeyword) {
            var get_token = this.cursor.advance()
            var property_name = this.acceptMemberName("属性名")
            this.cursor.expectOperator("(", "属性")
            this.cursor.expectOperator(")", "属性")
            var getter = new MethodDeclNode(this.locationOf(get_token), property_name)
            getter.parameters = []
            getter.accessorKind = AccessorKind.AkGetter
            getter.ownerClassName = owner_name
            if this.cursor.matchOperator(":") {
                getter.returnType = this.typeParser.parseType()
            }
            this.applyModifiers(getter, modifiers)
            getter.body = this.stmtParser.parseBlock()
            target.methods.push(getter)
            return
        }
        /* set 属性 */
        if this.cursor.checkContextWord("set") && this.cursor.peek(1) != nil &&
           (this.cursor.peek(1).tag == TokenTag.TtIdentifier ||
            this.cursor.peek(1).tag == TokenTag.TtKeyword) {
            var set_token = this.cursor.advance()
            var property_name_set = this.acceptMemberName("属性名")
            var setter = new MethodDeclNode(this.locationOf(set_token), property_name_set)
            setter.accessorKind = AccessorKind.AkSetter
            setter.ownerClassName = owner_name
            setter.parameters = this.parseParameters()
            this.applyModifiers(setter, modifiers)
            setter.body = this.stmtParser.parseBlock()
            target.methods.push(setter)
            return
        }
        /* 可选 function 前缀 */
        if this.cursor.checkKeyword("function") {
            this.cursor.advance()
        }
        var method_token = this.cursor.current()
        if method_token == nil ||
           (method_token.tag != TokenTag.TtIdentifier && method_token.tag != TokenTag.TtKeyword) {
            var actual = "<文件结尾>"
            if method_token != nil {
                actual = method_token.describe()
            }
            this.cursor.error("P0024", "类体中无法识别的成员，实际是 " + actual)
            this.cursor.synchronizeStatement()
            return
        }
        var method_name = this.cursor.advance().text
        var method = new MethodDeclNode(this.locationOf(method_token), method_name)
        method.typeParameters = this.parseTypeParameters()
        method.parameters = this.parseParameters()
        this.parseReturnType(method)
        method.ownerClassName = owner_name
        method.isStatic = modifiers.is_static
        method.isOverride = modifiers.is_override
        this.applyModifiers(method, modifiers)
        if this.cursor.checkOperator("{") {
            method.body = this.stmtParser.parseBlock()
        } else {
            this.cursor.errorAt(method_token, "P0025", "方法 '" + method_name + "' 缺少方法体")
        }
        target.methods.push(method)
    }

    parseEnumDeclaration(): EnumDeclNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("枚举名")
        if this.cursor.matchOperator(":") {
            /* 基类型（int 等）当前只做语法接受 */
            this.typeParser.parseType()
        }
        var declaration = new EnumDeclNode(this.locationOf(keyword), name)
        this.cursor.expectOperator("{", "枚举体")
        var next_value = 0
        while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
            if this.cursor.matchOperator(";") || this.cursor.matchOperator(",") {
                continue
            }
            var member_token = this.cursor.current()
            var member_name = this.cursor.expectIdentifier("枚举项")
            var value = next_value
            var explicit_value = false
            if this.cursor.matchOperator("=") {
                var value_token = this.cursor.current()
                if value_token != nil && value_token.tag == TokenTag.TtInteger {
                    value = value_token.intValue
                    this.cursor.advance()
                    explicit_value = true
                } else {
                    this.cursor.error("P0026", "枚举值必须是整数字面量")
                }
            }
            next_value = value + 1
            declaration.members.push(new EnumMemberNode(this.locationOf(member_token), member_name,
                                                       value, explicit_value))
            this.cursor.matchOperator(",")
            this.cursor.matchOperator(";")
        }
        this.cursor.expectOperator("}", "枚举体结束")
        return declaration
    }

    parseAliasDeclaration(): AliasDeclNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("别名")
        this.cursor.matchOperator("=")
        var target_type = this.typeParser.parseType()
        this.cursor.matchOperator(";")
        return new AliasDeclNode(this.locationOf(keyword), name, target_type)
    }

    parseGlobalVarDeclaration(): GlobalVarDeclNode {
        var keyword = this.cursor.advance()
        var name = this.cursor.expectIdentifier("全局变量名")
        var declared_type: TypeRefNode = nil
        var initializer: ExprNode = nil
        if this.cursor.matchOperator(":") {
            declared_type = this.typeParser.parseType()
        }
        if this.cursor.matchOperator("=") {
            initializer = this.exprParser.parseExpression()
        }
        this.cursor.matchOperator(";")
        var declaration = new GlobalVarDeclNode(this.locationOf(keyword), name,
                                                declared_type, initializer)
        declaration.isMutable = keyword.text == "var"
        return declaration
    }

    parseImportDeclaration(): ImportDeclNode {
        var keyword = this.cursor.advance()
        var path_token = this.cursor.current()
        var module_path = ""
        if path_token != nil && path_token.tag == TokenTag.TtString {
            module_path = this.cursor.advance().text
        } else {
            this.cursor.error("P0027", "import 后需要字符串路径（如 import \"fs\" [as 别名]）")
        }
        var declaration = new ImportDeclNode(this.locationOf(keyword), module_path, "")
        /* 分组导入：import "fs" { exists, read_text as readText } */
        if this.cursor.checkOperator("{") {
            this.cursor.advance()
            while !this.cursor.atEnd() && !this.cursor.checkOperator("}") {
                var member_name = this.acceptMemberName("导入成员名")
                var local_name = member_name
                if this.cursor.matchKeyword("as") {
                    local_name = this.acceptMemberName("导入别名")
                }
                declaration.members.push(member_name)
                declaration.memberAliases.push(local_name)
                if !this.cursor.matchOperator(",") {
                    break
                }
            }
            this.cursor.expectOperator("}", "分组导入列表结束")
            this.cursor.matchOperator(";")
            return declaration
        }
        if this.cursor.matchKeyword("as") {
            declaration.moduleAlias = this.cursor.expectIdentifier("模块别名")
        }
        this.cursor.matchOperator(";")
        return declaration
    }

    parseTestDeclaration(): TestDeclNode {
        var keyword = this.cursor.advance()
        var description = ""
        var token = this.cursor.current()
        if token != nil && token.tag == TokenTag.TtString {
            description = this.cursor.advance().text
        } else {
            this.cursor.error("P0028", "test 声明缺少测试名字符串")
        }
        var body = this.stmtParser.parseBlock()
        return new TestDeclNode(this.locationOf(keyword), description, body)
    }
}

/* var / let / const 判定（成员与语句共用）。 */
export function is_variable_keyword_token(token: Token): bool {
    if token == nil {
        return false
    }
    return token.isKeyword("var") || token.isKeyword("let") || token.isKeyword("const")
}
