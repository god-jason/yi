// ============================================================================
// compiler / semantic —— 类信息与成员布局
//
// ClassInfo 是"类型检查 + 代码生成"共同依赖的类布局事实来源：
//   * 字段顺序与偏移（objectSize / fieldOffset）
//   * 方法表与虚表槽位（vtableSlot）
//   * 接口实现关系与接口方法表
//   * 枚举成员值
//
// 与旧实现的关键差别：布局只在 layout_planner.y 里计算一次，sema 与 codegen
// 都读同一份 ClassInfo，不再各算一遍（旧实现是缓存误命中与偏移错乱的主要来源）。
// ============================================================================

import "frontend" { AccessorKind, AstNode, Visibility }

export enum ClassKind: int {
    CkClass = 0,
    CkStruct = 1,
    CkInterface = 2,
    CkEnum = 3
}

export class FieldInfo {
    var name: string = ""
    var type: TypeInfo
    /* 实例字段在对象内的字节偏移（从对象头之后开始）；静态字段为 -1 */
    var offset: int = -1
    var isWeak: bool = false
    var isStatic: bool = false
    var isPrivate: bool = false
    /* 访问控制级别：public / protected（包内）/ private（当前文件） */
    var visibility: int = Visibility.VtPublic
    var declaredIn: ClassInfo
    var declaration: AstNode
    /* 字段对应的符号（供成员访问解析使用）；单向引用，Symbol 不反向持有 FieldInfo */
    var symbol: Symbol

    init(name: string, type: TypeInfo, declared_in: ClassInfo) {
        this.name = name
        this.type = type
        this.offset = -1
        this.isWeak = false
        this.isStatic = false
        this.isPrivate = false
        this.visibility = Visibility.VtPublic
        this.declaredIn = declared_in
        this.declaration = nil
        this.symbol = nil
    }

    isReferenceField(): bool {
        if this.type == nil {
            return false
        }
        return this.type.isReferenceType()
    }
}

export class MethodInfo {
    var name: string = ""
    var symbol: Symbol
    /* 虚表槽位；-1 表示不参与虚派发（静态方法、构造/析构、private） */
    var vtableSlot: int = -1
    var isStatic: bool = false
    var isOverride: bool = false
    var isConstructor: bool = false
    var isDestructor: bool = false
    /* 访问控制级别：public / protected（包内）/ private（当前文件） */
    var visibility: int = Visibility.VtPublic
    var accessorKind: int = AccessorKind.AkNone
    /* 方法声明：类方法是 MethodDeclNode，接口方法是 InterfaceMethodNode */
    var declaration: AstNode
    var ownerClass: ClassInfo

    init(name: string, owner: ClassInfo) {
        this.name = name
        this.ownerClass = owner
        this.symbol = nil
        this.vtableSlot = -1
        this.isStatic = false
        this.isOverride = false
        this.isConstructor = false
        this.isDestructor = false
        this.visibility = Visibility.VtPublic
        this.accessorKind = AccessorKind.AkNone
        this.declaration = nil
    }

    /* 参与虚派发的方法（实例方法、非构造/析构） */
    isVirtual(): bool {
        return !this.isStatic && !this.isConstructor && !this.isDestructor
    }
}

export class ClassInfo {
    var name: string = ""
    /* 包名限定的唯一名：runtime.Vector / fs.File；空包时等于 name */
    var qualifiedName: string = ""
    var kind: int = ClassKind.CkClass
    var packageName: string = ""
    var sourcePath: string = ""
    var fields: Vector<FieldInfo> = []
    var methods: Vector<MethodInfo> = []
    var fieldMap: Map<string, FieldInfo> = new Map<string, FieldInfo>()
    var methodMap: Map<string, Vector<MethodInfo>> = new Map<string, Vector<MethodInfo>>()
    var baseClass: ClassInfo
    var interfaces: Vector<ClassInfo> = []
    /* 接口方法表（接口本身或"实现了接口的类"都维护一份） */
    var interfaceMethods: Vector<MethodInfo> = []
    var typeParameters: Vector<string> = []
    /* 对象总大小 = 对象头 + 全部实例字段；接口/枚举为 0 */
    var objectSize: int = 0
    var headerSize: int = 24
    var isResolved: bool = false
    var isExported: bool = false
    /* 类型声明节点：类/结构体是 ClassDeclNode，接口是 InterfaceDeclNode，
     * 枚举是 EnumDeclNode；使用方按 is 判断后再转换。 */
    var declaration: AstNode
    /* 接口 id（按"包名.接口名"稳定哈希，缓存跨程序复用安全） */
    var interfaceId: int = 0
    /* 枚举成员：名字 → 值，以及声明顺序 */
    var enumValues: Map<string, int> = new Map<string, int>()
    var enumNames: Vector<string> = []
    /* 虚表大小（包含继承自父类的槽位） */
    var vtableSize: int = 0
    /* 该类是否已经完成虚表槽位分配 */
    var vtableReady: bool = false

