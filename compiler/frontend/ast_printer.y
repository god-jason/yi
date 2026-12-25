// ============================================================================
// compiler / frontend —— AST 打印（--emit=ast）
//
// 用途：
//   * 人工核对语法树结构（前端调试）；
//   * 回归测试的 golden 输出（同一份源码的 AST 摘要必须稳定）。
//
// 只打印"结构摘要"，不展开完整表达式树：表达式打印类别名与行号即可定位问题，
// 完整展开会让输出膨胀到难以比对。需要细节时用 --emit=tokens 或调试器。
// ============================================================================

import "common" { TextSink }

export class AstPrinter {
    var sink: TextSink
    var depth: int = 0

    init(sink: TextSink) {
        this.sink = sink
        this.depth = 0
    }

    indent(level: int): string {
        var out = ""
        var index = 0
        while index < level {
            out = out + "  "
            index += 1
        }
        return out
    }

    typeText(type_ref: TypeRefNode): string {
        if type_ref == nil {
            return "void"
        }
        return type_ref.text()
    }

    printProgram(program: ProgramDeclNode) {
        this.sink.writeLine("program " + program.sourcePath + " (" +
                            (string)program.declarations.length + " declarations)")
        for declaration in program.declarations {
            this.printDeclaration(declaration, 1)
        }
    }

    printDeclaration(declaration: DeclNode, level: int) {
        if declaration is FunctionDeclNode {
            var function_decl = declaration as FunctionDeclNode
            var suffix = ""
            if function_decl.isExtern {
                suffix = " extern"
            }
            if function_decl.isInline {
                suffix = suffix + " inline"
            }
            this.sink.writeLine(this.indent(level) + "function " + function_decl.name +
                                "(" + (string)function_decl.parameters.length + " params): " +
                                this.typeText(function_decl.returnType) + suffix +
                                " @" + (string)declaration.line())
            this.printBlock(function_decl.body, level + 1)
            return
        }
        if declaration is ClassDeclNode {
            var class_decl = declaration as ClassDeclNode
            var keyword = "class"
            if class_decl.isStruct {
                keyword = "struct"
            }
            var base = ""
            if class_decl.baseTypeName.length > 0 {
                base = " extends " + class_decl.baseTypeName
            }
            this.sink.writeLine(this.indent(level) + keyword + " " + class_decl.name + base +
                                " (" + (string)class_decl.fields.length + " fields, " +
                                (string)class_decl.methods.length + " methods)")
            this.printClassBody(class_decl, level + 1)
            return
        }
        if declaration is InterfaceDeclNode {
            var interface_decl = declaration as InterfaceDeclNode
            this.sink.writeLine(this.indent(level) + "interface " + interface_decl.name +
                                " (" + (string)interface_decl.methods.length + " methods)")
            for method in interface_decl.methods {
                this.sink.writeLine(this.indent(level + 1) + "signature " + method.name +
                                    "(" + (string)method.parameters.length + " params): " +
                                    this.typeText(method.returnType))
            }
            return
        }
        if declaration is EnumDeclNode {
            var enum_decl = declaration as EnumDeclNode
            this.sink.writeLine(this.indent(level) + "enum " + enum_decl.name +
                                " (" + (string)enum_decl.members.length + " members)")
            for member in enum_decl.members {
                this.sink.writeLine(this.indent(level + 1) + member.name + " = " + (string)member.value)
            }
            return
        }
        if declaration is AliasDeclNode {
            var alias_decl = declaration as AliasDeclNode
            this.sink.writeLine(this.indent(level) + "alias " + alias_decl.name + " = " +
                                this.typeText(alias_decl.targetType))
            return
        }
        if declaration is GlobalVarDeclNode {
            var global_decl = declaration as GlobalVarDeclNode
            this.sink.writeLine(this.indent(level) + "global " + global_decl.name + ": " +
                                this.typeText(global_decl.declaredType))
            return
        }
        if declaration is ImportDeclNode {
            var import_decl = declaration as ImportDeclNode
            var alias_text = ""
            if import_decl.moduleAlias.length > 0 {
                alias_text = " as " + import_decl.moduleAlias
            }
            this.sink.writeLine(this.indent(level) + "import \"" + import_decl.modulePath + "\"" + alias_text)
            return
        }
        if declaration is TestDeclNode {
            var test_decl = declaration as TestDeclNode
            this.sink.writeLine(this.indent(level) + "test \"" + test_decl.description + "\"")
            this.printBlock(test_decl.body, level + 1)
            return
        }
        this.sink.writeLine(this.indent(level) + declaration.describe() + " " + declaration.name)
    }

    printClassBody(class_decl: ClassDeclNode, level: int) {
        for field in class_decl.fields {
            var static_text = ""
            if field.isStatic {
                static_text = " static"
            }
            var weak_text = ""
            if field.isWeak {
                weak_text = " weak"
            }
            this.sink.writeLine(this.indent(level) + "field " + field.name + ": " +
                                this.typeText(field.declaredType) + static_text + weak_text)
        }
        for method in class_decl.methods {
            var prefix = "method"
            if method.isConstructor {
                prefix = "constructor"
            } else if method.isDestructor {
                prefix = "destructor"
            } else if method.accessorKind == AccessorKind.AkGetter {
                prefix = "getter"
            } else if method.accessorKind == AccessorKind.AkSetter {
                prefix = "setter"
            }
            var static_text = ""
            if method.isStatic {
                static_text = " static"
            }
            this.sink.writeLine(this.indent(level) + prefix + " " + method.name +
                                "(" + (string)method.parameters.length + " params): " +
                                this.typeText(method.returnType) + static_text)
            this.printBlock(method.body, level + 1)
        }
    }

