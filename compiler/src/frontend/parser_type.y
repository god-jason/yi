// ============================================================================
// compiler / frontend —— 类型引用解析
//
// 支持的类型写法：
//   int / string / MyClass / fs.File                 → NamedTypeRef
//   Vector<int> / Map<string, Node>                  → NamedTypeRef + 实参
//   Ptr<int> / &int                                  → PointerTypeRef
//   int[] / int[16] / int[][4]                       → ArrayTypeRef（可嵌套）
//   function(int, string): bool                       → FunctionTypeRef
//
// 嵌套泛型 Vector<Vector<int>> 的处理：
//   词法层故意不把 ">>" 合成一个 token，因此这里逐个消费 ">"，
//   与表达式层的移位运算（由相邻两个 '>' 组合）互不干扰。
//
// 定长数组的 N 只接受整数字面量；运行期长度用 new T[](n)。
// ============================================================================

class TypeParser {
    var cursor: TokenCursor

    init(cursor: TokenCursor) {
        this.cursor = cursor
    }

    /* 类型名：标识符，可带 "包.类" 限定；void 作为关键字也允许。 */
    parseTypeName(): string {
        var token = this.cursor.current()
        if token == nil {
            return ""
        }
        var is_name = token.tag == TokenTag.TtIdentifier
        if token.isKeyword("void") {
            is_name = true
        }
        if !is_name {
            this.cursor.error("P0002", "期望类型名，实际是 " + token.describe())
            return ""
        }
        this.cursor.advance()
        var text = token.text
        /* 模块限定：fs.File / crypto.Hash */
        while this.cursor.checkOperator(".") && this.cursor.peek(1) != nil &&
              this.cursor.peek(1).tag == TokenTag.TtIdentifier {
            this.cursor.advance()
            text = text + "." + this.cursor.advance().text
        }
        return text
    }

    parseType(): TypeRefNode {
        var start_token = this.cursor.current()
        var location = this.locationOf(start_token)

        /* 函数类型：function(A, B): R */
        if this.cursor.checkKeyword("function") {
            this.cursor.advance()
            var function_type = new FunctionTypeRef(location, nil)
            if this.cursor.expectOperator("(", "函数类型参数列表") {
                while !this.cursor.atEnd() && !this.cursor.checkOperator(")") {
                    function_type.parameterTypes.add(this.parseType())
                    if !this.cursor.matchOperator(",") {
                        break
                    }
                }
                this.cursor.expectOperator(")", "函数类型参数列表结束")
            }
            if this.cursor.matchOperator(":") {
                function_type.returnType = this.parseType()
            } else {
                function_type.returnType = new NamedTypeRef(location, "void")
            }
            return function_type
        }

        /* &T 等价 Ptr<T> */
        if this.cursor.checkOperator("&") {
            this.cursor.advance()
            return new PointerTypeRef(location, this.parseType())
        }

        var name = this.parseTypeName()
        var named = new NamedTypeRef(location, name)

        /* 泛型实参：<...>（嵌套时 ">>" 拆成两个 '>' 逐个消费） */
        if this.cursor.checkOperator("<") {
            this.cursor.advance()
            while !this.cursor.atEnd() && !this.cursor.checkOperator(">") {
                named.typeArguments.add(this.parseType())
                if !this.cursor.matchOperator(",") {
                    break
                }
            }
            this.cursor.expectOperator(">", "泛型实参结束")
        }

        var result: TypeRefNode = named
        /* 后缀数组：T[] / T[N]，可叠加（T[][] / T[N][M]） */
        while this.cursor.checkOperator("[") {
            this.cursor.advance()
            if this.cursor.checkOperator("]") {
                this.cursor.advance()
                result = new ArrayTypeRef(location, result, -1)
                continue
            }
            var length_token = this.cursor.current()
            if length_token != nil && length_token.tag == TokenTag.TtInteger {
                this.cursor.advance()
                var fixed_length = length_token.intValue
                if !this.cursor.expectOperator("]", "定长数组长度结束") {
                    return result
                }
                result = new ArrayTypeRef(location, result, fixed_length)
                continue
            }
            this.cursor.error("P0003", "数组长度必须是编译期整型字面量（运行期长度请写 new T[](n)）")
            while !this.cursor.atEnd() && !this.cursor.checkOperator("]") {
                this.cursor.advance()
            }
            this.cursor.matchOperator("]")
            result = new ArrayTypeRef(location, result, -1)
        }
        return result
    }

    /* 由 token 构造位置；token 为空时返回一个安全的默认位置。 */
    locationOf(token: Token): SourceLocation {
        if token == nil {
            return new SourceLocation(this.cursor.filePath, 1, 1, 0, 0)
        }
        return new SourceLocation(this.cursor.filePath, token.line, token.column, token.offset, token.length)
    }

    /* 是否为强转目标类型：内建类型名、常见容器类，或 Ptr<...>。
     * 限制在白名单里，避免把 (a) + b 误判成强转。 */
    static isCastTypeName(name: string): bool {
        if name == "int" || name == "int8" || name == "int16" || name == "int32" || name == "int64" {
            return true
        }
        if name == "uint" || name == "uint8" || name == "uint16" || name == "uint32" || name == "uint64" {
            return true
        }
        if name == "isize" || name == "size_t" || name == "byte" {
            return true
        }
        if name == "float" || name == "float32" || name == "float64" || name == "double" {
            return true
        }
        if name == "bool" || name == "string" || name == "String" || name == "any" || name == "void" {
            return true
        }
        if name == "Vector" || name == "Map" || name == "Set" || name == "List" || name == "Buffer" {
            return true
        }
        if name == "Array" || name == "Error" || name == "Event" || name == "Object" || name == "Ptr" {
            return true
        }
        return false
    }
}
