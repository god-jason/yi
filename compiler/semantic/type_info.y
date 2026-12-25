// ============================================================================
// compiler / semantic —— 类型表示
//
// 设计原则：
//   * TypeInfo 是不可变的值对象：一旦构造就不再修改，因此可以在多个地方共享，
//     并用"规范化名字"做去重（TypeTable 负责缓存，见 type_table.y）。
//   * 所有类（含 String / Vector / Map / Set / Buffer / Array / Error）统一表示
//     为 TkNamed + classInfo；泛型实参放在 typeArguments 里。
//   * 来自目标架构的差异只有 width（1/2/4/8）与指针宽度，不在这里分叉。
//
// 语义阶段按 nodeId 下标保存"表达式 → 类型"的映射（见 expression_checker.y），
// 因此 TypeInfo 不需要反向持有 AST 节点引用，避免引用环。
// ============================================================================

export enum TypeKind: int {
    TkVoid = 0,
    TkNil = 1,
    TkPrimitive = 2,
    TkString = 3,
    TkAny = 4,
    TkNamed = 5,
    TkPointer = 6,
    TkNativeArray = 7,
    TkFunction = 8,
    TkTypeParameter = 9
}

export class TypeInfo {
    var kind: int = TypeKind.TkVoid
    /* 规范化名字：基本类型 "int"，泛型 "Vector<int>"，类 "fs.File"，指针 "Ptr<int>" */
    var name: string = "void"
    /* 机器宽度（字节）：bool/byte=1，int16=2，int32/float32=4，其余 8，void=0 */
    var width: int = 0
    /* 是否为引用类型（参与 ARC 引用计数） */
    var isReference: bool = false
    /* 指针/原生数组的元素类型 */
    var elementType: TypeInfo
    /* Map 的键/值类型 */
    var keyType: TypeInfo
    var valueType: TypeInfo
    /* 泛型实参（Vector<int> → [int]） */
    var typeArguments: Vector<TypeInfo> = []
    /* 函数类型 */
    var parameterTypes: Vector<TypeInfo> = []
    var returnType: TypeInfo
    /* 多返回值的第 2..n 个返回类型（`: (T1, T2)`） */
    var extraReturnTypes: Vector<TypeInfo> = []
    /* 类类型指向的类信息 */
    var classInfo: ClassInfo
    /* 原生数组：-1 表示动态 T[]，>=0 表示定长 T[N] */
    var fixedLength: int = -1
    /* 类型参数在运行期的表示是 16 字节装箱值的地址 */
    var isBoxedValue: bool = false

    init(kind: int, name: string) {
        this.kind = kind
        this.name = name
        this.width = 8
        this.isReference = false
        this.elementType = nil
        this.keyType = nil
        this.valueType = nil
        this.typeArguments = []
        this.parameterTypes = []
        this.returnType = nil
        this.extraReturnTypes = []
        this.classInfo = nil
        this.fixedLength = -1
        this.isBoxedValue = false
    }

    /* ---------------------------------------------------------------- 工厂 */