    /* 块：{ 语句* }；只有结构信息与行号。 */
    printBlock(block: BlockStmt, level: int) {
        if block == nil {
            return
        }
        if block.statements.length == 0 {
            return
        }
        this.sink.writeLine(this.indent(level) + "{")
        for statement in block.statements {
            this.printStatement(statement, level + 1)
        }
        this.sink.writeLine(this.indent(level) + "}")
    }

    printStatement(statement: StmtNode, level: int) {
        if statement == nil {
            return
        }
        var prefix = this.indent(level)
        if statement is VarDeclStmt {
            var var_decl = statement as VarDeclStmt
            var weak_text = ""
            if var_decl.isWeak {
                weak_text = " weak"
            }
            this.sink.writeLine(prefix + "var " + var_decl.name + ": " +
                                this.typeText(var_decl.declaredType) + weak_text +
                                " @" + (string)statement.line())
            return
        }
        if statement is ExprStmt {
            var expr_stmt = statement as ExprStmt
            this.sink.writeLine(prefix + "expr " + expr_stmt.expression.describe() +
                                " @" + (string)statement.line())
            return
        }
        if statement is TupleVarDeclStmt {
            var tuple_decl = statement as TupleVarDeclStmt
            var names_text = ""
            var index = 0
            while index < tuple_decl.names.length {
                if index > 0 {
                    names_text = names_text + ", "
                }
                names_text = names_text + tuple_decl.names[index]
                index += 1
            }
            this.sink.writeLine(prefix + "destructure (" + names_text + ") = " +
                                tuple_decl.initializer.describe() + " @" + (string)statement.line())
            return
        }
        if statement is IfStmt {
            var if_stmt = statement as IfStmt
            this.sink.writeLine(prefix + "if (" + if_stmt.condition.describe() + ")")
            this.printBlock(if_stmt.thenBranch, level + 1)
            if if_stmt.elseBranch != nil {
                if if_stmt.elseBranch is IfStmt {
                    this.sink.writeLine(prefix + "else")
                    this.printStatement(if_stmt.elseBranch, level + 1)
                } else {
                    this.sink.writeLine(prefix + "else")
                    this.printBlock(if_stmt.elseBranch as BlockStmt, level + 1)
                }
            }
            return
        }
        if statement is WhileStmt {
            var while_stmt = statement as WhileStmt
            this.sink.writeLine(prefix + "while (" + while_stmt.condition.describe() + ")")
            this.printBlock(while_stmt.body, level + 1)
            return
        }
        if statement is ForStmt {
            this.sink.writeLine(prefix + "for")
            var for_stmt = statement as ForStmt
            this.printBlock(for_stmt.body, level + 1)
            return
        }
        if statement is ForeachStmt {
            var foreach_stmt = statement as ForeachStmt
            this.sink.writeLine(prefix + "foreach " + foreach_stmt.keyName + "," +
                                foreach_stmt.valueName + " in " + foreach_stmt.iterable.describe())
            this.printBlock(foreach_stmt.body, level + 1)
            return
        }
        if statement is SwitchStmt {
            var switch_stmt = statement as SwitchStmt
            this.sink.writeLine(prefix + "switch (" + switch_stmt.subject.describe() + ", " +
                                (string)switch_stmt.cases.length + " cases)")
            for case_node in switch_stmt.cases {
                this.sink.writeLine(this.indent(level + 1) + "case (" +
                                    (string)case_node.values.length + " values)")
                this.printBlock(case_node.body, level + 2)
            }
            if switch_stmt.defaultBody != nil {
                this.sink.writeLine(this.indent(level + 1) + "default")
                this.printBlock(switch_stmt.defaultBody, level + 2)
            }
            return
        }
        if statement is ReturnStmt {
            var return_stmt = statement as ReturnStmt
            var value_text = "void"
            if return_stmt.value != nil {
                value_text = return_stmt.value.describe()
            }
            this.sink.writeLine(prefix + "return " + value_text + " @" + (string)statement.line())
            return
        }
        if statement is BreakStmt {
            this.sink.writeLine(prefix + "break")
            return
        }
        if statement is ContinueStmt {
            this.sink.writeLine(prefix + "continue")
            return
        }
        if statement is ThrowStmt {
            var throw_stmt = statement as ThrowStmt
            this.sink.writeLine(prefix + "throw " + throw_stmt.value.describe())
            return
        }
        if statement is TryStmt {
            var try_stmt = statement as TryStmt
            this.sink.writeLine(prefix + "try (" + (string)try_stmt.catches.length + " catches)")
            this.printBlock(try_stmt.tryBody, level + 1)
            if try_stmt.finallyBody != nil {
                this.sink.writeLine(prefix + "finally")
                this.printBlock(try_stmt.finallyBody, level + 1)
            }
            return
        }
        if statement is DeferStmt {
            this.sink.writeLine(prefix + "defer")
            var defer_stmt = statement as DeferStmt
            this.printStatement(defer_stmt.body, level + 1)
            return
        }
        if statement is UsingStmt {
            var using_stmt = statement as UsingStmt
            this.sink.writeLine(prefix + "using " + using_stmt.declaration.name)
            this.printBlock(using_stmt.body, level + 1)
            return
        }
        if statement is UnsafeStmt {
            this.sink.writeLine(prefix + "unsafe")
            this.printBlock((statement as UnsafeStmt).body, level + 1)
            return
        }
        if statement is BlockStmt {
            this.printBlock(statement as BlockStmt, level)
            return
        }
        this.sink.writeLine(prefix + statement.describe() + " @" + (string)statement.line())
    }
}
