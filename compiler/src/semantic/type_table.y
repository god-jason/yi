// ============================================================================
// compiler / semantic —— 类型表（规范化与去重）
//
// 为什么需要：
//   语义检查会反复构造"同一个类型"（例如每次读到 Vector<int> 都解析一次）。
//   如果每次都 new，类型比较就只能靠字符串；而且泛型实例会爆炸式增长。
//   TypeTable 把类型规范化：
//     * 基本类型、string/void/nil/any 单例；
//     * 指针/数组/函数/泛型实例按规范化名字缓存，同类型只返回同一个对象。
//
// 这样类型相等可以直接比较对象引用（sameAs 已按名字兜底），
// 后续 MIR 与后端也可以直接用类型对象做键。
// ============================================================================

class TypeTable {
    var primitiveTypes: Map<string, TypeInfo> = new Map<string, TypeInfo>()
    var compositeTypes: Map<string, TypeInfo> = new Map<string, TypeInfo>()
    var stringTypeValue: TypeInfo
    var voidTypeValue: TypeInfo
    var nilTypeValue: TypeInfo
    var anyTypeValue: TypeInfo
    /* 目标字长：64 位 8，32 位 4 */
    var wordSize: int = 8

    init(word_size: int) {
        this.wordSize = word_size
        this.primitiveTypes = new Map<string, TypeInfo>()
        this.compositeTypes = new Map<string, TypeInfo>()
        this.stringTypeValue = TypeInfo.stringType()
        this.voidTypeValue = TypeInfo.voidType()
        this.nilTypeValue = TypeInfo.nilType()
        this.anyTypeValue = TypeInfo.anyType()
        this.registerPrimitives()
    }

    /* 基本类型宽度表；与语言文档 2.2 一致（不随目标字长变化）。 */
    registerPrimitives(): void {
        this.addPrimitive("bool", 1)
        this.addPrimitive("byte", 1)
        this.addPrimitive("int8", 1)
        this.addPrimitive("uint8", 1)
        this.addPrimitive("int16", 2)
        this.addPrimitive("uint16", 2)
        this.addPrimitive("int32", 4)
        this.addPrimitive("uint32", 4)
        this.addPrimitive("float32", 4)
        this.addPrimitive("int64", 8)
        this.addPrimitive("uint64", 8)
        this.addPrimitive("int", 8)
        this.addPrimitive("uint", 8)
        this.addPrimitive("isize", 8)
        this.addPrimitive("size_t", 8)
        this.addPrimitive("float", 8)
        this.addPrimitive("float64", 8)
        this.addPrimitive("double", 8)
    }

    addPrimitive(name: string, width: int): void {
        this.primitiveTypes.set(name, TypeInfo.primitive(name, width))
    }

    /* 别名归一：int64/uint64/isize/size_t 分别是 int/uint 的同义写法，
     * 语义层统一成 int/uint，避免同一类型出现多种名字。 */
    normalizePrimitiveName(name: string): string {
        if name == "int64" || name == "isize" || name == "size_t" {
            return "int"
        }
        if name == "uint64" {
            return "uint"
        }
        if name == "float64" || name == "double" {
            return "float"
        }
        if name == "int8" {
            return "int8"
        }
        return name
    }

    primitive(name: string): TypeInfo {
        var normalized = this.normalizePrimitiveName(name)
        if this.primitiveTypes.has(normalized) {
            return this.primitiveTypes[normalized]
        }
        return nil
    }

    hasPrimitive(name: string): bool {
        return this.primitive(name) != nil
    }

    stringType(): TypeInfo {
        return this.stringTypeValue
    }

    voidType(): TypeInfo {
        return this.voidTypeValue
    }

    nilType(): TypeInfo {
        return this.nilTypeValue
    }

    anyType(): TypeInfo {
        return this.anyTypeValue
    }

    /* 类类型（含泛型实例）。 */
    classType(class_info: ClassInfo, type_arguments: Vector<TypeInfo>): TypeInfo {
        /* String 类与内建 string 类型是同一个类型：统一成 string，避免
         * "返回值 runtime.String 与 string 不兼容"这类伪错误。 */
        if class_info != nil && class_info.name == "String" && class_info.packageName == "runtime" {
            return this.stringTypeValue
        }
        var probe = TypeInfo.classType(class_info, type_arguments)
        var key = probe.name
        if this.compositeTypes.has(key) {
            return this.compositeTypes[key]
        }
        this.compositeTypes.set(key, probe)
        return probe
    }

    pointerType(element: TypeInfo): TypeInfo {
        if element == nil {
            element = this.voidTypeValue
        }
        var probe = TypeInfo.pointer(element)
        if this.compositeTypes.has(probe.name) {
            return this.compositeTypes[probe.name]
        }
        this.compositeTypes.set(probe.name, probe)
        return probe
    }

    nativeArrayType(element: TypeInfo, fixed_length: int): TypeInfo {
        if element == nil {
            element = this.voidTypeValue
        }
        var probe = TypeInfo.nativeArray(element, fixed_length)
        if this.compositeTypes.has(probe.name) {
            return this.compositeTypes[probe.name]
        }
        this.compositeTypes.set(probe.name, probe)
        return probe
    }

    functionType(parameters: Vector<TypeInfo>, return_type: TypeInfo): TypeInfo {
        var probe = TypeInfo.functionType(parameters, return_type)
        if this.compositeTypes.has(probe.name) {
            return this.compositeTypes[probe.name]
        }
        this.compositeTypes.set(probe.name, probe)
        return probe
    }

    typeParameterType(name: string): TypeInfo {
        var key = "type_param:" + name
        if this.compositeTypes.has(key) {
            return this.compositeTypes[key]
        }
        var probe = TypeInfo.typeParameter(name)
        this.compositeTypes.set(key, probe)
        return probe
    }

    size(): int {
        return this.compositeTypes.size() + this.primitiveTypes.size()
    }

    clear(): void {
        /* releaseAll：类型对象可能被大量节点结果共享，这里放下本表持有的那份引用 */
        this.primitiveTypes.releaseAll()
        this.compositeTypes.releaseAll()
    }
}