    init(name: string, kind: int, package_name: string, source_path: string) {
        this.name = name
        this.kind = kind
        this.packageName = package_name
        this.sourcePath = source_path
        this.qualifiedName = name
        if package_name.length > 0 {
            this.qualifiedName = package_name + "." + name
        }
        this.fields = []
        this.methods = []
        this.fieldMap = new Map<string, FieldInfo>()
        this.methodMap = new Map<string, Vector<MethodInfo>>()
        this.baseClass = nil
        this.interfaces = []
        this.interfaceMethods = []
        this.typeParameters = []
        this.objectSize = 0
        this.headerSize = 24
        this.isResolved = false
        this.isExported = false
        this.declaration = nil
        this.interfaceId = 0
        this.enumValues = new Map<string, int>()
        this.enumNames = []
        this.vtableSize = 0
        this.vtableReady = false
    }

    isInterface(): bool {
        return this.kind == ClassKind.CkInterface
    }

    isEnum(): bool {
        return this.kind == ClassKind.CkEnum
    }

    isStruct(): bool {
        return this.kind == ClassKind.CkStruct
    }

    /* C 兼容的 POD 结构体：没有父类、没有方法（含 init/deinit/属性）、
     * 字段全是标量或标量定长数组。这类结构体按 C 布局内联存放（无对象头、
     * 字段按自然宽度占位）；带方法的结构体（v1 兼容写法）仍按类对象处理。 */
    isPodStruct(): bool {
        if this.kind != ClassKind.CkStruct {
            return false
        }
        /* 所有类型都隐式继承 runtime.Object（提供 typeName/toString/equals），
         * POD 判定不算这一层；显式写 extends 的就不是 POD 了。 */
        if this.baseClass != nil && this.baseClass.name != "Object" {
            return false
        }
        if this.methods.length > 0 || this.typeParameters.length > 0 {
            return false
        }
        if this.interfaces.length > 0 {
            return false
        }
        var index = 0
        while index < this.fields.length {
            var field = this.fields[index]
            if field.isStatic || !is_pod_field_type(field.type) {
                return false
            }
            index += 1
        }
        return true
    }

    /* ---------------------------------------------------------------- 成员 */

    addField(field: FieldInfo): bool {
        if this.fieldMap.has(field.name) {
            return false
        }
        field.declaredIn = this
        this.fieldMap.set(field.name, field)
        this.fields.push(field)
        return true
    }

    addMethod(method: MethodInfo) {
        if this.methodMap.has(method.name) {
            var existing = this.methodMap[method.name]
            existing.push(method)
        } else {
            var list: Vector<MethodInfo> = []
            list.push(method)
            this.methodMap.set(method.name, list)
        }
        this.methods.push(method)
    }

    findField(name: string): FieldInfo {
        if this.fieldMap.has(name) {
            return this.fieldMap[name]
        }
        if this.baseClass != nil {
            return this.baseClass.findField(name)
        }
        return nil
    }