    static primitive(name: string, width: int): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkPrimitive, name)
        type_info.width = width
        return type_info
    }

    static stringType(): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkString, "string")
        type_info.width = 8
        type_info.isReference = true
        return type_info
    }

    static voidType(): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkVoid, "void")
        type_info.width = 0
        return type_info
    }

    static nilType(): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkNil, "nil")
        type_info.width = 8
        return type_info
    }

    static anyType(): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkAny, "any")
        type_info.width = 16
        return type_info
    }

    static classType(class_info: ClassInfo, type_arguments: Vector<TypeInfo>): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkNamed, class_info.qualifiedName)
        type_info.classInfo = class_info
        type_info.typeArguments = type_arguments
        type_info.isReference = true
        type_info.width = 8
        if type_arguments.length > 0 {
            var out = class_info.qualifiedName + "<"
            var index = 0
            while index < type_arguments.length {
                if index > 0 {
                    out = out + ", "
                }
                out = out + type_arguments[index].name
                index += 1
            }
            type_info.name = out + ">"
        }
        return type_info
    }

    static pointer(element: TypeInfo): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkPointer, "Ptr<" + element.name + ">")
        type_info.elementType = element
        type_info.width = 8
        return type_info
    }

    static nativeArray(element: TypeInfo, fixed_length: int): TypeInfo {
        var suffix = "[]"
        if fixed_length >= 0 {
            suffix = "[" + (string)fixed_length + "]"
        }
        var type_info = new TypeInfo(TypeKind.TkNativeArray, element.name + suffix)
        type_info.elementType = element
        type_info.fixedLength = fixed_length
        type_info.isReference = true
        type_info.width = 8
        return type_info
    }

    static functionType(parameters: Vector<TypeInfo>, return_type: TypeInfo): TypeInfo {
        var out = "function("
        var index = 0
        while index < parameters.length {
            if index > 0 {
                out = out + ", "
            }
            out = out + parameters[index].name
            index += 1
        }
        out = out + "): "
        if return_type == nil {
            out = out + "void"
        } else {
            out = out + return_type.name
        }
        var type_info = new TypeInfo(TypeKind.TkFunction, out)
        type_info.parameterTypes = parameters
        type_info.returnType = return_type
        type_info.width = 8
        type_info.isReference = true
        return type_info
    }

    static typeParameter(name: string): TypeInfo {
        var type_info = new TypeInfo(TypeKind.TkTypeParameter, name)
        type_info.width = 8
        type_info.isBoxedValue = true
        return type_info
    }

    /* ---------------------------------------------------------------- 判定 */

    isVoid(): bool {
        return this.kind == TypeKind.TkVoid
    }

    isNil(): bool {
        return this.kind == TypeKind.TkNil
    }

    isPrimitive(): bool {
        return this.kind == TypeKind.TkPrimitive
    }

    isInteger(): bool {
        if this.kind != TypeKind.TkPrimitive {
            return false
        }
        return this.name != "bool" && !this.isFloat()
    }

    isFloat(): bool {
        if this.kind != TypeKind.TkPrimitive {
            return false
        }
        return this.name == "float32" || this.name == "float64"
    }

    isBool(): bool {
        return this.kind == TypeKind.TkPrimitive && this.name == "bool"
    }

    isNumeric(): bool {
        return this.isInteger() || this.isFloat()
    }

    isPointer(): bool {
        return this.kind == TypeKind.TkPointer
    }

    isNativeArray(): bool {
        return this.kind == TypeKind.TkNativeArray
    }

    isStringType(): bool {
        return this.kind == TypeKind.TkString
    }

    isAny(): bool {
        return this.kind == TypeKind.TkAny
    }

    isTypeParameter(): bool {
        return this.kind == TypeKind.TkTypeParameter
    }

    isFunction(): bool {
        return this.kind == TypeKind.TkFunction
    }

    /* 是否是多返回值签名（`: (T1, T2)`） */
    isMultiReturn(): bool {
        return this.isFunction() && this.extraReturnTypes.length > 0
    }

    /* 全部返回类型：第 1 个 + 其余（多返回值绑定用） */
    allReturnTypes(): Vector<TypeInfo> {
        var out: Vector<TypeInfo> = []
        if this.returnType != nil {
            out.push(this.returnType)
        }
        for extra in this.extraReturnTypes {
            out.push(extra)
        }
        return out
    }

    isClassType(): bool {
        return this.kind == TypeKind.TkNamed && this.classInfo != nil
    }

    /* 是否引用类型（ARC 需要计数的对象） */
    isReferenceType(): bool {
        if this.kind == TypeKind.TkString || this.kind == TypeKind.TkNativeArray {
            return true
        }
        if this.kind == TypeKind.TkNamed {
            return true
        }
        return false
    }

    /* 类型参数在运行期可承载任意值（装箱表示的地址） */
    isBoxedTypeValue(): bool {
        return this.isBoxedValue
    }

    /* 规范化名字相等即类型相等（TypeTable 保证同一类型只有一种写法） */
    sameAs(other: TypeInfo): bool {
        if other == nil {
            return false
        }
        return this.name == other.name
    }

    /* 赋值兼容：value 类型的值能否放进 this 类型的变量/字段/形参。
     * 规则（与既有语言一致）：
     *   * 同名 → 是；
     *   * nil → 任意引用类型 / 指针 / 函数；
     *   * 数值类型之间允许（宽度/符号差异由转换处理）；
     *   * any 接受一切；
     *   * 类类型接受子类与实现该接口的类；
     *   * 类型参数宽松接受（单态化阶段再精确检查）。 */
    isAssignableFrom(value: TypeInfo): bool {
        if value == nil {
            return false
        }
        if this.sameAs(value) {
            return true
        }
        if value.isNil() {
            return this.isReferenceType() || this.isPointer() || this.isFunction() ||
                   this.isAny() || this.isTypeParameter()
        }
        if this.isAny() {
            return true
        }
        /* 动态值（any）可以赋给任何具体类型：运行期按实际类型解释。
         * 标准库里大量"从 any 取出来直接用"的写法依赖这一点。 */
        if value.isAny() {
            return true
        }
        if this.isTypeParameter() || value.isTypeParameter() {
            return true
        }
        /* 函数类型按结构匹配：参数个数一致，参数与返回类型可赋值兼容。
         * lambda 自动推导先用 any 参数占位，选中候选后再细化成具体类型。 */
        if this.isFunction() && value.isFunction() {
            if this.parameterTypes.length != value.parameterTypes.length {
                return false
            }
            var function_index = 0
            while function_index < this.parameterTypes.length {
                var expected_parameter = this.parameterTypes[function_index]
                var actual_parameter = value.parameterTypes[function_index]
                if expected_parameter != nil && actual_parameter != nil &&
                   !expected_parameter.isAssignableFrom(actual_parameter) {
                    return false
                }
                function_index += 1
            }
            if this.returnType != nil && value.returnType != nil &&
               !this.returnType.isAssignableFrom(value.returnType) {
                return false
            }
            return true
        }
        if this.isNumeric() && value.isNumeric() {
            return true
        }
        /* bool 与整数互通（与既有编译器一致：bool 在寄存器里就是 0/1，
         * 标准库里 `return remove(src)` 这类写法直接返回 int 当 bool 用） */
        if this.isBool() && (value.isInteger() || value.isBool()) {
            return true
        }
        if this.isInteger() && value.isBool() {
            return true
        }
        /* 引用值/指针与整数之间的位直通（运行时代码大量使用这种写法） */
        if this.isInteger() && (value.isReferenceType() || value.isPointer() ||
                                value.isTypeParameter()) {
            return true
        }
        if this.isPointer() && (value.isInteger() || value.isTypeParameter()) {
            return true
        }
        /* 原生数组：元素类型兼容且长度兼容（动态数组接受定长数组） */
        if this.isNativeArray() && value.isNativeArray() {
            if this.fixedLength >= 0 && this.fixedLength != value.fixedLength {
                return false
            }
            return this.elementType.isAssignableFrom(value.elementType)
        }
        /* 类继承 / 接口实现 */
        if this.isClassType() && value.isClassType() {
            if this.classInfo.kind == ClassKind.CkInterface {
                if value.classInfo.implementsInterface(this.classInfo) {
                    return true
                }
                /* 结构化匹配：方法齐全即视为实现 */
                return value.classInfo.satisfiesInterface(this.classInfo)
            }
            return value.classInfo.isSubclassOf(this.classInfo)
        }
        /* 其余引用类型之间宽松兼容（与既有编译器一致）。
         * 类、接口、字符串、原生数组、函数值在运行期都只是一个指针，
         * 标准库依赖这种鸭子类型写法（例如把 byte[] 传给形参是 Buffer
         * 的函数、把闭包交给形参是 int 的线程入口）。 */
        if this.isReferenceType() && value.isReferenceType() {
            return true
        }
        if this.isFunction() && value.isInteger() {
            return true
        }
        if this.isInteger() && value.isFunction() {
            return true
        }
        /* 字符串与 any 的互转由显式转换处理；这里不放宽 */
        return false
    }

    describe(): string {
        return this.name
    }
}
