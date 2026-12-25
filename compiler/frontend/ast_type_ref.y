// ============================================================================
// compiler / frontend —— 类型引用 AST
//
// 只描述"源码里怎么写类型"，不做任何解析：
//   int / string / Vector<int> / Map<string, Node>       → NamedTypeRef
//   Ptr<int> / &int                                       → PointerTypeRef
//   int[] / int[16]                                       → ArrayTypeRef
//   function(int, string): bool                            → FunctionTypeRef
//
// 语义阶段（semantic/type_resolver.y）负责把这些写法解析成统一的类型对象，
// 并在这里之外完成别名展开、泛型实参替换与宽度计算。
// ============================================================================

import "common" { SourceLocation }

export class NamedTypeRef extends TypeRefNode {
    var name: string = ""
    /* 泛型实参：Vector<int> 的 [int]；非泛型为空 */
    var typeArguments: Vector<TypeRefNode> = []

    init(location: SourceLocation, name: string) {
        super(location)
        this.name = name
        this.typeArguments = []
    }

    describe(): string {
        return "named_type"
    }

    text(): string {
        if this.typeArguments.length == 0 {
            return this.name
        }
        var out = this.name + "<"
        var index = 0
        while index < this.typeArguments.length {
            if index > 0 {
                out = out + ", "
            }
            out = out + this.typeArguments[index].text()
            index += 1
        }
        return out + ">"
    }
}

export class PointerTypeRef extends TypeRefNode {
    var elementType: TypeRefNode

    init(location: SourceLocation, element_type: TypeRefNode) {
        super(location)
        this.elementType = element_type
    }

    describe(): string {
        return "pointer_type"
    }

    text(): string {
        if this.elementType == nil {
            return "Ptr<?>"
        }
        return "Ptr<" + this.elementType.text() + ">"
    }
}

export class ArrayTypeRef extends TypeRefNode {
    var elementType: TypeRefNode
    /* -1 表示动态数组 T[]；>= 0 表示定长数组 T[n] */
    var fixedLength: int = -1

    init(location: SourceLocation, element_type: TypeRefNode, fixed_length: int) {
        super(location)
        this.elementType = element_type
        this.fixedLength = fixed_length
    }

    describe(): string {
        return "array_type"
    }

    text(): string {
        if this.elementType == nil {
            return "<?>[]"
        }
        if this.fixedLength < 0 {
            return this.elementType.text() + "[]"
        }
        return this.elementType.text() + "[" + (string)this.fixedLength + "]"
    }
}

export class FunctionTypeRef extends TypeRefNode {
    var parameterTypes: Vector<TypeRefNode> = []
    var returnType: TypeRefNode

    init(location: SourceLocation, return_type: TypeRefNode) {
        super(location)
        this.parameterTypes = []
        this.returnType = return_type
    }

    describe(): string {
        return "function_type"
    }

    text(): string {
        var out = "function("
        var index = 0
        while index < this.parameterTypes.length {
            if index > 0 {
                out = out + ", "
            }
            out = out + this.parameterTypes[index].text()
            index += 1
        }
        out = out + "): "
        if this.returnType == nil {
            out = out + "void"
        } else {
            out = out + this.returnType.text()
        }
        return out
    }
}