    /* 沿继承链查找方法（含重载列表）。
     * 接口还要向父接口查找：interface Stream extends Reader 时，Stream 的
     * 方法组里没有 read，必须到 Reader 里找（否则接口类型的 x.read() 报错）。 */
    findMethods(name: string): Vector<MethodInfo> {
        if this.methodMap.has(name) {
            return this.methodMap[name]
        }
        if this.baseClass != nil {
            var inherited = this.baseClass.findMethods(name)
            if inherited.length > 0 {
                return inherited
            }
        }
        var index = 0
        while index < this.interfaces.length {
            var from_interface = this.interfaces[index].findMethods(name)
            if from_interface.length > 0 {
                return from_interface
            }
            index += 1
        }
        var empty: Vector<MethodInfo> = []
        return empty
    }

    findMethod(name: string): MethodInfo {
        var list = this.findMethods(name)
        if list.length == 0 {
            return nil
        }
        return list[0]
    }

    /* 构造函数 */
    findConstructor(): MethodInfo {
        var list = this.findMethods("init")
        if list.length == 0 {
            return nil
        }
        return list[0]
    }

    /* 是否继承自 other（含自身） */
    isSubclassOf(other: ClassInfo): bool {
        if other == nil {
            return false
        }
        if this.qualifiedName == other.qualifiedName {
            return true
        }
        if this.baseClass != nil {
            return this.baseClass.isSubclassOf(other)
        }
        return false
    }

    /* 结构化实现判定（鸭子类型）：类只要提供了接口（含其父接口）要求的所有
     * 方法，就算实现了该接口。既有语言就是这么用的：File 只写了
     * `read/write/seek/flush/close`，并没有显式 `implements Stream`。 */
    satisfiesInterface(interface_info: ClassInfo): bool {
        if interface_info == nil {
            return false
        }
        for method in interface_info.interfaceMethods {
            if this.findMethods(method.name).length == 0 {
                return false
            }
        }
        for parent in interface_info.interfaces {
            if !this.satisfiesInterface(parent) {
                return false
            }
        }
        return true
    }

    /* 是否实现了接口 other（含接口继承父接口） */
    implementsInterface(other: ClassInfo): bool {
        if other == nil {
            return false
        }
        var index = 0
        while index < this.interfaces.length {
            var interface_info = this.interfaces[index]
            if interface_info.qualifiedName == other.qualifiedName {
                return true
            }
            if interface_info.implementsInterface(other) {
                return true
            }
            index += 1
        }
        if this.baseClass != nil {
            return this.baseClass.implementsInterface(other)
        }
        return false
    }

    /* 收集自身与全部父类的实例字段（父类在前），用于布局与字段回收。 */
    collectInstanceFields(): Vector<FieldInfo> {
        var out: Vector<FieldInfo> = []
        if this.baseClass != nil {
            var inherited = this.baseClass.collectInstanceFields()
            for field in inherited {
                out.push(field)
            }
        }
        for field in this.fields {
            if !field.isStatic {
                out.push(field)
            }
        }
        return out
    }

    /* 收集全部实例方法（含父类），用于虚表构建。 */
    collectVirtualMethods(): Vector<MethodInfo> {
        var out: Vector<MethodInfo> = []
        if this.baseClass != nil {
            var inherited = this.baseClass.collectVirtualMethods()
            for method in inherited {
                out.push(method)
            }
        }
        for method in this.methods {
            if method.isVirtual() {
                out.push(method)
            }
        }
        return out
    }
}

/* POD 结构体字段允许的标量类型：宽度明确的整数与浮点（bool 按语言规范不允许）。
 * `int64`/`uint64` 在语义层已归一成 `int`/`uint`，因此这里只按宽度判定。 */
export function is_pod_scalar_type(type_info: TypeInfo): bool {
    if type_info == nil {
        return false
    }
    if type_info.isBool() {
        return false
    }
    if type_info.isInteger() {
        return type_info.width == 1 || type_info.width == 2 ||
               type_info.width == 4 || type_info.width == 8
    }
    return type_info.isFloat()
}

/* POD 结构体字段：标量，或元素为标量的定长数组 T[N] */
export function is_pod_field_type(type_info: TypeInfo): bool {
    if type_info == nil {
        return false
    }
    if type_info.isNativeArray() {
        if type_info.fixedLength < 0 {
            return false
        }
        return is_pod_scalar_type(type_info.elementType)
    }
    return is_pod_scalar_type(type_info)
}
