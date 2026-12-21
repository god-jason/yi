// ============================================================================
// YI 正式编译器 —— 语义分析
// 类型系统、符号表、类/接口布局（字段偏移、虚表槽位、接口表）、
// 局部变量槽位分配、内置函数解析与基本检查。
// ============================================================================

class T {
    var kind: string = ""
    var name: string = ""
    var width: int = 64
    var elem: T
    var elem2: T
    var cls: KClass
    /* 泛型实参（class Vector<string> 的 args[0] 是 string） */
    var args: Vector<T>
    /* 原生数组（kind == "narr"）的元素字节宽度与装箱标签：
     *   esz  1（byte/bool/uint8/int8）或 8（其余受支持类型）
     *   etag 元素装箱标签（0 nil、1 bool、2 int、3 uint、4 float、5 ref） */
    var esz: int = 8
    var etag: int = 5

    init(kind: string, name: string) {
        this.kind = kind
        this.name = name
        this.elem = nil
        this.elem2 = nil
        this.cls = nil
        this.args = []
    }

    isInt(): bool {
        return this.kind == "int" || this.kind == "uint" || this.kind == "enum"
    }

    isFloat(): bool {
        return this.kind == "float"
    }

    isNumeric(): bool {
        return this.isInt() || this.isFloat()
    }

    /* 泛型擦除表示：tparam = 类型参数本身，gen = 已实例化的装箱元素 */
    isBoxed(): bool {
        return this.kind == "tparam" || this.kind == "gen"
    }

    isRef(): bool {
        return this.kind == "string" || this.kind == "class" || this.kind == "iface" ||
               this.kind == "array" || this.kind == "map" || this.kind == "set" ||
               this.kind == "buffer" || this.kind == "any" || this.kind == "ptr" ||
               this.kind == "narr" ||
               this.kind == "fn" || this.isBoxed()
    }

    isVoid(): bool {
        return this.kind == "void"
    }

    describe(): string {
        if this.kind == "gen" {
            if this.elem != nil {
                return "T<" + this.elem.describe() + ">"
            }
            return "T"
        }
        if this.kind == "array" {
            if this.elem != nil {
                return "Vector<" + this.elem.describe() + ">"
            }
        }
        if this.kind == "narr" {
            if this.elem != nil {
                return this.elem.describe() + "[]"
            }
            return "Array"
        }
        if this.kind == "map" {
            if this.elem != nil && this.elem2 != nil {
                return "Map<" + this.elem.describe() + "," + this.elem2.describe() + ">"
            }
        }
        if this.kind == "set" {
            if this.elem != nil {
                return "Set<" + this.elem.describe() + ">"
            }
        }
        return this.name
    }
}

class Sym {
    var name: string = ""
    var kind: string = ""
    /* 所属包（modules/<目录名>；runtime 与普通工程文件为空） */
    var pkg: string = ""
    var ty: T
    var ret: T
    var ptypes: Vector<T>
    var params: Vector<Sym>
    var slot: int = 0
    var off: int = 0
    var vt_slot: int = 0
    var is_virtual: bool = false
    var is_static: bool = false
    var owner: KClass
    var decl: Node
    var cname: string = ""
    var enum_val: int = 0
    var defNode: Node
    /* 重载：同名函数/方法的全部候选（name 均为按形参类型改写后的唯一符号名） */
    var ovs: Vector<Sym>
    /* 是否带可变参数（最后一个形参为 ...） */
    var varargs: bool = false
    /* 匿名函数提升出来的合成函数（函数体已在 semaLambda 中检查过） */
    var is_lambda: bool = false
    /* async function：调用点创建任务；thunk 是线程入口（ctx: int）: int */
    var is_async: bool = false
    var thunk: Sym
    /* async 方法：thunk 的第 0 个上下文槽是接收者（this） */
    var thunk_recv: bool = false
    /* 声明带 export：跨包（modules/<包> 之间）可见 */
    var exported: bool = false
    /* private：仅声明所在文件（顶层）或所在类（成员）可见 */
    var priv: bool = false
    var src: string = ""
    /* codegen 用：该局部变量在作用域里"持有"一个引用计数（离开作用域时 release） */
    var arc_owned: bool = false

    init(name: string, kind: string) {
        this.name = name
        this.kind = kind
        this.ty = nil
        this.ret = nil
        this.ptypes = []
        this.params = []
        this.owner = nil
        this.decl = nil
        this.defNode = nil
        this.ovs = nil
        this.varargs = false
        this.is_lambda = false
        this.is_async = false
        this.thunk = nil
        this.thunk_recv = false
    }
}

class KClass {
    var name: string = ""
    var kind: string = ""
    /* 所属包（modules/<目录名>；runtime 与普通工程文件为空） */
    var pkg: string = ""
    var node: Node
    var parent: KClass
    var fields: Vector<Sym>
    var methods: Vector<Sym>
    var member_map: Map<string, Sym>
    var vt_count: int = 0
    var size: int = 24
    var iface_id: int = 0
    var ifaces: Vector<KClass>
    var imethods: Vector<Sym>
    var tparams: Vector<string>
    var resolved: bool = false
    var resolving: bool = false
    /* 类型声明带 export：跨包可见 */
    var exported: bool = false
    /* @meta 注解：生成类型元数据（反射 / JSON·YAML 编解码用） */
    var meta: bool = false

    init(name: string, kind: string) {
        this.name = name
        this.kind = kind
        this.node = nil
        this.parent = nil
        this.fields = []
        this.methods = []
        this.member_map = new Map<string, Sym>()
        this.ifaces = []
        this.imethods = []
        this.tparams = []
    }

    findField(name: string): Sym {
        if this.member_map.has(name) {
            var s = this.member_map[name]
            if s.kind == "field" {
                return s
            }
        }
        if this.parent != nil {
            return this.parent.findField(name)
        }
        return nil
    }

    findMethod(name: string): Sym {
        if this.member_map.has(name) {
            var s = this.member_map[name]
            if s.kind == "method" || s.kind == "init" || s.kind == "imethod" {
                return s
            }
        }
        if this.parent != nil {
            return this.parent.findMethod(name)
        }
        return nil
    }

    methodCount(): int {
        return this.methods.length
    }
}

class Sema {
    var path: string = ""
    var prog: Node
    var bag: DiagBag
    var classes: Vector<KClass>
    var class_map: Map<string, KClass>
    var globals: Map<string, Sym>
    /* 类型别名（alias）：声明处的 TypeRef 与已解析结果 */
    var alias_trefs: Map<string, TypeRef>
    var alias_map: Map<string, T>
    var funcs: Vector<Sym>
    /* export function：需要写进 PE 导出表的函数 */
    var exports: Vector<Sym>
    /* import：别名/模块名 → 包名（成员访问按包名解析） */
    var imports: Map<string, string>
    /* 具名导入：裸名 → "包名.符号名"（import { a } from "pkg"） */
    var imported: Map<string, string>
    var scopes: Vector<Map<string, Sym>>
    var cur_class: KClass
    var cur_fn: Sym
    var cur_ret: T
    var cur_tparams: Vector<string>
    /* 当前函数/方法的 where T: I 约束（类型参数名 → 接口类） */
    var cur_wheres: Map<string, KClass>
    var local_count: int = 0
    var loop_depth: int = 0
    var errors: int = 0
    /* 当前正在分析的声明所属包（跨包可见性检查用） */
    var cur_pkg: string = ""
    /* 当前正在分析的声明所在源文件（private 可见性检查用） */
    var cur_src: string = ""
    /* 已报过"未导出"的符号（pkg.name），避免同一处重复刷屏 */
    var reported_noexport: Map<string, bool>
    /* 目标字长与对象头大小：64 位 8/24，32 位 4/20 */
    var word: int = 8
    var hdr: int = 24

    /* 闭包：外层作用域栈、当前匿名函数、匿名函数计数器 */
    var outer_scopes: Vector<Vector<Map<string, Sym>>>
    var cur_lambda: Node
    var lam_stack: Vector<Node>
    var lam_count: int = 0

    /* 泛型单态化：实例表（mangled 名 → 函数符号）与待分析队列 */
    var insts: Map<string, Sym>
    var pending: Vector<Sym>
    /* 正在分析 async 线程入口（thunk）内部：调用目标函数时不做任务包装 */
    var in_thunk: bool = false

    var t_void: T
    var t_int: T
    var t_uint: T
    var t_bool: T
    var t_float: T
    var t_string: T
    var t_any: T
    var t_nil: T
    var t_err: T

    init(path: string, prog: Node, bag: DiagBag, word: int, hdr: int) {
        this.path = path
        this.prog = prog
        this.bag = bag
        this.word = word
        this.hdr = hdr
        this.classes = []
        this.class_map = new Map<string, KClass>()
        this.globals = new Map<string, Sym>()
        this.alias_trefs = new Map<string, TypeRef>()
        this.alias_map = new Map<string, T>()
        this.funcs = []
        this.exports = []
        this.imports = new Map<string, string>()
        this.imported = new Map<string, string>()
        this.scopes = []
        this.cur_class = nil
        this.cur_fn = nil
        this.cur_ret = nil
        this.cur_tparams = []
        this.cur_wheres = new Map<string, KClass>()
        this.outer_scopes = []
        this.cur_lambda = nil
        this.lam_stack = []
        this.lam_count = 0
        this.insts = new Map<string, Sym>()
        this.pending = []
        this.cur_pkg = ""
        this.reported_noexport = new Map<string, bool>()

        this.t_void = new T("void", "void")
        this.t_int = new T("int", "int")
        this.t_uint = new T("uint", "uint")
        this.t_bool = new T("bool", "bool")
        this.t_float = new T("float", "float")
        this.t_string = new T("string", "string")
        this.t_any = new T("any", "any")
        this.t_nil = new T("nil", "nil")
        this.t_err = new T("err", "<error>")
    }

    /* ------------------------------------------------------------ 诊断 */

    err(n: Node, code: string, msg: string): void {
        var line = 1
        var col = 1
        if n != nil {
            line = n.line
            col = n.col
        }
        /* 按当前分析上下文所属源文件报位置（多文件一起编译时不能都用入口文件名） */
        var p = this.path
        if this.cur_src.length > 0 {
            p = this.cur_src
        }
        this.bag.error(p, line, col, code, msg)
        this.errors += 1
    }

    /* 裸名可见性：本包与 runtime（基础库）之外，任何包的符号都必须写「模块名.」前缀
     * （用户代码与 modules/ 库代码一视同仁）。 */
    bareVisible(name: string, pkg: string): bool {
        /* 已带点的全名（"fmt.printf"）本来就是限定形式 */
        if this.hasDot(name) {
            return true
        }
        var cur = this.ctxPkg()
        if pkg.length == 0 || pkg == "runtime" || pkg == cur {
            return true
        }
        if this.imported.has(cur + "|" + name) {
            return true
        }
        return false
    }

    hasDot(s: string): bool {
        var i = 0
        while i < s.length {
            if s.charCodeAt(i) == '.' {
                return true
            }
            i += 1
        }
        return false
    }

    /* 第一个 '.' 的下标（没有则 -1） */
    firstDot(s: string): int {
        var i = 0
        while i < s.length {
            if s.charCodeAt(i) == '.' {
                return i
            }
            i += 1
        }
        return 0 - 1
    }

    /* 被上述可见性挡住的裸名（用于给出"请写 模块名.名字"的提示） */
    hiddenSym(name: string): Sym {
        if this.globals.has(name) {
            var s = this.globals[name]
            if this.bareVisible(name, s.pkg) {
                return nil
            }
            return s
        }
        if this.class_map.has(name) {
            var kc = this.class_map[name]
            if this.bareVisible(name, kc.pkg) {
                return nil
            }
            var cs = new Sym(name, "class")
            cs.pkg = kc.pkg
            cs.ty = this.classType(kc)
            return cs
        }
        return nil
    }

    /* ------------------------------------------------------------ 作用域 */

    pushScope(): void {
        this.scopes.add(new Map<string, Sym>())
    }

    popScope(): void {
        if this.scopes.length > 0 {
            this.scopes.remove(this.scopes.length - 1)
        }
    }

    define(s: Sym): void {
        if this.scopes.length == 0 {
            this.globals[s.name] = s
            return
        }
        var top = this.scopes[this.scopes.length - 1]
        top[s.name] = s
    }

    lookup(name: string): Sym {
        var i = this.scopes.length - 1
        while i >= 0 {
            var sc = this.scopes[i]
            if sc.has(name) {
                return sc[name]
            }
            i -= 1
        }
        /* 包内符号优先：模块代码里同名符号（含 extern 导入名）先找本包的，
         * 避免用户程序里的同名函数把 net.connect 这类导入挤掉。 */
        if this.cur_fn != nil && this.cur_fn.pkg.length > 0 {
            var qn = this.cur_fn.pkg + "." + name
            if this.globals.has(qn) {
                return this.globals[qn]
            }
        }
        /* 具名导入优先：import { a } from "pkg" 把裸名 a 绑定到 pkg.a */
        var ip = this.ctxPkg() + "|" + name
        if this.imported.has(ip) {
            var ikey = this.imported[ip]
            if this.globals.has(ikey) {
                return this.globals[ikey]
            }
        }
        if this.globals.has(name) {
            var gs = this.globals[name]
            /* 用户代码里的模块符号必须加「模块名.」前缀（import "fmt" → fmt.printf）；
             * 已带点的全名（fmt.printf / log.LogLevel.INFO）不在此限 */
            if this.bareVisible(name, gs.pkg) {
                return gs
            }
            return nil
        }
        if this.class_map.has(name) {
            var kc = this.class_map[name]
            if !this.bareVisible(name, kc.pkg) {
                return nil
            }
            var s = new Sym(name, "class")
            s.pkg = kc.pkg
            s.exported = kc.exported
            s.ty = this.classType(kc)
            return s
        }
        return nil
    }

    /* 跨包可见性：空包（工程自身代码）与同包豁免，其余包必须声明 export
     * （runtime 也不例外：运行时对其它包是普通库）。node 为 nil 时按当前行报错。 */
    checkAccess(node: Node, pkg: string, name: string, exported: bool): void {
        if exported || pkg.length == 0 || pkg == this.cur_pkg {
            return
        }
        var key = pkg + "." + name
        if this.reported_noexport.has(key) {
            return
        }
        this.reported_noexport[key] = true
        this.err(node, "S0060", "'" + key + "' 未导出：跨包使用需要在声明处加 export")
    }

    /* 类型定义跨包检查（类/接口/枚举） */
    checkAccessClass(node: Node, kc: KClass): void {
        if kc == nil {
            return
        }
        this.checkAccess(node, kc.pkg, kc.name, kc.exported)
    }

    /* private 成员：只允许在声明它的类内访问 */
    checkMemberPrivate(node: Node, s: Sym): void {
        if s == nil || !s.priv || s.owner == nil {
            return
        }
        if this.cur_class != nil && this.cur_class.name == s.owner.name &&
           this.cur_class.pkg == s.owner.pkg {
            return
        }
        this.err(node, "S0065", "成员 '" + s.name + "' 是 private，只能在类 '" +
                 s.owner.name + "' 内访问")
    }

    /* private 可见性：顶层声明只在声明文件内可见 */
    checkPrivate(node: Node, s: Sym): void {
        if s == nil || !s.priv {
            return
        }
        if s.src.length == 0 || this.cur_src.length == 0 || s.src == this.cur_src {
            return
        }
        var key = s.src + "#" + s.name
        if this.reported_noexport.has(key) {
            return
        }
        this.reported_noexport[key] = true
        this.err(node, "S0064", "'" + s.name + "' 是 private，只能在定义它的文件（" +
                 s.src + "）内使用")
    }

    /* 异常基类 Error（runtime 包）；未加载 runtime 时为 nil */
    errorClass(): KClass {
        if !this.class_map.has("Error") {
            return nil
        }
        var kc = this.class_map["Error"]
        if kc.pkg == "runtime" {
            return kc
        }
        return nil
    }

    /* t 是否为 Error 或其派生类（catch 省略类型时的默认类型也是它） */
    isErrorType(t: T): bool {
        if t == nil {
            return false
        }
        if t.cls == nil {
            /* any：catch 变量在旧式代码里可能是 any，重新抛出时放过 */
            return t.kind == "any"
        }
        var kc = t.cls
        while kc != nil {
            if kc.name == "Error" && kc.pkg == "runtime" {
                return true
            }
            kc = kc.parent
        }
        return false
    }

    /* 诊断文本里的类型名 */
    typeNameOf(t: T): string {
        if t == nil {
            return "未知类型"
        }
        return t.describe()
    }

    classType(kc: KClass): T {
        var t = new T("class", kc.name)
        t.cls = kc
        if kc.kind == "interface" {
            t.kind = "iface"
        }
        for tp in kc.tparams {
            t.args.add(this.paramType(tp))
        }
        return t
    }

    /* 类型参数 T 的擦除表示：运行时是指向 16 字节装箱值的指针 */
    paramType(name: string): T {
        return new T("tparam", name)
    }

    isTParam(name: string): bool {
        for tp in this.cur_tparams {
            if tp == name {
                return true
            }
        }
        return false
    }

    /* 把具体类型包装成"已装箱元素"（16 字节箱的指针） */
    boxedOf(t: T): T {
        if t == nil {
            return this.t_any
        }
        if t.isBoxed() {
            return t
        }
        var g = new T("gen", "T")
        g.elem = t
        return g
    }

    /* 泛型实参替换：把声明中的类型参数换成接收者的实参 */
    subst(t: T, recv: T): T {
        if t == nil {
            return nil
        }
        if t.kind == "tparam" {
            var a = this.substArg(t, recv)
            if a == nil || a.kind == "tparam" {
                return t
            }
            return this.boxedOf(a)
        }
        if t.kind == "array" || t.kind == "set" || t.kind == "map" || t.kind == "narr" {
            var n = new T(t.kind, t.name)
            n.cls = t.cls
            n.esz = t.esz
            n.etag = t.etag
            n.elem = this.substElem(t.elem, recv)
            /* 元素是类型参数（Array<T> 的 T[]）：宽度/标签随接收者的元素走 */
            if t.kind == "narr" && t.elem != nil && t.elem.kind == "tparam" &&
               recv != nil && recv.kind == "narr" {
                n.esz = recv.esz
                n.etag = recv.etag
            }
            n.elem2 = this.substElem(t.elem2, recv)
            for a0 in t.args {
                n.args.add(this.substElem(a0, recv))
            }
            return n
        }
        return t
    }

    /* 容器元素替换：返回具体类型本身（不再套箱） */
    substElem(t: T, recv: T): T {
        if t == nil {
            return nil
        }
        if t.kind == "tparam" {
            var a = this.substArg(t, recv)
            if a == nil {
                return t
            }
            return a
        }
        if t.kind == "array" || t.kind == "set" || t.kind == "map" || t.kind == "narr" {
            return this.subst(t, recv)
        }
        return t
    }

    substArg(t: T, recv: T): T {
        if recv == nil || recv.cls == nil {
            return nil
        }
        var idx = -1
        var i = 0
        for tp in recv.cls.tparams {
            if tp == t.name {
                idx = i
            }
            i += 1
        }
        if idx < 0 || idx >= recv.args.length {
            return nil
        }
        return recv.args[idx]
    }

    /* 具体类型 + 泛型实参 → T；容器类保留 array/map/set/buffer 种类，
     * 以便沿用既有的下标/迭代/字面量代码生成路径。 */
    classTypeWith(kc: KClass, tr: TypeRef): T {
        var t = this.classType(kc)
        if kc.tparams.length > 0 {
            t.args = []
            var i = 0
            while i < kc.tparams.length {
                if tr != nil && i < tr.args.length {
                    t.args.add(this.resolveType(tr.args[i]))
                } else {
                    t.args.add(this.paramType(kc.tparams[i]))
                }
                i += 1
            }
        }
        if kc.name == "Vector" || kc.name == "List" {
            t.kind = "array"
            if t.args.length > 0 {
                t.elem = t.args[0]
            }
        } else if kc.name == "Map" {
            t.kind = "map"
            if t.args.length > 0 {
                t.elem = t.args[0]
            }
            if t.args.length > 1 {
                t.elem2 = t.args[1]
            }
        } else if kc.name == "Set" {
            t.kind = "set"
            if t.args.length > 0 {
                t.elem = t.args[0]
            }
        } else if kc.name == "Buffer" {
            t.kind = "buffer"
        } else if kc.name == "Array" {
            t.kind = "narr"
            var et: T = this.t_int
            var en = "int"
            if tr != nil && tr.args.length > 0 {
                et = this.resolveType(tr.args[0])
                en = tr.args[0].name
            } else if t.args.length > 0 {
                et = t.args[0]
            }
            t.elem = et
            t.esz = this.elemSizeOf(en)
            t.etag = this.elemTagOf(en)
        }
        return t
    }

    /* 原生数组元素字节宽度（按类型书写形式判定；未知类型按引用 8 字节）。
     * 当前只区分 1 字节（byte/uint8/int8/bool）与 8 字节（其余），
     * uint16/int16/uint32/int32/float32 也按 8 字节存储。 */
    elemSizeOf(name: string): int {
        if name == "byte" || name == "uint8" || name == "int8" || name == "bool" {
            return 1
        }
        return 8
    }

    /* 原生数组元素装箱标签（与运行时 16 字节箱的 tag 一致） */
    elemTagOf(name: string): int {
        if name == "byte" || name == "uint8" || name == "uint16" || name == "uint32" ||
           name == "uint" || name == "uint64" || name == "size_t" {
            return BoxTag.Uint
        }
        if name == "int8" || name == "int16" || name == "int32" || name == "int" ||
           name == "int64" || name == "isize" {
            return BoxTag.Int
        }
        if name == "bool" {
            return BoxTag.Bool
        }
        if name == "float" || name == "float64" || name == "double" {
            return BoxTag.Float
        }
        return BoxTag.Ref
    }

    /* 原生数组类型 Array<T>（元素宽度按书写形式 name 判定） */
    makeNativeArray(elemName: string, elem: T, count: int): T {
        var cls: KClass = nil
        if this.class_map.has("Array") {
            cls = this.class_map["Array"]
        }
        var t = new T("narr", "Array")
        t.cls = cls
        t.elem = elem
        t.esz = this.elemSizeOf(elemName)
        t.etag = this.elemTagOf(elemName)
        t.width = count
        t.args = []
        if elem != nil {
            t.args.add(elem)
        }
        return t
    }

    /* 容器类型：运行时类存在时带上 cls（成员/方法解析走类），
     * 否则退回内建种类（stage-1 由 bs-yi + C 运行时提供）。 */
    makeContainer(kind: string, clsName: string, elem: T, elem2: T): T {
        if this.class_map.has(clsName) {
            var t = this.classType(this.class_map[clsName])
            t.kind = kind
            t.elem = elem
            t.elem2 = elem2
            t.args = []
            if elem != nil {
                t.args.add(elem)
            }
            if elem2 != nil {
                t.args.add(elem2)
            }
            return t
        }
        var t2 = new T(kind, clsName)
        t2.elem = elem
        t2.elem2 = elem2
        return t2
    }

    /* -------------------------------------------------------- 类型解析 */

    resolveType(tr: TypeRef): T {
        if tr == nil {
            return this.t_void
        }
        /* 单态化克隆的类型引用：直接返回绑定的具体类型 */
        if tr.rt != nil {
            return tr.rt
        }
        var n = tr.name
        /* 固定长度数组 T[N]：原生数组，初始长度 N（先于基本类型名判断） */
        if tr.hasLen {
            var na = this.makeNativeArray(n, this.resolveType(new TypeRef(n)), tr.count)
            return na
        }
        if n == "void" {
            return this.t_void
        }
        if n == "int" || n == "int64" || n == "isize" || n == "size_t" {
            return this.t_int
        }
        if n == "int8" || n == "int16" || n == "int32" {
            return this.t_int
        }
        if n == "uint" || n == "uint64" || n == "uint8" || n == "uint16" || n == "uint32" {
            return this.t_uint
        }
        if n == "bool" {
            return this.t_bool
        }
        /* byte 等价 uint8（原生数组里按 1 字节元素处理） */
        if n == "byte" {
            return this.t_uint
        }
        if n == "float" || n == "float32" || n == "float64" || n == "double" {
            return this.t_float
        }
        if n == "string" {
            return this.t_string
        }
        /* String 与基础类型 string 是同一类型（运行时类的类型名写法） */
        if n == "String" && this.class_map.has("String") {
            return this.t_string
        }
        if n == "any" || n == "bytes" {
            return this.t_any
        }
        /* Object 是运行时类（所有类的基类）；没有运行时类时退回 any */
        if n == "Object" {
            if this.class_map.has("Object") {
                return this.classType(this.class_map["Object"])
            }
            return this.t_any
        }
        if n == "nil" {
            return this.t_nil
        }
        /* 裸指针类型 Ptr<T> / &T：以 64 位整数承载地址，解引用走 unsafe 语义 */
        if n == "function" {
            var ft = new T("fn", "Function")
            var fi = 0
            while fi < tr.args.length {
                if fi == tr.args.length - 1 {
                    ft.elem = this.resolveType(tr.args[fi])
                } else {
                    ft.args.add(this.resolveType(tr.args[fi]))
                }
                fi += 1
            }
            if ft.elem == nil {
                ft.elem = this.t_void
            }
            return ft
        }
        if n == "Ptr" {
            var pt = new T("ptr", "Ptr")
            if tr.args.length > 0 {
                pt.elem = this.resolveType(tr.args[0])
            } else {
                pt.elem = this.t_int
            }
            return pt
        }
        if this.isTParam(n) {
            return this.paramType(n)
        }
        /* 类型别名 */
        var at = this.aliasOf(n)
        if at != nil {
            return at
        }
        /* 动态数组后缀 T[]：原生数组（元素按宽度紧凑存储） */
        if n.endsWith("[]") {
            var en2 = n.substring(0, n.length - 2)
            var el2 = this.resolveType(new TypeRef(en2))
            return this.makeNativeArray(en2, el2, 0)
        }
        /* 模块限定的类型名：别名.类（import "net/http" → http.HttpServer）
         * 或 包名.类（import "fs" → fs.File） */
        var dt = this.firstDot(n)
        if dt > 0 {
            var pre = n.substring(0, dt)
            var rest = n.substring(dt + 1, n.length - dt - 1)
            var ap = this.importAliasPkg(pre)
            if ap.length > 0 && this.class_map.has(ap + "." + rest) {
                var kcd = this.class_map[ap + "." + rest]
                this.checkAccessClass(nil, kcd)
                return this.classTypeWith(kcd, tr)
            }
        }
        /* 选择性导入的类型：import { File } from "fs" 后在类型位置直接用 File */
        var ikey = this.ctxPkg() + "|" + n
        if this.imported.has(ikey) && this.class_map.has(this.imported[ikey]) {
            var kci = this.class_map[this.imported[ikey]]
            this.checkAccessClass(nil, kci)
            return this.classTypeWith(kci, tr)
        }
        /* 用户/运行时定义的类优先（泛型容器 Vector/Map/Set/Buffer 亦由
         * runtime/ 以类形式提供） */
        if this.class_map.has(n) {
            var kcb = this.class_map[n]
            if !this.bareVisible(n, kcb.pkg) {
                this.err(nil, "S0069", "类型 '" + n + "' 属于模块 '" + kcb.pkg +
                         "'：请写 " + kcb.pkg + "." + n + "（import \"" + kcb.pkg +
                         "\"），或 import { " + n + " } from \"" + kcb.pkg + "\"")
                return this.t_err
            }
            this.checkAccessClass(nil, kcb)
            return this.classTypeWith(kcb, tr)
        }
        if n == "Vector" || n == "List" {
            var a = new T("array", "Vector")
            if tr.args.length > 0 {
                a.elem = this.resolveType(tr.args[0])
            } else {
                a.elem = this.t_any
            }
            return a
        }
        if n == "Set" {
            var st = new T("set", "Set")
            if tr.args.length > 0 {
                st.elem = this.resolveType(tr.args[0])
            } else {
                st.elem = this.t_any
            }
            return st
        }
        if n == "Map" {
            var m = new T("map", "Map")
            if tr.args.length > 0 {
                m.elem = this.resolveType(tr.args[0])
            } else {
                m.elem = this.t_any
            }
            if tr.args.length > 1 {
                m.elem2 = this.resolveType(tr.args[1])
            } else {
                m.elem2 = this.t_any
            }
            return m
        }
        if n == "Buffer" {
            /* 二进制字节缓冲（编译器自带汇编器/链接器写 COFF、PE 用） */
            return new T("buffer", "Buffer")
        }
        if this.globals.has(n) {
            var g = this.globals[n]
            if g.kind == "enumtype" && g.ty != nil {
                this.checkAccess(nil, g.pkg, g.name, g.exported)
                return g.ty
            }
        }
        this.err(nil, "S0001", "未知类型 '" + n + "'")
        return this.t_err
    }

    /* 类型别名解析（惰性、防循环） */
    aliasOf(name: string): T {
        if this.alias_map.has(name) {
            return this.alias_map[name]
        }
        if !this.alias_trefs.has(name) {
            return nil
        }
        var tr = this.alias_trefs[name]
        /* 占位，防止 alias A B / alias B A 这类循环 */
        this.alias_map[name] = this.t_any
        var t: T = nil
        if tr.name == "function" {
            /* 回调类型别名：暂以 callback 类型承载（无函数指针调用能力） */
            t = new T("callback", name)
        } else {
            t = this.resolveType(tr)
        }
        this.alias_map[name] = t
        return t
    }

    /* -------------------------------------------------------- 内置解析 */

    /* 返回内置符号（kind=builtin），无匹配返回 nil */
    builtinFor(recv: T, name: string): Sym {
        var s = new Sym(name, "builtin")
        if recv.kind == "buffer" {
            /* 字节缓冲：与运行时 yi_buffer_* 一一对应（不自装箱） */
            if name == "writeUint8" {
                s.cname = "yi_buffer_write_u8"
                s.ret = this.t_int
                return s
            }
            if name == "writeUint16" {
                s.cname = "yi_buffer_write_u16"
                s.ret = this.t_int
                return s
            }
            if name == "writeUint32" {
                s.cname = "yi_buffer_write_u32"
                s.ret = this.t_int
                return s
            }
            if name == "writeUint64" {
                s.cname = "yi_buffer_write_u64"
                s.ret = this.t_int
                return s
            }
            if name == "getUint8" {
                s.cname = "yi_buffer_get_u8"
                s.ret = this.t_int
                return s
            }
            if name == "getUint16" {
                s.cname = "yi_buffer_get_u16"
                s.ret = this.t_int
                return s
            }
            if name == "getUint32" {
                s.cname = "yi_buffer_get_u32"
                s.ret = this.t_int
                return s
            }
            if name == "getUint64" {
                s.cname = "yi_buffer_get_u64"
                s.ret = this.t_int
                return s
            }
            if name == "setUint8" {
                s.cname = "yi_buffer_set_u8"
                s.ret = this.t_int
                return s
            }
            if name == "setUint16" {
                s.cname = "yi_buffer_set_u16"
                s.ret = this.t_int
                return s
            }
            if name == "setUint32" {
                s.cname = "yi_buffer_set_u32"
                s.ret = this.t_int
                return s
            }
            if name == "setUint64" {
                s.cname = "yi_buffer_set_u64"
                s.ret = this.t_int
                return s
            }
            if name == "appendBytes" {
                s.cname = "yi_buffer_append_bytes"
                s.ret = this.t_int
                return s
            }
            if name == "clear" {
                s.cname = "yi_buffer_clear"
                s.ret = this.t_int
                return s
            }
            if name == "resize" {
                s.cname = "yi_buffer_resize"
                s.ret = this.t_int
                return s
            }
            if name == "length" {
                s.cname = "yi_buffer_len"
                s.ret = this.t_int
                s.is_static = true
                return s
            }
            if name == "textAt" {
                /* 取一段字节为字符串（解析 COFF 名字用） */
                s.cname = "yi_buffer_text_at"
                s.ret = this.t_string
                return s
            }
            return nil
        }
        if recv.kind == "array" {
            if name == "add" {
                s.cname = "yi_array_add"
                s.ret = this.t_void
                return s
            }
            if name == "get" {
                s.cname = "yi_array_get_box"
                s.ret = recv.elem
                return s
            }
            if name == "set" {
                s.cname = "yi_array_set"
                s.ret = this.t_void
                return s
            }
            if name == "insert" {
                s.cname = "yi_array_insert"
                s.ret = this.t_void
                return s
            }
            if name == "remove" {
                s.cname = "yi_array_remove"
                s.ret = this.t_void
                return s
            }
            if name == "clear" {
                s.cname = "yi_array_clear"
                s.ret = this.t_void
                return s
            }
            if name == "contains" {
                s.cname = "yi_array_contains"
                s.ret = this.t_bool
                return s
            }
            if name == "indexOf" {
                s.cname = "yi_array_index_of"
                s.ret = this.t_int
                return s
            }
            if name == "length" {
                s.cname = "yi_array_len"
                s.ret = this.t_int
                s.is_static = true
                return s
            }
            return nil
        }
        if recv.kind == "map" {
            if name == "get" {
                s.cname = "yi_map_get_box"
                s.ret = recv.elem2
                return s
            }
            if name == "set" {
                s.cname = "yi_map_set"
                s.ret = this.t_void
                return s
            }
            if name == "has" {
                s.cname = "yi_map_has"
                s.ret = this.t_bool
                return s
            }
            if name == "delete" {
                s.cname = "yi_map_delete"
                s.ret = this.t_void
                return s
            }
            if name == "clear" {
                s.cname = "yi_map_clear"
                s.ret = this.t_void
                return s
            }
            if name == "size" {
                s.cname = "yi_map_len"
                s.ret = this.t_int
                s.is_static = true
                return s
            }
            if name == "keys" {
                s.cname = "yi_map_keys"
                var kt = new T("array", "Vector")
                kt.elem = recv.elem
                s.ret = kt
                return s
            }
            if name == "values" {
                s.cname = "yi_map_values"
                var vt = new T("array", "Vector")
                vt.elem = recv.elem2
                s.ret = vt
                return s
            }
            return nil
        }
        if recv.kind == "set" {
            if name == "add" {
                s.cname = "yi_set_add"
                s.ret = this.t_void
                return s
            }
            if name == "remove" {
                s.cname = "yi_set_remove"
                s.ret = this.t_void
                return s
            }
            if name == "has" {
                s.cname = "yi_set_has"
                s.ret = this.t_bool
                return s
            }
            if name == "clear" {
                s.cname = "yi_set_clear"
                s.ret = this.t_void
                return s
            }
            if name == "size" {
                s.cname = "yi_set_len"
                s.ret = this.t_int
                s.is_static = true
                return s
            }
            if name == "values" {
                s.cname = "yi_set_values"
                var at = new T("array", "Vector")
                at.elem = recv.elem
                s.ret = at
                return s
            }
            return nil
        }
        return nil
    }

    /* 运行时内建指令函数名 → 内建 cname（代码生成直接内联，不生成函数体） */
    intrinsicCname(n: string): string {
        if n == "rt_mem_load" {
            return "yi_mem_load"
        }
        if n == "rt_mem_load8" {
            return "yi_mem_load8"
        }
        if n == "rt_mem_store" {
            return "yi_mem_store"
        }
        if n == "rt_mem_store8" {
            return "yi_mem_store8"
        }
        if n == "rt_mem_f64_bits" {
            return "yi_mem_f64bits"
        }
        if n == "rt_mem_bits_f64" {
            return "yi_mem_bitsf64"
        }
        if n == "rt_mem_as_string" {
            return "yi_mem_asstr"
        }
        if n == "rt_mem_ptr" {
            return "yi_mem_ptr"
        }
        if n == "rt_mem_frame" {
            return "yi_mem_frame"
        }
        if n == "rt_sys_call" {
            return "yi_sys_call"
        }
        return ""
    }

    /* 模块静态函数：String / Vector / Set 的静态方法（类名当模块用） */
    moduleBuiltin(module: string, name: string): Sym {
        var s = new Sym(module + "." + name, "builtin")
        s.ret = this.t_void
        /* String 的静态工厂（String.fromInt / String.fromCString ...）：
         * 由运行时的 String 类提供，按静态方法解析（无接收者）。 */
        if module == "String" {
            var skc: KClass = nil
            if this.class_map.has("String") {
                skc = this.class_map["String"]
                this.resolveClass(skc)
            }
            if skc != nil {
                var sm = skc.findMethod(name)
                if sm != nil && sm.is_static {
                    return sm
                }
            }
            return nil
        }
        return nil
    }

    isModuleName(n: string): bool {
        /* 仍以"类名/命名空间"形式解析的只剩 Set/Vector/String 的静态方法；
         * Math/Number/Date/Timer/os/File/Memory/Sys 均由各自的模块包提供。 */
        return n == "Vector" || n == "Set" || n == "String"
    }

    /* ------------------------------------------------------------ 登记 */

    declareTop(): void {
        /* 第零遍：类型别名先登记（不立即解析，支持别名互相引用/前向引用） */
        for d in this.prog.kids {
            if d.kind == "alias" && d.tref != nil {
                this.alias_trefs[d.name] = d.tref
            }
        }
        /* 第零遍之二：import 绑定先登记（签名与类型字面量里就要能解析
         * fs.File / http.HttpServer 与 import { File } from "fs" 的裸名），
         * 存在性校验留到第三遍的 declareImport。 */
        for d in this.prog.kids {
            if d.kind == "import" {
                this.bindImportNames(d)
            }
        }
        /* 第一遍：先登记全部类型与枚举，支持前向引用 */
        for d in this.prog.kids {
            this.cur_pkg = d.pkg
            if d.kind == "class" || d.kind == "interface" {
                if this.class_map.has(d.name) && this.class_map[d.name].pkg == d.pkg {
                    this.err(d, "S0002", "重复的类型声明 '" + d.name + "'")
                } else {
                    var kc = new KClass(d.name, d.kind)
                    kc.pkg = d.pkg
                    kc.node = d
                    kc.tparams = d.tparams
                    kc.exported = d.exported
                    for an in d.annotations {
                        if an == "meta" {
                            kc.meta = true
                        }
                    }
                    this.classes.add(kc)
                    this.class_map[d.name] = kc
                    if d.pkg.length > 0 {
                        this.class_map[d.pkg + "." + d.name] = kc
                    }
                }
            } else if d.kind == "enum" {
                var et = new T("enum", d.name)
                for item in d.kids {
                    var esym = new Sym(item.name, "enumitem")
                    esym.ty = et
                    esym.pkg = d.pkg
                    esym.enum_val = item.ival
                    esym.exported = d.exported
                    this.globals[d.name + "." + item.name] = esym
                    if d.pkg.length > 0 {
                        /* 模块限定写法：log.LogLevel.INFO */
                        this.globals[d.pkg + "." + d.name + "." + item.name] = esym
                    }
                }
                var etype = new Sym(d.name, "enumtype")
                etype.ty = et
                etype.pkg = d.pkg
                etype.exported = d.exported
                this.globals[d.name] = etype
                if d.pkg.length > 0 {
                    this.globals[d.pkg + "." + d.name] = etype
                }
            }
        }
        this.cur_pkg = ""
        /* 字符串的运行时类：运行时提供 String 时，基础类型 string 就是它的实例
         * （对象由 String.alloc 用 new String() 分配，类型描述符一致）。 */
        if this.class_map.has("String") {
            this.t_string.cls = this.class_map["String"]
        }
        /* any 的运行时类：运行时提供 class Any 时，基础类型 any 绑定到它
         * （any 的表示是 16 字节装箱值，Any 的静态方法即装箱原语）。 */
        if this.class_map.has("Any") {
            this.t_any.cls = this.class_map["Any"]
        }
        /* 第二遍：函数与全局变量。包内名字同时登记为 "包名.名字"，
         * 裸名字只在该名字尚未被占用时登记（工程自身代码优先解析裸名字）。 */
        for d in this.prog.kids {
            this.cur_pkg = d.pkg
            if d.kind == "function" {
                var fs = new Sym(d.name, "func")
                fs.pkg = d.pkg
                fs.decl = d
                fs.exported = d.exported
                fs.priv = d.priv
                fs.src = d.src
                /* 泛型函数的类型参数在解析签名时就可见 */
                var savedFt = this.cur_tparams
                this.cur_tparams = d.tparams
                fs.ptypes = this.paramTypes(d)
                fs.ret = this.resolveType(d.tref)
                if d.params.length > 0 && d.params[d.params.length - 1].op == "..." {
                    fs.varargs = true
                }
                this.cur_tparams = savedFt
                /* 运行时内建指令函数（mem.y 的 rt_mem_* / 系统调用原语 rt_sys_call）：
                 * 由编译器直接内联成机器指令，不生成函数体。 */
                if d.pkg == "runtime" {
                    var icn = this.intrinsicCname(d.name)
                    if icn.length > 0 {
                        fs.kind = "builtin"
                        fs.cname = icn
                        this.declareGlobalName(d.pkg, d.name, fs)
                        continue
                    }
                }
                /* init：允许重复定义，入口在 main 之前按声明顺序调用。
                 * 无参数、非 async；符号名按注册顺序唯一化（"." 不是合法标识符字符，
                 * 因此不会与用户函数重名）。 */
                if d.name == "init" {
                    if d.params.length > 0 {
                        this.err(d, "S0069", "init() 不能有参数")
                    }
                    if d.is_async {
                        this.err(d, "S0069", "init() 不能声明为 async")
                    }
                    fs.cname = "init." + (string)this.funcs.length
                }
                this.funcs.add(fs)
                if d.flag && d.pkg.length == 0 {
                    /* export function：登记为导出符号（PE 导出表用）。
                     * 库/运行时里的 export 只表示跨包可见，不进映像导出表，
                     * 这样同一份源码在不同输出名下的产物保持一致。 */
                    this.exports.add(fs)
                }
                if d.is_async {
                    fs.is_async = true
                    if d.tparams.length > 0 {
                        this.err(d, "S0048", "async 泛型函数暂不支持（请先去掉类型参数）")
                    } else {
                        this.makeThunk(fs)
                    }
                }
                this.declareGlobalName(d.pkg, d.name, fs)
            } else if d.kind == "extern" {
                /* 外部（C ABI）函数：直接按名字调用，不生成函数体。
                 * 包内按 "包名.名字" 登记，避免与用户程序同名函数冲突
                 * （链接期仍按 C 原名导入）。
                 * 声明名带 c_ 前缀时，去掉前缀作为 C 符号名：用于避开同包的
                 * 同名 YI 函数（如 os 包的 c_getenv → msvcrt 的 getenv）。 */
                var es = new Sym(d.name, "extern")
                es.pkg = d.pkg
                es.decl = d
                es.cname = d.name
                if d.name.startsWith("c_") {
                    es.cname = d.name.substring(2, d.name.length - 2)
                }
                es.ptypes = this.paramTypes(d)
                es.ret = this.resolveType(d.tref)
                /* 包内导出只登记 "包名.名字"：模块的 extern（如 winsock 的 connect）
                 * 不占用用户程序的裸名字；模块内部通过 lookup 的包内优先规则解析。 */
                if d.pkg.length == 0 {
                    this.globals[d.name] = es
                } else {
                    this.globals[d.pkg + "." + d.name] = es
                }
            } else if d.kind == "global" {
                var gs = new Sym(d.name, "global")
                gs.pkg = d.pkg
                gs.exported = d.exported
                gs.priv = d.priv
                gs.src = d.src
                gs.ty = this.resolveType(d.tref)
                this.declareGlobalName(d.pkg, d.name, gs)
                /* 挂到声明节点上，代码生成在 main 开头执行初始化表达式 */
                d.sym = gs
            }
        }
        this.cur_pkg = ""
        /* 第三遍：import 声明（模块别名 + 选择性导入存在性校验） */
        for d in this.prog.kids {
            if d.kind != "import" {
                continue
            }
            this.declareImport(d)
        }
    }

    /* import 绑定的早期登记（不做存在性校验）：
     *   import * as ns from "pkg" / import "pkg"  → imports[包|别名] = 包
     *   import { a as b } from "pkg"               → imported[包|b] = 包.a */
    bindImportNames(d: Node): void {
        if d.text.length == 0 || isRelImportPath(d.text) {
            return
        }
        var pkg = importPkgOf(d.text)
        if pkg.length == 0 || pkg == "runtime" {
            return
        }
        if d.flag {
            if d.name.length > 0 {
                this.imports[d.pkg + "|" + d.name] = pkg
            }
        } else {
            var seg = this.lastSegment(d.text)
            if seg.length > 0 {
                this.imports[d.pkg + "|" + seg] = pkg
            }
        }
        for nm in d.kids {
            var orig = nm.name
            if nm.text.length > 0 {
                orig = nm.text
            }
            this.imported[d.pkg + "|" + nm.name] = pkg + "." + orig
        }
    }

    /* 模块导入（ES6 三种形式；文件已由驱动并入编译单元）：
     *   import "路径"                       文件或包路径，驱动已处理
     *   import * as ns from "pkg[/子包]"    ns.x 访问包符号
     *   import { a, b } from "pkg[/子包]"   裸名 a/b 绑定到 pkg.a / pkg.b
     * 包名取路径首段（"crypto/crc" → "crypto"），子包只用于定位源文件。 */
    declareImport(d: Node): void {
        if d.text.length == 0 {
            return
        }
        if isRelImportPath(d.text) {
            /* 相对文件导入：符号按各自包规则登记，无需额外映射 */
            return
        }
        var pkg = importPkgOf(d.text)
        if pkg.length == 0 || pkg == "runtime" {
            return
        }
        if this.moduleProbe(pkg).length == 0 {
            this.err(d, "S0045", "未知模块 '" + d.text + "'")
            return
        }
        if d.flag {
            /* import * as ns from "pkg" */
            if d.name.length > 0 {
                this.imports[d.pkg + "|" + d.name] = pkg
            }
        } else {
            /* import "pkg"：与 import * as pkg 等价（别名取路径末段） */
            var seg = this.lastSegment(d.text)
            if seg.length > 0 {
                this.imports[d.pkg + "|" + seg] = pkg
            }
        }
        for nm in d.kids {
            var orig = nm.name
            if nm.text.length > 0 {
                orig = nm.text
            }
            var key = pkg + "." + orig
            /* 函数/变量/枚举（globals）与类/接口（class_map）都能选择性导入 */
            if this.globals.has(key) {
                this.imported[d.pkg + "|" + nm.name] = key
            } else if this.class_map.has(key) {
                this.imported[d.pkg + "|" + nm.name] = key
            } else {
                this.err(d, "S0046", "模块 '" + d.text + "' 没有导出名 '" + orig + "'")
            }
        }
    }

    /* 包名候选：globals 里存在 "<pkg>.<某个名字>" 即认为该包存在 */
    moduleProbe(pkg: string): string {
        if pkg.length == 0 {
            return ""
        }
        for f in this.funcs {
            if f.pkg == pkg {
                return pkg
            }
        }
        for kc in this.classes {
            if kc.pkg == pkg {
                return pkg
            }
        }
        return ""
    }

    lastDot(s: string): int {
        var idx = -1
        var i = 0
        while i < s.length {
            if s.charCodeAt(i) == '.' {
                idx = i
            }
            i += 1
        }
        return idx
    }

    lastSegment(s: string): string {
        var i = s.length - 1
        while i >= 0 {
            var c = s.charCodeAt(i)
            if c == '/' || c == '\\' || c == '.' {
                return s.substring(i + 1, s.length - i - 1)
            }
            i -= 1
        }
        return s
    }

    /* 当前分析上下文所在包（函数体用 cur_fn.pkg，声明阶段用 cur_pkg） */
    ctxPkg(): string {
        if this.cur_fn != nil {
            return this.cur_fn.pkg
        }
        return this.cur_pkg
    }

    /* 当前包里的模块别名 → 目标包名（该包没有导入这个别名时返回空串）。
     * 别名按声明所在包隔离：用户文件里 import * as b from "bytes"
     * 不会影响 bytes 包内部同名的局部变量。 */
    importAliasPkg(mod: string): string {
        var key = this.ctxPkg() + "|" + mod
        if this.imports.has(key) {
            return this.imports[key]
        }
        return ""
    }

    /* 裸名是否已被局部变量/参数/全局变量占用：模块别名让位给真实变量
     * （与 JS 一致：局部变量遮蔽 import 引入的命名空间）。
     * 只有局部变量、本工程（包名为空）与 runtime 的全局、以及本包的符号算"真变量"；
     * 其它模块的裸名（如 math.log）在用户代码里本来就不可裸用，不能遮蔽别名。 */
    isValueName(name: string): bool {
        var i = this.scopes.length - 1
        while i >= 0 {
            if this.scopes[i].has(name) {
                return true
            }
            i -= 1
        }
        if this.globals.has(name) {
            var g = this.globals[name]
            if g.pkg.length == 0 || g.pkg == "runtime" || g.pkg == this.ctxPkg() {
                return true
            }
        }
        return false
    }

    /* 模块限定成员：pkg.member / 别名.member */
    importMember(mod: string, name: string): Sym {
        var pkg = this.importAliasPkg(mod)
        if pkg.length == 0 {
            return nil
        }
        var key = pkg + "." + name
        if this.globals.has(key) {
            var s = this.globals[key]
            this.checkAccess(nil, s.pkg, s.name, s.exported)
            return s
        }
        return nil
    }

    /* 包内符号登记：pkg.name 一定登记；裸名字仅在未被其它包占用时登记 */
    declareGlobalName(pkg: string, name: string, s: Sym): void {
        if pkg.length == 0 {
            this.globals[name] = s
            return
        }
        this.globals[pkg + "." + name] = s
        if !this.globals.has(name) {
            this.globals[name] = s
        }
    }

    paramTypes(d: Node): Vector<T> {
        var out: Vector<T> = []
        for p in d.params {
            var pt = this.resolveType(p.tref)
            /* 可变参数形参：类型是元素类型的动态数组 */
            if p.op == "..." {
                pt = this.makeContainer("array", "Vector", pt, nil)
            }
            out.add(pt)
        }
        return out
    }

    /* 类型编码：用于重载符号名改写（保证同名不同形参的函数符号唯一） */
    typeCode(t: T): string {
        if t == nil {
            return "x"
        }
        if t.kind == "int" {
            return "i"
        }
        if t.kind == "uint" {
            return "u"
        }
        if t.kind == "enum" {
            return "e" + t.name
        }
        if t.kind == "float" {
            return "f"
        }
        if t.kind == "bool" {
            return "b"
        }
        if t.kind == "string" {
            return "s"
        }
        if t.kind == "ptr" {
            return "p" + this.typeCode(t.elem)
        }
        if t.kind == "array" {
            return "a" + this.typeCode(t.elem)
        }
        if t.kind == "map" {
            return "m" + this.typeCode(t.elem) + this.typeCode(t.elem2)
        }
        if t.kind == "set" {
            return "h" + this.typeCode(t.elem)
        }
        if t.kind == "iface" {
            var iid = 0
            if t.cls != nil {
                iid = t.cls.iface_id
            }
            return "j" + (string)iid
        }
        if t.kind == "class" && t.cls != nil {
            return "c" + t.cls.name
        }
        if t.kind == "tparam" {
            return "t" + t.name
        }
        if t.kind == "gen" {
            return "g" + this.typeCode(t.elem)
        }
        if t.kind == "buffer" {
            return "z"
        }
        if t.kind == "callback" {
            return "cb"
        }
        if t.kind == "any" {
            return "y"
        }
        return "x"
    }

    mangleOf(ts: Vector<T>): string {
        if ts.length == 0 {
            return "v"
        }
        var out = ""
        var i = 0
        while i < ts.length {
            if i > 0 {
                out = out + "_"
            }
            out = out + this.typeCode(ts[i])
            i += 1
        }
        return out
    }

    /* 为同名函数建立重载组并改写符号名 */
    setupFuncOverloads(): void {
        var groups: Map<string, Vector<Sym>> = new Map<string, Vector<Sym>>()
        for f in this.funcs {
            /* init 允许重复定义：不参与重载分组（声明处已给出唯一符号名） */
            if f.name == "init" {
                continue
            }
            var key = f.pkg + "." + f.name
            if groups.has(key) {
                groups[key].add(f)
            } else {
                var l: Vector<Sym> = []
                l.add(f)
                groups[key] = l
            }
        }
        var keys: Vector<string> = []
        for k, l in groups {
            keys.add(k)
        }
        for key in keys {
            var l = groups[key]
            if l.length > 1 {
                for s in l {
                    s.ovs = l
                    s.cname = s.name + "__" + this.mangleOf(s.ptypes)
                }
            }
        }
    }

    /* 为类内同名方法建立重载组并改写符号名 */
    setupMethodOverloads(kc: KClass): void {
        var groups: Map<string, Vector<Sym>> = new Map<string, Vector<Sym>>()
        for m in kc.methods {
            if m.kind != "method" {
                continue
            }
            if groups.has(m.name) {
                groups[m.name].add(m)
            } else {
                var l: Vector<Sym> = []
                l.add(m)
                groups[m.name] = l
            }
        }
        var mkeys: Vector<string> = []
        for k2, l2 in groups {
            mkeys.add(k2)
        }
        for mk in mkeys {
            var ml = groups[mk]
            if ml.length > 1 {
                for s in ml {
                    s.ovs = ml
                    s.cname = s.name + "__" + this.mangleOf(s.ptypes)
                }
            }
        }
    }

    /* -------------------------------------------------------- 类型布局 */

    resolveClass(kc: KClass): void {
        if kc.resolved || kc.resolving {
            return
        }
        kc.resolving = true
        if kc.node == nil {
            kc.resolved = true
            return
        }
        var savedPkg = this.cur_pkg
        this.cur_pkg = kc.pkg
        var savedSrc = this.cur_src
        this.cur_src = kc.node.src
        var savedTp = this.cur_tparams
        this.cur_tparams = kc.tparams
        if kc.node.a != nil {
            var pn = kc.node.a.name
            if this.class_map.has(pn) {
                kc.parent = this.class_map[pn]
                this.resolveClass(kc.parent)
                if kc.kind == "class" {
                    kc.size = kc.parent.size
                    kc.vt_count = kc.parent.vt_count
                }
            } else {
                this.err(kc.node, "S0003", "未知父类型 '" + pn + "'")
            }
        } else if kc.kind == "class" && kc.name != "Object" && this.class_map.has("Object") {
            /* 没有显式父类时隐式继承运行时类 Object（不带字段，只提供默认方法） */
            kc.parent = this.class_map["Object"]
            this.resolveClass(kc.parent)
            kc.size = kc.parent.size
            kc.vt_count = kc.parent.vt_count
        }
        if kc.kind == "interface" {
            /* 接口 id 用"包名.接口名"的稳定哈希：与文件顺序、参与编译的文件集合
             * 无关，库单元的 .yar 缓存因此可以跨程序复用（顺序编号会把 id 编进
             * 缓存的目标文件，换个文件顺序就对不上，运行期接口派发崩溃）。 */
            kc.iface_id = this.ifaceIdOf(kc.pkg, kc.name)
            /* 接口方法（含父接口的） */
            for m in kc.node.kids {
                if m.kind == "imethod" {
                    var ms = new Sym(m.name, "imethod")
                    ms.pkg = kc.pkg
                    ms.decl = m
                    ms.ptypes = this.paramTypes(m)
                    ms.ret = this.resolveType(m.tref)
                    ms.owner = kc
                    kc.methods.add(ms)
                    kc.member_map[m.name] = ms
                } else if m.kind == "implements" {
                    /* 接口继承写法：interface A { B C } 已按 imethod 解析成签名，
                       这里仅记录名字以便诊断 */
                }
            }
            /* 接口的接口父（extends）：方法与额外父接口一并合入 */
            if kc.parent != nil && kc.parent.kind == "interface" {
                this.mergeIfaceMethods(kc, kc.parent)
            }
            for exn in kc.node.kids {
                if exn.kind != "extends" {
                    continue
                }
                if !this.class_map.has(exn.name) {
                    this.err(exn, "S0035", "未知的父接口 '" + exn.name + "'")
                    continue
                }
                var pk = this.class_map[exn.name]
                this.resolveClass(pk)
                if pk.kind != "interface" {
                    this.err(exn, "S0035", "接口只能聚合接口，'" + exn.name + "' 不是接口")
                    continue
                }
                this.mergeIfaceMethods(kc, pk)
            }
            kc.imethods = kc.methods
            kc.resolved = true
            kc.resolving = false
            this.cur_tparams = savedTp
            this.cur_src = savedSrc
            return
        }
        /* 类：字段与方法 */
        if kc.parent == nil {
            kc.size = this.hdr
        }
        for mem in kc.node.params {
            if mem.kind == "field" {
                var f = new Sym(mem.name, "field")
                f.decl = mem
                f.defNode = mem.a
                f.ty = this.resolveType(mem.tref)
                f.is_static = mem.flag
                f.owner = kc
                f.priv = mem.priv
                if !mem.flag {
                    f.off = kc.size
                    if f.ty != nil && f.ty.kind == "float" {
                        kc.size += 8
                    } else if f.ty != nil && (f.ty.kind == "tparam" || f.ty.kind == "gen") {
                        /* 泛型擦除字段：存 16 字节装箱值（tag + payload） */
                        kc.size += 16
                    } else {
                        kc.size += this.word
                    }
                }
                kc.fields.add(f)
                kc.member_map[mem.name] = f
            }
        }
        for mem in kc.node.params {
            if mem.kind == "method" || mem.kind == "init" || mem.kind == "getter" ||
               mem.kind == "setter" || mem.kind == "deinit" {
                if mem.kind == "deinit" {
                    /* deinit()：析构钩子，离开作用域时由代码生成调用 */
                    mem.name = "deinit"
                }
                var m = new Sym(mem.name, "method")
                m.pkg = kc.pkg
                if mem.kind == "init" {
                    m.kind = "init"
                }
                m.decl = mem
                m.owner = kc
                m.priv = mem.priv
                m.is_static = mem.flag
                m.ptypes = this.paramTypes(mem)
                m.ret = this.resolveType(mem.tref)
                if mem.kind == "init" || mem.kind == "setter" || mem.kind == "deinit" {
                    m.ret = this.t_void
                }
                if !m.is_static && mem.kind != "init" && mem.kind != "deinit" {
                    var inherited: Sym = nil
                    if kc.parent != nil {
                        inherited = kc.parent.findMethod(mem.name)
                    }
                    if inherited != nil && inherited.is_virtual {
                        m.is_virtual = true
                        m.vt_slot = inherited.vt_slot
                    } else {
                        m.is_virtual = true
                        m.vt_slot = kc.vt_count
                        kc.vt_count += 1
                    }
                }
                kc.methods.add(m)
                kc.member_map[mem.name] = m
                if mem.is_async {
                    m.is_async = true
                    this.makeMethodThunk(kc, m)
                }
            }
        }
        kc.resolved = true
        kc.resolving = false
        this.cur_tparams = savedTp
        this.cur_pkg = savedPkg
        this.cur_src = savedSrc
    }

    /* 接口聚合：把父接口的方法并入子接口（同名以子接口声明为准） */
    mergeIfaceMethods(kc: KClass, pk: KClass): void {
        for pm in pk.methods {
            if !kc.member_map.has(pm.name) {
                kc.methods.add(pm)
                kc.member_map[pm.name] = pm
            }
        }
    }

    /* 接口 id：名字的 31 位 FNV-1a（0 保留为"无接口"） */
    ifaceIdOf(pkg: string, name: string): int {
        var s = pkg + "." + name
        var h = 2166136261
        var i = 0
        while i < s.length {
            h = ((h ^ s.charCodeAt(i)) * 16777619) & 4294967295
            i += 1
        }
        var id = h & 2147483647
        if id == 0 {
            id = 1
        }
        return id
    }

    /* 全局接口布局签名：所有**声明**（不要求已解析）的接口按
     * 「名字:id:方法声明顺序」排序后哈希。库单元里生成的 itab 与接口 id
     * 依赖这个全局事实，因此要并入 .yar 指纹。
     * 注意只能用声明信息（class_map/classes 在 declareTop 就填好），
     * 用 kc.methods 会随"本程序实际解析了哪些类型"变化 → 缓存永不命中。 */
    ifaceSignature(): int {
        var parts: Vector<string> = []
        for kc in this.classes {
            if kc.kind != "interface" || kc.node == nil {
                continue
            }
            var s = kc.name + ":" + (string)this.ifaceIdOf(kc.pkg, kc.name)
            for m in kc.node.kids {
                if m.kind == "imethod" {
                    s = s + "," + m.name
                }
            }
            parts.add(s)
        }
        var i = 1
        while i < parts.length {
            var v = parts[i]
            var j = i - 1
            while j >= 0 && v < parts[j] {
                parts[j + 1] = parts[j]
                j -= 1
            }
            parts[j + 1] = v
            i += 1
        }
        var h = 2166136261
        var k = 0
        while k < parts.length {
            var p = parts[k]
            var m2 = 0
            while m2 < p.length {
                h = ((h ^ p.charCodeAt(m2)) * 16777619) & 4294967295
                m2 += 1
            }
            k += 1
        }
        return h
    }

    /* 计算类实现了哪些接口（结构匹配） */
    computeIfaces(): void {
        for kc in this.classes {
            if kc.kind != "class" || !kc.resolved {
                continue
            }
            for iface in this.classes {
                if iface.kind != "interface" {
                    continue
                }
                var ok = true
                for im in iface.methods {
                    if kc.findMethod(im.name) == nil {
                        ok = false
                    }
                }
                if ok {
                    kc.ifaces.add(iface)
                }
            }
        }
    }

    /* new Map<K,V>() / new Vector<T>() / new uint8[n] 等内建集合与原生数组 */
    builtinNewType(name: string, tr: TypeRef): T {
        /* 原生数组：new T[N]（定长）与 new T[](n)（变长，长度取表达式） */
        if tr.hasLen || name.endsWith("[]") {
            return this.resolveType(tr)
        }
        if name == "Map" {
            var m = new T("map", "Map")
            if tr.args.length > 0 {
                m.elem = this.resolveType(tr.args[0])
            } else {
                m.elem = this.t_string
            }
            if tr.args.length > 1 {
                m.elem2 = this.resolveType(tr.args[1])
            } else {
                m.elem2 = this.t_any
            }
            return m
        }
        if name == "Set" {
            var s = new T("set", "Set")
            if tr.args.length > 0 {
                s.elem = this.resolveType(tr.args[0])
            } else {
                s.elem = this.t_any
            }
            return s
        }
        if name == "Vector" || name == "List" {
            var a = new T("array", "Vector")
            if tr.args.length > 0 {
                a.elem = this.resolveType(tr.args[0])
            } else {
                a.elem = this.t_any
            }
            return a
        }
        if name == "Buffer" {
            /* 二进制字节缓冲：编译器自带汇编器/链接器用它写 COFF、PE */
            return new T("buffer", "Buffer")
        }
        return nil
    }

    /* ------------------------------------------------------------ 表达式 */

    /* 在外层（闭包创建点所在）作用域里查找符号 */
    lookupOuter(name: string): Sym {
        if this.outer_scopes.length == 0 {
            return nil
        }
        var frames = this.outer_scopes[this.outer_scopes.length - 1]
        var i = frames.length - 1
        while i >= 0 {
            if frames[i].has(name) {
                return frames[i][name]
            }
            i -= 1
        }
        if this.globals.has(name) {
            return this.globals[name]
        }
        return nil
    }

    /* 外层作用域栈里哪一层定义了 name（找不到返回 -1） */
    outerLevelOf(name: string): int {
        var lv = this.outer_scopes.length - 1
        while lv >= 0 {
            var frames = this.outer_scopes[lv]
            var i = frames.length - 1
            while i >= 0 {
                if frames[i].has(name) {
                    return lv
                }
                i -= 1
            }
            lv -= 1
        }
        return -1
    }

    outerScopeSym(lv: int, name: string): Sym {
        var frames = this.outer_scopes[lv]
        var i = frames.length - 1
        while i >= 0 {
            if frames[i].has(name) {
                return frames[i][name]
            }
            i -= 1
        }
        return nil
    }

    /* 跨层捕获：逐层把外层变量捕获进中间闭包，返回最内层闭包的 capture 符号 */
    captureChain(name: string, from: Node): Sym {
        var lv = this.outerLevelOf(name)
        if lv < 0 {
            return nil
        }
        var sym = this.outerScopeSym(lv, name)
        if sym == nil {
            return nil
        }
        var lvl = lv
        while lvl < this.lam_stack.length {
            var lm = this.lam_stack[lvl]
            if lm == nil {
                return nil
            }
            var idv = new Node("ident", from.line, from.col)
            idv.name = name
            idv.sym = sym
            idv.ty = sym.ty
            sym = this.captureVar(lm, sym, from, idv)
            lvl += 1
        }
        return sym
    }

    /* 把外层变量按值捕获进闭包：返回闭包体内的 capture 符号 */
    captureVar(lam: Node, src: Sym, from: Node, valExpr: Node): Sym {
        for c in lam.kids {
            if c.name == src.name {
                return c.sym
            }
        }
        var cap = new Node("capval", from.line, from.col)
        cap.name = src.name
        cap.sym = src
        cap.ty = src.ty
        cap.a = valExpr
        lam.kids.add(cap)
        var idx = lam.kids.length - 1
        var cs = new Sym(src.name, "capture")
        cs.ty = src.ty
        cs.slot = 1
        cs.off = 8 + idx * 8
        /* 在当前闭包作用域里可见 */
        this.define(cs)
        return cs
    }

    /* 匿名函数：提升为顶层函数（第 0 个形参是环境指针），按值捕获外层变量 */
    semaLambda(n: Node): T {
        var pts: Vector<T> = []
        for p in n.params {
            pts.add(this.resolveType(p.tref))
        }
        var rt = this.resolveType(n.tref)
        this.lam_count += 1
        var lname = "__lam" + (string)this.lam_count
        var fn = new Node("function", n.line, n.col)
        fn.name = lname
        var ep = new Node("param", n.line, n.col)
        ep.name = "__env"
        ep.tref = new TypeRef("int")
        fn.params.add(ep)
        for p2 in n.params {
            fn.params.add(p2)
        }
        fn.tref = n.tref
        fn.a = n.a
        var fs = new Sym(lname, "func")
        fs.pkg = n.pkg
        fs.decl = fn
        fs.ptypes = pts
        fs.ret = rt
        fs.is_lambda = true
        n.sym = fs
        var ft = new T("fn", "Function")
        for pt in pts {
            ft.args.add(pt)
        }
        ft.elem = rt
        n.ty = ft
        this.funcs.add(fs)
        /* 分析函数体：作用域栈 = [捕获层, 形参层]，外层栈另存 */
        var savedScopes = this.scopes
        var savedClass = this.cur_class
        var savedLam = this.cur_lambda
        /* 闭包体有独立的局部槽编号，结束后必须恢复外层计数（否则外层栈帧算小） */
        var savedLocals = this.local_count
        this.outer_scopes.add(savedScopes)
        this.lam_stack.add(n)
        this.scopes = []
        this.cur_lambda = n
        this.cur_class = nil
        this.local_count = 0
        this.pushScope()
        this.pushScope()
        var es = new Sym("__env", "param")
        es.ty = this.t_int
        es.decl = ep
        this.local_count = 1
        es.slot = 1
        this.define(es)
        ep.sym = es
        var pi = 0
        for p in n.params {
            var ps = new Sym(p.name, "param")
            if pi < pts.length {
                ps.ty = pts[pi]
            } else {
                ps.ty = this.t_any
            }
            ps.decl = p
            this.allocLocal(ps)
            this.define(ps)
            p.sym = ps
            pi += 1
        }
        var savedRet = this.cur_ret
        var savedFn = this.cur_fn
        this.cur_fn = fs
        this.cur_ret = rt
        this.semaBlock(n.a)
        this.cur_ret = savedRet
        this.cur_fn = savedFn
        fn.extra = this.local_count
        this.local_count = savedLocals
        this.popScope()
        this.popScope()
        this.scopes = savedScopes
        this.outer_scopes.remove(this.outer_scopes.length - 1)
        this.lam_stack.remove(this.lam_stack.length - 1)
        this.cur_class = savedClass
        this.cur_lambda = savedLam
        return ft
    }

    semaExpr(n: Node): T {
        if n == nil {
            return this.t_void
        }
        var k = n.kind
        if k == "int" {
            n.ty = this.t_int
            return this.t_int
        }
        if k == "float" {
            n.ty = this.t_float
            return this.t_float
        }
        if k == "string" {
            n.ty = this.t_string
            return this.t_string
        }
        if k == "bool" {
            n.ty = this.t_bool
            return this.t_bool
        }
        if k == "nil" {
            n.ty = this.t_nil
            return this.t_nil
        }
        if k == "this" {
            if this.cur_class == nil && this.cur_lambda != nil {
                /* 闭包内引用外层方法的 this：按值捕获 this 指针 */
                var ts = this.lookupOuter("this")
                if ts != nil {
                    var tv = new Node("this", n.line, n.col)
                    tv.ty = ts.ty
                    var cs2 = this.captureChain("this", n)
                    n.sym = cs2
                    n.ty = ts.ty
                    return n.ty
                }
            }
            if this.cur_class == nil {
                this.err(n, "S0010", "'this' 只能用于类方法内")
                n.ty = this.t_err
                return this.t_err
            }
            n.ty = this.classType(this.cur_class)
            return n.ty
        }
        if k == "super" {
            if this.cur_class == nil || this.cur_class.parent == nil {
                this.err(n, "S0011", "'super' 只能用于有父类的类方法内")
                n.ty = this.t_err
                return this.t_err
            }
            n.ty = this.classType(this.cur_class.parent)
            return n.ty
        }
        if k == "ident" {
            var s = this.lookup(n.name)
            if s == nil && this.cur_lambda != nil {
                /* 闭包里引用外层局部变量：按值捕获 */
                var os = this.lookupOuter(n.name)
                if os != nil && (os.kind == "var" || os.kind == "param" ||
                                 os.kind == "capture") {
                    var cs3 = this.captureChain(n.name, n)
                    if cs3 != nil {
                        s = cs3
                    }
                }
            }
            if s == nil {
                /* 局部符号优先；没有同名符号时才按模块命名空间解析 */
                if this.isModuleName(n.name) {
                    n.ty = new T("module", n.name)
                    return n.ty
                }
                /* 跨包符号必须带前缀：给出可操作的提示 */
                var hs = this.hiddenSym(n.name)
                if hs != nil {
                    this.err(n, "S0068", "'" + n.name + "' 属于模块 '" + hs.pkg +
                             "'：请写 " + hs.pkg + "." + n.name + "（import \"" + hs.pkg +
                             "\"），或 import { " + n.name + " } from \"" + hs.pkg + "\"")
                    n.ty = this.t_err
                    return this.t_err
                }
                this.err(n, "S0012", "未定义的标识符 '" + n.name + "'")
                n.ty = this.t_err
                return this.t_err
            }
            n.sym = s
            this.checkAccess(n, s.pkg, s.name, s.exported)
            this.checkPrivate(n, s)
            /* 函数名不再求值为"裸地址"：需要函数值时用匿名函数包装 */
            if s.kind == "func" {
                this.err(n, "S0062", "函数名 '" + s.name + "' 不能直接作为值：请用匿名函数包装（function(): void { f() }）")
                n.ty = this.t_err
                return this.t_err
            }
            if s.ty != nil {
                n.ty = s.ty
            } else {
                n.ty = this.t_any
            }
            return n.ty
        }
        if k == "is" {
            /* 运行期类型判定：x is T */
            this.semaExpr(n.a)
            var tt = this.resolveType(n.tref)
            n.ty = this.t_bool
            n.sym = new Sym(tt.name, "typecheck")
            n.sym.ty = tt
            return n.ty
        }
        if k == "as" {
            /* 受检转换：x as T（失败时 panic） */
            this.semaExpr(n.a)
            var ct = this.resolveType(n.tref)
            n.ty = ct
            return n.ty
        }
        if k == "await" {
            /* await 任务：等待线程结束并取回结果（无线程平台即时完成） */
            var at2 = this.semaExpr(n.a)
            if at2 != nil && at2.kind == "task" {
                if at2.elem == nil || at2.elem.kind == "void" {
                    n.ty = this.t_void
                } else {
                    n.ty = at2.elem
                }
            } else {
                n.ty = at2
            }
            return n.ty
        }
        if k == "member" {
            return this.semaMember(n)
        }
        if k == "index" {
            var ct = this.semaExpr(n.a)
            var it = this.semaExpr(n.b)
            if ct.kind == "gen" && ct.elem != nil {
                ct = ct.elem
            }
            var useBox = ct.cls != nil
            if ct.kind == "narr" {
                /* 原生数组下标直接给出元素值（不做装箱） */
                n.ty = ct.elem
                if n.ty == nil {
                    n.ty = this.t_any
                }
            } else if ct.kind == "array" {
                if useBox {
                    n.ty = this.boxedOf(ct.elem)
                } else {
                    n.ty = ct.elem
                }
                if n.ty == nil {
                    n.ty = this.t_any
                }
            } else if ct.kind == "map" {
                if useBox {
                    n.ty = this.boxedOf(ct.elem2)
                } else {
                    n.ty = ct.elem2
                }
                if n.ty == nil {
                    n.ty = this.t_any
                }
            } else if ct.kind == "string" {
                n.ty = this.t_string
            } else if ct.kind == "any" {
                n.ty = this.t_any
            } else {
                this.err(n, "S0013", "类型 '" + ct.describe() + "' 不支持下标访问")
                n.ty = this.t_err
            }
            return n.ty
        }
        if k == "call" {
            var cv = this.semaCall(n)
            this.checkNarrArgs(n)
            return cv
        }
        if k == "new" {
            var cls_name = n.tref.name
            if this.class_map.has(cls_name) {
                var kc = this.class_map[cls_name]
                this.resolveClass(kc)
                n.sym = new Sym(cls_name, "class")
                n.sym.owner = kc
                n.ty = this.classTypeWith(kc, n.tref)
                for a in n.params {
                    this.semaExpr(a)
                }
                return n.ty
            }
            var builtin = this.builtinNewType(cls_name, n.tref)
            if builtin != nil {
                n.ty = builtin
                for a in n.params {
                    this.semaExpr(a)
                }
                return builtin
            }
            this.err(n, "S0015", "未知类型 '" + cls_name + "'")
            n.ty = this.t_err
            return this.t_err
        }
        if k == "cast" {
            var to = this.resolveType(n.tref)
            var from = this.semaExpr(n.a)
            n.ty = to
            n.extra = 0
            return to
        }
        if k == "unary" {
            var at = this.semaExpr(n.a)
            if n.op == "!" {
                n.ty = this.t_bool
                return n.ty
            }
            if at != nil && at.kind == "gen" && at.elem != nil {
                at = at.elem
            }
            n.ty = at
            return at
        }
        if k == "binary" {
            if n.op == ".." || n.op == "..=" {
                this.semaExpr(n.a)
                this.semaExpr(n.b)
                n.ty = this.t_int
                return this.t_int
            }
            var lt = this.semaExpr(n.a)
            var rt = this.semaExpr(n.b)
            /* 运算按拆箱后的具体类型进行（容器元素取出后是装箱指针） */
            if lt != nil && lt.kind == "gen" && lt.elem != nil {
                lt = lt.elem
            }
            if rt != nil && rt.kind == "gen" && rt.elem != nil {
                rt = rt.elem
            }
            var op = n.op
            /* 原生数组与字面量拼接：字面量按另一侧的数组类型生成 */
            if op == "+" && lt != nil && rt != nil {
                if lt.kind == "narr" {
                    this.adaptLit(n.b, lt)
                    rt = n.b.ty
                } else if rt.kind == "narr" {
                    this.adaptLit(n.a, rt)
                    lt = n.a.ty
                }
            }
            if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" ||
               op == "&&" || op == "||" {
                n.ty = this.t_bool
                return this.t_bool
            }
            if op == "+" && (lt.kind == "string" || rt.kind == "string") {
                n.ty = this.t_string
                return this.t_string
            }
            /* 原生数组拼接：a + b 产生新数组（元素宽度必须一致） */
            if op == "+" && lt.kind == "narr" && rt.kind == "narr" {
                if lt.esz != rt.esz {
                    this.err(n, "S0066", "数组拼接要求元素宽度一致：'" +
                             lt.describe() + "' 与 '" + rt.describe() + "'")
                    n.ty = lt
                    return lt
                }
                n.ty = lt
                return lt
            }
            /* 只有一侧是原生数组：拒绝（否则会被当成指针加法） */
            if op == "+" && (lt.kind == "narr" || rt.kind == "narr") {
                this.err(n, "S0068", "数组拼接要求两侧都是原生数组：'" +
                         lt.describe() + "' 与 '" + rt.describe() + "'")
                n.ty = this.t_err
                return this.t_err
            }
            if lt.isFloat() || rt.isFloat() {
                n.ty = this.t_float
                return this.t_float
            }
            n.ty = lt
            if n.ty == nil {
                n.ty = this.t_int
            }
            return n.ty
        }
        if k == "assign" {
            var lt2 = this.semaExpr(n.a)
            this.semaExpr(n.b)
            this.adaptLit(n.b, lt2)
            this.checkArrayFieldWrite(n)
            n.ty = lt2
            return lt2
        }
        if k == "ternary" {
            this.semaExpr(n.a)
            var t1 = this.semaExpr(n.b)
            var t2 = this.semaExpr(n.c)
            if t1 != nil && t1.kind == "gen" && t1.elem != nil {
                t1 = t1.elem
            }
            if t2 != nil && t2.kind == "gen" && t2.elem != nil {
                t2 = t2.elem
            }
            if t1.describe() == t2.describe() {
                n.ty = t1
            } else {
                n.ty = t1
            }
            return n.ty
        }
        if k == "arraylit" {
            var et = this.t_any
            var first = true
            for e in n.kids {
                var t = this.semaExpr(e)
                if first {
                    et = t
                    first = false
                }
            }
            var at = this.makeContainer("array", "Vector", et, nil)
            n.ty = at
            return at
        }
        if k == "maplit" {
            var kt = this.t_string
            var vt = this.t_any
            var firstk = true
            for kv in n.kids {
                var t1 = this.semaExpr(kv.a)
                var t2 = this.semaExpr(kv.b)
                if firstk {
                    kt = t1
                    vt = t2
                    firstk = false
                }
            }
            var mt = this.makeContainer("map", "Map", kt, vt)
            n.ty = mt
            return mt
        }
        if k == "addrof" {
            var it3 = this.semaExpr(n.a)
            var ptx = new T("ptr", "Ptr")
            ptx.elem = it3
            n.ty = ptx
            return ptx
        }
        if k == "deref" {
            var ptd = this.semaExpr(n.a)
            if ptd != nil && ptd.kind == "ptr" && ptd.elem != nil {
                n.ty = ptd.elem
            } else {
                n.ty = this.t_int
            }
            return n.ty
        }
        if k == "lambda" {
            return this.semaLambda(n)
        }
        if k == "preinc" || k == "postinc" {
            var it2 = this.semaExpr(n.a)
            n.ty = it2
            return it2
        }
        this.err(n, "S0016", "不支持的表达式（" + k + "）")
        n.ty = this.t_err
        return this.t_err
    }

    semaMember(n: Node): T {
        var base = n.a
        /* import 模块限定成员：pkg.name / 别名.name → 归一成包内全名
         * （同名的局部变量/参数/全局变量优先，模块别名被遮蔽） */
        if base.kind == "ident" && !this.isValueName(base.name) &&
           this.importAliasPkg(base.name).length > 0 {
            var ims = this.importMember(base.name, n.name)
            if ims != nil {
                n.kind = "ident"
                n.name = this.importAliasPkg(base.name) + "." + n.name
                n.a = nil
                return this.semaExpr(n)
            }
            /* 模块里的类/结构/枚举：fs.File、crypto.Hash */
            var ckey2 = this.importAliasPkg(base.name) + "." + n.name
            if this.class_map.has(ckey2) {
                var kc2 = this.class_map[ckey2]
                this.resolveClass(kc2)
                n.kind = "ident"
                if kc2.pkg.length > 0 {
                    n.name = kc2.pkg + "." + kc2.name
                } else {
                    n.name = kc2.name
                }
                n.a = nil
                return this.semaExpr(n)
            }
            /* 模块里的枚举类型：log.LogLevel（下一层 .INFO 由枚举常量分支处理） */
            var ekey3 = this.importAliasPkg(base.name) + "." + n.name
            if this.globals.has(ekey3) {
                n.kind = "ident"
                n.name = ekey3
                n.a = nil
                return this.semaExpr(n)
            }
            this.err(n, "S0047", "模块 '" + base.name + "' 没有成员 '" + n.name + "'")
            n.ty = this.t_err
            return this.t_err
        }
        /* 模块限定的枚举常量：log.LogLevel.INFO */
        if base.kind == "member" && base.a != nil && base.a.kind == "ident" &&
           !this.isValueName(base.a.name) {
            var ap3 = this.importAliasPkg(base.a.name)
            if ap3.length > 0 {
                var ek3 = ap3 + "." + base.name + "." + n.name
                if this.globals.has(ek3) {
                    var es3 = this.globals[ek3]
                    n.sym = es3
                    n.kind = "enumref"
                    n.ty = es3.ty
                    return n.ty
                }
            }
        }
        /* enum 常量：Kind.IDENT（模块里的枚举在用户代码里必须写 包名.Kind.IDENT） */
        if base.kind == "ident" && this.globals.has(base.name + "." + n.name) {
            var es = this.globals[base.name + "." + n.name]
            if !this.bareVisible(base.name, es.pkg) {
                this.err(n, "S0068", "'" + base.name + "." + n.name + "' 属于模块 '" +
                         es.pkg + "'：请写 " + es.pkg + "." + base.name + "." + n.name +
                         "（import \"" + es.pkg + "\"），或 import { " + base.name +
                         " } from \"" + es.pkg + "\"")
                n.ty = this.t_err
                return this.t_err
            }
            this.checkAccess(n, es.pkg, base.name, es.exported)
            n.sym = es
            n.kind = "enumref"
            n.ty = es.ty
            return n.ty
        }
        var bt = this.semaExpr(base)
        if bt.kind == "gen" && bt.elem != nil {
            bt = bt.elem
        }
        if bt.kind == "module" {
            n.sym = this.moduleBuiltin(bt.name, n.name)
            if n.sym == nil {
                this.err(n, "S0017", "模块 '" + bt.name + "' 没有成员 '" + n.name + "'")
                n.ty = this.t_err
                return this.t_err
            }
            n.ty = n.sym.ret
            return n.ty
        }
        /* Vector.from / Set.from / List.from 由运行时泛型类的静态方法提供 */
        if bt.cls != nil {
            var kc = bt.cls
            this.resolveClass(kc)
            var f = kc.findField(n.name)
            if f != nil {
                n.sym = f
                this.checkMemberPrivate(n, f)
                if f.ty != nil && f.ty.kind == "tparam" {
                    /* 泛型字段：运行期是 16 字节装箱值的地址 */
                    n.ty = this.boxedOf(this.subst(f.ty, bt))
                } else {
                    n.ty = this.subst(f.ty, bt)
                }
                return n.ty
            }
            var m = kc.findMethod(n.name)
            if m != nil {
                n.sym = m
                this.checkMemberPrivate(n, m)
                if m.ret != nil && m.ret.kind == "tparam" {
                    n.ty = this.boxedOf(this.subst(m.ret, bt))
                } else {
                    n.ty = this.subst(m.ret, bt)
                }
                return n.ty
            }
            /* 属性访问器：obj.prop 走 get_prop()（写入由赋值语句走 set_prop） */
            var gp = kc.findMethod("get_" + n.name)
            if gp != nil {
                n.sym = gp
                n.flag = true
                if gp.ret != nil && gp.ret.kind == "tparam" {
                    n.ty = this.boxedOf(this.subst(gp.ret, bt))
                } else if gp.ret != nil {
                    n.ty = this.subst(gp.ret, bt)
                } else {
                    n.ty = this.t_err
                }
                return n.ty
            }
            var sp0 = kc.findMethod("set_" + n.name)
            if sp0 != nil {
                this.err(n, "S0021", "属性 '" + n.name + "' 只写（只定义了 set），不能读取")
                n.ty = this.t_err
                return this.t_err
            }
            if kc.parent != nil && kc.parent.kind == "interface" {
                var im = kc.parent.member_map
                if im.has(n.name) {
                    n.sym = im[n.name]
                    n.ty = this.subst(n.sym.ret, bt)
                    return n.ty
                }
            }
            this.err(n, "S0018", "类型 '" + kc.name + "' 没有成员 '" + n.name + "'")
            n.ty = this.t_err
            return this.t_err
        }
        /* 内建集合/字符串的成员：length/size 等按属性使用 */
        var b = this.builtinFor(bt, n.name)
        if b != nil {
            n.sym = b
            n.ty = b.ret
            return n.ty
        }
        this.err(n, "S0019", "类型 '" + bt.describe() + "' 没有成员 '" + n.name + "'")
        n.ty = this.t_err
        return this.t_err
    }

    /* 实参整理：
     *   1) 命名实参 name: value 按形参名重排为位置实参；
     *   2) 实参少于形参时，用形参的默认值表达式补齐。 */
    arrangeArgs(n: Node, declParams: Vector<Node>): void {
        if declParams.length == 0 {
            return
        }
        var hasNamed = false
        for a in n.params {
            if a.kind == "namedarg" {
                hasNamed = true
            }
        }
        if hasNamed {
            var slots: Vector<Node> = []
            var k = 0
            while k < declParams.length {
                slots.add(nil)
                k += 1
            }
            var nextPos = 0
            for a in n.params {
                if a.kind == "namedarg" {
                    var idx = -1
                    var j = 0
                    while j < declParams.length {
                        if declParams[j].name == a.name {
                            idx = j
                        }
                        j += 1
                    }
                    if idx < 0 {
                        this.err(a, "S0031", "没有名为 '" + a.name + "' 的形参")
                    } else {
                        slots[idx] = a.a
                    }
                } else {
                    while nextPos < slots.length && slots[nextPos] != nil {
                        nextPos += 1
                    }
                    if nextPos < slots.length {
                        slots[nextPos] = a
                    }
                    nextPos += 1
                }
            }
            var out: Vector<Node> = []
            var m = 0
            while m < slots.length {
                if slots[m] != nil {
                    out.add(slots[m])
                } else if declParams[m].a != nil {
                    out.add(declParams[m].a)
                } else {
                    this.err(n, "S0032", "缺少实参 '" + declParams[m].name + "'")
                    out.add(slots[0])
                }
                m += 1
            }
            n.params = out
            return
        }
        if n.params.length >= declParams.length {
            return
        }
        /* 可变参数：只需补齐到 "..." 之前的固定形参，其余由调用点打包 */
        var req = declParams.length
        var vi = 0
        while vi < declParams.length {
            if declParams[vi].op == "..." {
                req = vi
                break
            }
            vi += 1
        }
        if n.params.length >= req {
            return
        }
        var padded: Vector<Node> = []
        for a2 in n.params {
            padded.add(a2)
        }
        var q = n.params.length
        while q < req {
            if declParams[q].a != nil {
                padded.add(declParams[q].a)
            } else {
                this.err(n, "S0032", "缺少实参 '" + declParams[q].name + "'")
            }
            q += 1
        }
        n.params = padded
    }

    /* 重载打分：数值越大越匹配 */
    ovScore(formal: T, actual: T): int {
        if actual == nil || formal == nil {
            return 0
        }
        if formal.kind == "tparam" {
            return 4
        }
        if formal.kind == "any" {
            return 2
        }
        if actual.kind == "nil" {
            if formal.isRef() {
                return 3
            }
            return -3
        }
        if formal.kind == "gen" || actual.kind == "gen" {
            return 1
        }
        if formal.kind == actual.kind {
            if formal.kind == "class" && formal.cls != nil && actual.cls != nil &&
               formal.cls != actual.cls {
                if this.isSubclass(actual.cls, formal.cls) {
                    return 6
                }
                return -2
            }
            return 8
        }
        if formal.isNumeric() && actual.isNumeric() {
            return 4
        }
        if formal.kind == "iface" && actual.cls != nil {
            if actual.cls != formal.cls && this.isImplOf(actual.cls, formal.cls) {
                return 7
            }
            return 5
        }
        return -4
    }

    isSubclass(c: KClass, base: KClass): bool {
        var p = c.parent
        while p != nil {
            if p == base {
                return true
            }
            p = p.parent
        }
        return false
    }

    isImplOf(c: KClass, iface: KClass): bool {
        for i in c.ifaces {
            if i == iface {
                return true
            }
        }
        return false
    }

    /* 从同名候选里挑一个最匹配的重载 */
    pickOverload(ovs: Vector<Sym>, n: Node): Sym {
        var hasNamed = false
        for a in n.params {
            if a.kind == "namedarg" {
                hasNamed = true
            }
        }
        if !hasNamed {
            for a in n.params {
                if a.ty == nil {
                    this.semaExpr(a)
                }
            }
        }
        var best: Sym = nil
        var bestScore = -100000
        for cand in ovs {
            if cand.decl == nil {
                continue
            }
            var total = cand.decl.params.length
            var req = 0
            var va = cand.varargs
            for p in cand.decl.params {
                if p.op == "..." {
                    va = true
                } else if p.a == nil {
                    req += 1
                }
            }
            var argc = n.params.length
            if hasNamed {
                var okn = true
                for a in n.params {
                    if a.kind == "namedarg" {
                        var found = false
                        for p in cand.decl.params {
                            if p.name == a.name {
                                found = true
                            }
                        }
                        if !found {
                            okn = false
                        }
                    }
                }
                if !okn {
                    continue
                }
            } else if argc < req || (!va && argc > total) {
                continue
            }
            var score = 10
            var i = 0
            for a in n.params {
                if a.kind == "namedarg" {
                    if a.a != nil && a.a.ty != nil {
                        var pi = 0
                        while pi < cand.decl.params.length {
                            if cand.decl.params[pi].name == a.name && pi < cand.ptypes.length {
                                score += this.ovScore(cand.ptypes[pi], a.a.ty)
                            }
                            pi += 1
                        }
                    }
                } else if i < cand.ptypes.length && cand.decl.params[i].op != "..." {
                    score += this.ovScore(cand.ptypes[i], a.ty)
                }
                i += 1
            }
            if total > argc {
                score -= (total - argc)
            }
            if score > bestScore {
                bestScore = score
                best = cand
            }
        }
        return best
    }

    semaCall(n: Node): T {
        var callee = n.a
        /* rt_mem_fnaddr(f)：显式取顶层函数地址（底层原语，仅运行时/线程入口用）。
         * 语言层不再有"函数名隐式求值为地址"的规则。 */
        if callee.kind == "ident" && callee.name == "rt_mem_fnaddr" {
            var fa = new Sym("rt_mem_fnaddr", "builtin")
            fa.cname = "yi_addr_of"
            fa.ret = this.t_int
            n.sym = fa
            if n.params.length != 1 || n.params[0].kind != "ident" {
                this.err(n, "S0021", "rt_mem_fnaddr 需要 1 个函数名")
                n.ty = this.t_int
                return this.t_int
            }
            var fs2 = this.lookup(n.params[0].name)
            if fs2 == nil || (fs2.kind != "func" && fs2.kind != "extern") {
                this.err(n, "S0021", "rt_mem_fnaddr 的参数必须是顶层函数名")
                n.ty = this.t_int
                return this.t_int
            }
            n.params[0].sym = fs2
            n.ty = this.t_int
            return this.t_int
        }
        /* rt_sys_call(n, a1..a6)：系统调用原语（Linux/裸机平台文件使用），
         * 由代码生成直接编码 syscall 指令；实参个数可变。 */
        if callee.kind == "ident" && callee.name == "rt_sys_call" {
            var sy = new Sym("rt_sys_call", "builtin")
            sy.cname = "yi_sys_call"
            sy.ret = this.t_int
            n.sym = sy
            for pa in n.params {
                this.semaExpr(pa)
            }
            n.ty = this.t_int
            return this.t_int
        }
        /* super(...)：调用父类构造（隐含 this 实参） */
        if callee.kind == "super" {
            if this.cur_class == nil || this.cur_class.parent == nil {
                this.err(callee, "S0034", "super(...) 只能用于有父类的类构造/方法内")
                n.ty = this.t_void
                return this.t_void
            }
            var parent = this.cur_class.parent
            this.resolveClass(parent)
            var pinit = parent.findMethod("init")
            if pinit == nil {
                n.ty = this.t_void
                return this.t_void
            }
            if pinit.decl != nil {
                this.arrangeArgs(n, pinit.decl.params)
            }
            for a0 in n.params {
                this.semaExpr(a0)
            }
            callee.sym = pinit
            n.sym = pinit
            n.flag = true
            n.ty = this.t_void
            return this.t_void
        }
        /* 普通函数 / 方法 */
        /* import 模块限定调用：pkg.fn(...) / 别名.fn(...) → 归一成包内全名再走普通调用 */
        if callee.kind == "member" && callee.a != nil && callee.a.kind == "ident" &&
           !this.isValueName(callee.a.name) &&
           this.importAliasPkg(callee.a.name).length > 0 {
            var ms = this.importMember(callee.a.name, callee.name)
            if ms != nil {
                callee.kind = "ident"
                callee.name = this.importAliasPkg(callee.a.name) + "." + callee.name
                callee.a = nil
            } else {
                this.err(callee, "S0047", "模块 '" + callee.a.name + "' 没有函数 '" +
                         callee.name + "'")
                n.ty = this.t_err
                return this.t_err
            }
        }
        if callee.kind == "ident" {
            if callee.name == "print" {
                n.sym = new Sym("print", "builtin")
                n.sym.cname = "yi_print"
                n.sym.ret = this.t_void
                for a in n.params {
                    this.semaExpr(a)
                }
                n.ty = this.t_void
                return n.ty
            }
            if callee.name == "assert" {
                n.sym = new Sym("assert", "builtin")
                n.sym.cname = "yi_assert"
                n.sym.ret = this.t_void
                for a in n.params {
                    this.semaExpr(a)
                }
                n.ty = this.t_void
                return n.ty
            }
            /* rt_invoke0(env)：按闭包值间接调用（无参）。仅供 runtime / os 包
             * 内部使用（线程入口等），语言层不再暴露"裸函数地址"规则。 */
            if callee.name == "rt_invoke0" && (this.cur_pkg == "runtime" || this.cur_pkg == "os" || this.cur_pkg == "thread") {
                var ci = new Sym("rt_invoke0", "builtin")
                ci.cname = "yi_closure_call"
                ci.ret = this.t_int
                var cip: Vector<T> = []
                cip.add(this.t_int)
                ci.ptypes = cip
                n.sym = ci
                for a in n.params {
                    this.semaExpr(a)
                }
                if n.params.length != 1 {
                    this.err(n, "S0021", "rt_invoke0 需要 1 个参数（闭包值）")
                }
                n.ty = this.t_int
                return n.ty
            }
            /* rt_invoke1(addr, arg)：按函数地址带一个整型实参调用。
             * 仅供 runtime / os 包内部使用（无线程平台的 async 任务同步执行）。 */
            if callee.name == "rt_invoke1" && (this.cur_pkg == "runtime" || this.cur_pkg == "os" || this.cur_pkg == "thread") {
                var cj = new Sym("rt_invoke1", "builtin")
                cj.cname = "yi_call_ptr1"
                cj.ret = this.t_int
                n.sym = cj
                for a2 in n.params {
                    this.semaExpr(a2)
                }
                if n.params.length != 2 {
                    this.err(n, "S0021", "rt_invoke1 需要 2 个参数（函数地址、整型实参）")
                }
                n.ty = this.t_int
                return n.ty
            }
            var s = this.lookup(callee.name)
            if s == nil && this.cur_lambda != nil {
                var cs4 = this.captureChain(callee.name, callee)
                if cs4 != nil {
                    s = cs4
                }
            }
            if s == nil {
                var hf = this.hiddenSym(callee.name)
                if hf != nil {
                    this.err(callee, "S0068", "'" + callee.name + "' 属于模块 '" + hf.pkg +
                             "'：请写 " + hf.pkg + "." + callee.name + "（import \"" + hf.pkg +
                             "\"），或 import { " + callee.name + " } from \"" + hf.pkg + "\"")
                    n.ty = this.t_err
                    return this.t_err
                }
                this.err(callee, "S0020", "未定义的函数 '" + callee.name + "'")
                n.ty = this.t_err
                return this.t_err
            }
            this.checkPrivate(callee, s)
            /* 运行时指令内建（mem.y 的 rt_mem_* 等）：登记时已标成 builtin，
             * 直接按签名调用，由代码生成内联成机器指令。 */
            if s.kind == "builtin" {
                callee.sym = s
                for ab in n.params {
                    this.semaExpr(ab)
                }
                n.sym = s
                n.ty = s.ret
                if n.ty == nil {
                    n.ty = this.t_void
                }
                return n.ty
            }
            /* 重载：按实参类型挑选候选 */
            if s.kind == "func" && s.ovs != nil && s.ovs.length > 1 {
                var pick = this.pickOverload(s.ovs, n)
                if pick != nil {
                    s = pick
                }
            }
            callee.sym = s
            callee.ty = nil
            /* 调用闭包/函数值：变量/形参/捕获的类型是 Function(...) */
            if s.kind == "var" || s.kind == "capture" || s.kind == "param" || s.kind == "local" {
                if s.ty != nil && s.ty.kind == "fn" {
                    for av in n.params {
                        this.semaExpr(av)
                    }
                    n.sym = s
                    n.ty = s.ty.elem
                    if n.ty == nil {
                        n.ty = this.t_void
                    }
                    return n.ty
                }
            }
            if s.kind == "func" || s.kind == "extern" {
                if s.decl != nil {
                    this.arrangeArgs(n, s.decl.params)
                }
                for a in n.params {
                    if a.ty == nil || a.kind == "namedarg" {
                        this.semaExpr(a)
                    }
                }
                /* 可变参数：把多余实参打包成数组 */
                if s.varargs && s.ptypes.length > 0 && n.params.length >= s.ptypes.length - 1 {
                    var fixedN = s.ptypes.length - 1
                    var packed = new Node("arraylit", n.line, n.col)
                    var kk = fixedN
                    while kk < n.params.length {
                        packed.kids.add(n.params[kk])
                        kk += 1
                    }
                    /* 元素按"声明的元素类型"求值：`...args: any` 不会把实参
                     * 统一成第一个实参的类型（否则 float/字符串会被截断）。 */
                    var packedT = s.ptypes[fixedN]
                    for pk in packed.kids {
                        this.semaExpr(pk)
                    }
                    packed.ty = packedT
                    var out2: Vector<Node> = []
                    var kk2 = 0
                    while kk2 < fixedN {
                        out2.add(n.params[kk2])
                        kk2 += 1
                    }
                    out2.add(packed)
                    n.params = out2
                }
                n.sym = s
                n.ty = s.ret
                if n.params.length != s.ptypes.length {
                    this.err(n, "S0021", "函数 '" + s.name + "' 需要 " + (string)s.ptypes.length +
                             " 个参数，实际 " + (string)n.params.length + " 个")
                }
                if s.is_async && !this.in_thunk {
                    /* async 函数调用：结果是任务（上下文指针），await 时取结果 */
                    n.ty = this.taskOf(s.ret)
                    return n.ty
                }
                /* 泛型函数：按实参类型推断类型参数，形参/返回值按装箱值传 */
                if s.decl != nil && s.decl.tparams.length > 0 {
                    var binds: Vector<T> = []
                    var bi = 0
                    while bi < s.decl.tparams.length {
                        binds.add(nil)
                        bi += 1
                    }
                    var ai = 0
                    while ai < n.params.length && ai < s.ptypes.length {
                        this.inferTp(s.ptypes[ai], n.params[ai].ty, s.decl.tparams, binds)
                        ai += 1
                    }
                    n.ptys = []
                    var pi = 0
                    while pi < s.ptypes.length {
                        var pt = s.ptypes[pi]
                        n.ptys.add(this.substVal(pt, s.decl.tparams, binds))
                        pi += 1
                    }
                    n.ty = this.substVal(s.ret, s.decl.tparams, binds)
                    this.checkNarrArgs(n)
                    /* where T: I 约束检查 */
                    if s.decl.where_tps != nil {
                        var wi = 0
                        while wi < s.decl.where_tps.length {
                            var bt = this.tpBind(binds, s.decl.tparams, s.decl.where_tps[wi])
                            var ifn = s.decl.where_ifs[wi]
                            if this.class_map.has(ifn) {
                                var ik = this.class_map[ifn]
                                if bt != nil && bt.cls != nil && !this.isImplOf(bt.cls, ik) &&
                                   !this.isSubclass(bt.cls, ik) {
                                    this.err(n, "S0043", "类型 '" + bt.describe() +
                                             "' 不满足泛型约束 '" + s.decl.where_tps[wi] +
                                             ": " + ifn + "'")
                                }
                            }
                            wi += 1
                        }
                    }
                    /* 类型实参全部推断出具体类型时单态化：克隆函数体按具体类型生成，
                     * 这样 Vector<U> 返回值、函数类型形参都能得到与调用点一致的 ABI。 */
                    if s.kind == "func" && s.decl.a != nil {
                        var concrete = true
                        var ci = 0
                        while ci < binds.length {
                            if binds[ci] == nil || binds[ci].kind == "tparam" ||
                               binds[ci].kind == "gen" {
                                concrete = false
                            }
                            ci += 1
                        }
                        if concrete {
                            var inst = this.instantiate(s, binds)
                            if inst != nil && inst.ret != nil {
                                n.sym = inst
                                n.ty = inst.ret
                                n.ptys = inst.ptypes
                                return n.ty
                            }
                        }
                    }
                }
                return n.ty
            }
            this.err(callee, "S0022", "'" + callee.name + "' 不是可调用对象")
            n.ty = this.t_err
            return this.t_err
        }
        if callee.kind == "member" {
            var base = callee.a
            var bt = this.semaExpr(base)
            callee.ty = bt
            if bt.kind == "gen" && bt.elem != nil {
                bt = bt.elem
            }
            /* super.method(...) */
            var is_super = base.kind == "super"
            /* where T: I 约束下的方法调用：按接口派发 */
            if bt.kind == "tparam" && this.cur_wheres.has(bt.name) {
                var ik = this.cur_wheres[bt.name]
                var im: Sym = nil
                if ik != nil {
                    this.resolveClass(ik)
                    im = ik.findMethod(callee.name)
                }
                if im != nil {
                    for a5 in n.params {
                        this.semaExpr(a5)
                    }
                    callee.sym = im
                    n.sym = im
                    n.ty = im.ret
                    n.ptys = im.ptypes
                    return n.ty
                }
            }
            var kc: KClass = nil
            if bt.cls != nil {
                kc = bt.cls
                this.resolveClass(kc)
            }
            if bt.kind == "module" {
                var mb = this.moduleBuiltin(bt.name, callee.name)
                if mb == nil {
                    this.err(callee, "S0017", "模块 '" + bt.name + "' 没有函数 '" + callee.name + "'")
                    n.ty = this.t_err
                    return n.ty
                }
                for a in n.params {
                    this.semaExpr(a)
                }
                callee.sym = mb
                n.sym = mb
                n.ty = mb.ret
                return n.ty
            }
            if kc != nil {
                var m = kc.findMethod(callee.name)
                if m != nil {
                    this.checkMemberPrivate(callee, m)
                }
                if m == nil {
                    this.err(callee, "S0023", "类型 '" + kc.name + "' 没有方法 '" + callee.name + "'")
                    n.ty = this.t_err
                    return n.ty
                }
                /* 方法重载 */
                if m.ovs != nil && m.ovs.length > 1 {
                    var pm = this.pickOverload(m.ovs, n)
                    if pm != nil {
                        m = pm
                    }
                }
                /* 形参名重排与默认值补齐（在实参语义分析之前完成） */
                if m.decl != nil {
                    this.arrangeArgs(n, m.decl.params)
                }
                for a3 in n.params {
                    if a3.ty == nil || a3.kind == "namedarg" {
                        this.semaExpr(a3)
                    }
                }
                callee.sym = m
                n.sym = m
                /* 返回类型是类型参数时，结果在运行期是装箱值指针，
                 * 语义类型记为装箱元素，使用处再做拆箱 */
                if m.ret != nil && m.ret.kind == "tparam" {
                    n.ty = this.boxedOf(this.subst(m.ret, bt))
                } else {
                    n.ty = this.subst(m.ret, bt)
                }
                n.flag = is_super
                /* 实参按形参（含泛型擦除后的装箱类型）转换 */
                n.ptys = []
                var pi = 0
                for a0 in n.params {
                    if pi < m.ptypes.length {
                        n.ptys.add(this.subst(m.ptypes[pi], bt))
                    } else {
                        n.ptys.add(nil)
                    }
                    pi += 1
                }
                if m.is_async && !this.in_thunk {
                    /* async 方法调用：结果同样是任务 */
                    n.ty = this.taskOf(n.ty)
                }
                this.checkNarrArgs(n)
                return n.ty
            }
            var b2 = this.builtinFor(bt, callee.name)
            if b2 == nil {
                this.err(callee, "S0024", "类型 '" + bt.describe() + "' 没有方法 '" + callee.name + "'")
                n.ty = this.t_err
                return n.ty
            }
            callee.sym = b2
            n.sym = b2
            for a4 in n.params {
                this.semaExpr(a4)
            }
            n.ty = b2.ret
            return n.ty
        }
        /* 调用一个已解析的成员（例如 this.f(...) 之外的形式） */
        var ft = this.semaExpr(callee)
        n.ty = ft
        return ft
    }

    /* 原生数组的元信息只读：数组长度在 new 时确定，用户代码不能写 length/cap 等字段 */
    checkArrayFieldWrite(n: Node): void {
        var t = n.a
        if t == nil || t.kind != "member" {
            return
        }
        if t.a == nil || t.a.ty == nil || t.a.ty.kind != "narr" {
            return
        }
        /* 运行时自身（Array 类方法与 runtime 包内的构造辅助）与 bytes 包
         * （字符串 ↔ byte[] 转换）允许写这些字段 */
        if this.cur_pkg == "runtime" || this.cur_pkg == "bytes" {
            return
        }
        var nm = t.name
        if nm == "length" || nm == "cap" || nm == "data" || nm == "esz" || nm == "etag" {
            this.err(n, "S0067", "原生数组的 '" + nm + "' 只读（长度在 new 时确定）")
        }
    }

    /* 上下文类型是原生数组时，把数组字面量的静态类型改成 Array<T>，
     * 代码生成据此直接构造紧凑数组（元素逐个写入）。 */
    adaptLit(n: Node, want: T): void {
        if n == nil || want == nil || want.kind != "narr" {
            return
        }
        if n.kind != "arraylit" {
            return
        }
        if n.ty != nil && n.ty.kind == "array" {
            n.ty = want
        }
    }

    /* 原生数组实参检查：元素宽度（1/8 字节）与元素种类必须与形参一致，
     * 否则 byte[] 与 int[] 这类布局不同的数组会被静默混用。 */
    checkNarrArgs(n: Node): void {
        var pts: Vector<T> = n.ptys
        if (pts == nil || pts.length == 0) && n.sym != nil {
            pts = n.sym.ptypes
        }
        if pts == nil {
            return
        }
        var i = 0
        while i < n.params.length && i < pts.length {
            var pt = pts[i]
            var at = n.params[i].ty
            if pt != nil && pt.kind == "narr" {
                /* 字面量实参按形参的原生数组类型生成 */
                this.adaptLit(n.params[i], pt)
                at = n.params[i].ty
            }
            if pt != nil && at != nil && pt.kind == "narr" && at.kind == "narr" {
                var bad = false
                if pt.esz != at.esz {
                    bad = true
                }
                var pm = pt.elem
                var am = at.elem
                if pm != nil && am != nil && pm.kind != am.kind &&
                   pm.kind != "any" && am.kind != "any" {
                    bad = true
                }
                if bad {
                    this.err(n.params[i], "S0066",
                             "原生数组类型不匹配：形参 '" + pt.describe() +
                             "'，实参 '" + at.describe() + "'")
                }
            }
            i += 1
        }
    }

    /* ------------------------------------------------------------ 语句 */

    allocLocal(s: Sym): void {
        this.local_count += 1
        s.slot = this.local_count
    }

    semaBlock(n: Node): void {
        this.pushScope()
        for s in n.kids {
            this.semaStmt(s)
        }
        this.popScope()
    }

    semaVar(n: Node): void {
        /* 解构声明：var (a, b) = 表达式 —— 从数组/序列按下标取出 */
        if n.op == "destructure" {
            var it = this.t_any
            if n.a != nil {
                it = this.semaExpr(n.a)
            }
            var elemT = this.t_any
            if it != nil {
                if it.kind == "array" || it.kind == "set" || it.kind == "narr" {
                    if it.elem != nil {
                        elemT = it.elem
                    }
                } else if it.kind == "gen" && it.elem != nil {
                    elemT = it.elem
                }
            }
            var idx = 0
            for dv in n.kids {
                var dt = elemT
                if dv.tref != nil {
                    dt = this.resolveType(dv.tref)
                }
                var ds = new Sym(dv.name, "var")
                ds.ty = dt
                ds.decl = dv
                ds.off = idx
                this.allocLocal(ds)
                this.define(ds)
                dv.sym = ds
                dv.ty = dt
                dv.extra = idx
                idx += 1
            }
            n.ty = it
            return
        }
        var t = this.resolveType(n.tref)
        if n.a != nil {
            var it = this.semaExpr(n.a)
            if n.tref == nil {
                t = it
                /* 类型推断不保留"装箱元素"包装：变量里存的是拆箱后的值 */
                if t != nil && t.kind == "gen" && t.elem != nil {
                    t = t.elem
                }
            } else {
                /* 声明类型是原生数组时，数组字面量直接按 Array<T> 生成 */
                this.adaptLit(n.a, t)
            }
        }
        var s = new Sym(n.name, "var")
        s.ty = t
        s.decl = n
        this.allocLocal(s)
        this.define(s)
        n.sym = s
        n.ty = t
    }

    semaStmt(n: Node): void {
        if n == nil {
            return
        }
        var k = n.kind
        if k == "var" {
            this.semaVar(n)
            return
        }
        if k == "block" {
            this.semaBlock(n)
            return
        }
        if k == "if" {
            this.semaExpr(n.a)
            this.semaBlock(n.b)
            if n.c != nil {
                if n.c.kind == "if" {
                    this.pushScope()
                    this.semaStmt(n.c)
                    this.popScope()
                } else {
                    this.semaBlock(n.c)
                }
            }
            return
        }
        if k == "while" {
            this.semaExpr(n.a)
            this.loop_depth += 1
            this.semaBlock(n.b)
            this.loop_depth -= 1
            return
        }
        if k == "for" {
            this.pushScope()
            if n.a != nil {
                if n.a.kind == "var" {
                    this.semaVar(n.a)
                } else {
                    this.semaStmt(n.a)
                }
            }
            if n.b != nil {
                this.semaExpr(n.b)
            }
            if n.c != nil {
                this.semaExpr(n.c)
            }
            this.loop_depth += 1
            if n.d != nil {
                this.semaBlock(n.d)
            }
            this.loop_depth -= 1
            this.popScope()
            return
        }
        if k == "foreach" {
            this.pushScope()
            var it = this.semaExpr(n.a)
            /* 装箱元素（泛型擦除）先拆箱再判断可迭代性 */
            if it != nil && it.kind == "gen" && it.elem != nil {
                it = it.elem
            }
            var vt = this.t_any
            if it.kind == "array" {
                vt = it.elem
                if vt == nil {
                    vt = this.t_any
                }
            } else if it.kind == "narr" {
                vt = it.elem
                if vt == nil {
                    vt = this.t_any
                }
            } else if it.kind == "set" {
                vt = it.elem
                if vt == nil {
                    vt = this.t_any
                }
            } else if it.kind == "map" {
                vt = it.elem
                if vt == nil {
                    vt = this.t_any
                }
            } else if it.kind == "string" {
                vt = this.t_string
            } else if it.kind == "any" {
                vt = this.t_any
            } else if n.a.kind == "binary" && (n.a.op == ".." || n.a.op == "..=") {
                vt = this.t_int
            } else {
                this.err(n.a, "S0025", "类型 '" + it.describe() + "' 不可迭代")
            }
            var vs = new Sym(n.name, "var")
            vs.ty = vt
            vs.decl = n
            this.allocLocal(vs)
            this.define(vs)
            n.sym = vs
            if n.text.length > 0 {
                var ks = new Sym(n.text, "var")
                if it.kind == "map" && it.elem2 != nil {
                    ks.ty = it.elem2
                } else {
                    ks.ty = this.t_any
                }
                this.allocLocal(ks)
                this.define(ks)
                n.sym = ks
                /* 值变量放到 extra：用 a 的 sym 保存键，b 保存值 */
                n.extra = vs.slot
            }
            this.loop_depth += 1
            this.semaBlock(n.b)
            this.loop_depth -= 1
            this.popScope()
            return
        }
        if k == "switch" {
            var vt = this.semaExpr(n.a)
            n.ty = vt
            this.loop_depth += 1
            for c in n.kids {
                if c.kind == "case" {
                    for v in c.kids {
                        var ct = this.semaExpr(v)
                        if vt != nil && ct != nil && ct.kind != vt.kind {
                            this.err(v, "S0033", "case 值类型 '" + ct.describe() +
                                     "' 与 switch 值类型 '" + vt.describe() + "' 不一致")
                        }
                    }
                }
                this.pushScope()
                for s in c.params {
                    this.semaStmt(s)
                }
                this.popScope()
            }
            this.loop_depth -= 1
            return
        }
        if k == "defer" {
            if n.a != nil {
                if n.a.kind == "block" {
                    this.pushScope()
                    for s in n.a.kids {
                        this.semaStmt(s)
                    }
                    this.popScope()
                } else {
                    this.semaExpr(n.a)
                }
            }
            return
        }
        if k == "throw" {
            if n.a != nil {
                this.semaExpr(n.a)
                /* throw 只接受 Error 及其派生类（异常对象的统一基类） */
                if !this.isErrorType(n.a.ty) {
                    this.err(n, "S0063", "throw 只能抛出 Error（或其派生类），不能抛出 " +
                             this.typeNameOf(n.a.ty))
                }
            }
            return
        }
        if k == "using" {
            this.pushScope()
            var ut = this.resolveType(n.tref)
            var it2 = this.semaExpr(n.a)
            if n.tref == nil {
                ut = it2
            }
            var us = new Sym(n.name, "var")
            us.ty = ut
            us.decl = n
            this.allocLocal(us)
            this.define(us)
            n.sym = us
            n.ty = ut
            if n.b != nil {
                this.semaBlock(n.b)
            }
            this.popScope()
            return
        }
        if k == "unsafe" {
            if n.a != nil {
                this.semaBlock(n.a)
            }
            return
        }
        if k == "try" {
            if n.a != nil {
                this.semaBlock(n.a)
            }
            for ce in n.kids {
                this.pushScope()
                if ce.name.length > 0 {
                    var esy = new Sym(ce.name, "var")
                    if ce.tref != nil {
                        esy.ty = this.resolveType(ce.tref)
                    } else {
                        /* 省略类型：默认按异常基类 Error 处理 */
                        var ekc = this.errorClass()
                        if ekc != nil {
                            esy.ty = this.classType(ekc)
                        } else {
                            esy.ty = this.t_any
                        }
                    }
                    esy.decl = ce
                    this.allocLocal(esy)
                    this.define(esy)
                    ce.sym = esy
                }
                if ce.a != nil {
                    this.semaBlock(ce.a)
                }
                this.popScope()
            }
            if n.b != nil {
                this.semaBlock(n.b)
            }
            return
        }
        if k == "return" {
            if n.a != nil {
                this.semaExpr(n.a)
                this.adaptLit(n.a, this.cur_ret)
            }
            return
        }
        if k == "break" || k == "continue" {
            if this.loop_depth == 0 {
                this.err(n, "S0026", k + " 必须位于循环内")
            }
            return
        }
        if k == "exprstmt" {
            this.semaStmtExpr(n.a)
            return
        }
        if k == "test" {
            return
        }
        this.err(n, "S0027", "不支持的语句（" + k + "）")
    }

    /* 泛型函数调用：把形参里的类型参数 T 与实参类型对上。
     * 结构递归：容器元素（args/elem/elem2）与函数返回值都能对上。 */
    inferTp(formal: T, actual: T, tps: Vector<string>, binds: Vector<T>): void {
        if formal == nil || actual == nil {
            return
        }
        if formal.kind == "tparam" {
            var idx = this.tpIndex(tps, formal.name)
            if idx >= 0 && idx < binds.length && binds[idx] == nil {
                binds[idx] = actual
            }
            return
        }
        var i = 0
        while i < formal.args.length && i < actual.args.length {
            this.inferTp(formal.args[i], actual.args[i], tps, binds)
            i += 1
        }
        if formal.elem != nil && actual.elem != nil {
            this.inferTp(formal.elem, actual.elem, tps, binds)
        }
        if formal.elem2 != nil && actual.elem2 != nil {
            this.inferTp(formal.elem2, actual.elem2, tps, binds)
        }
    }

    tpIndex(tps: Vector<string>, name: string): int {
        var i = 0
        while i < tps.length {
            if tps[i] == name {
                return i
            }
            i += 1
        }
        return -1
    }

    /* 类型参数在当前调用点的绑定；推断不出来时退回 any */
    tpBind(binds: Vector<T>, tps: Vector<string>, name: string): T {
        var idx = this.tpIndex(tps, name)
        if idx < 0 || idx >= binds.length || binds[idx] == nil {
            return this.t_any
        }
        return binds[idx]
    }

    /* 用绑定表替换类型模板中的类型参数。
     * 容器（Vector/Set/Map）与函数签名递归处理：顶层类型参数换成装箱值 gen，
     * 容器元素位置直接换成绑定类型本身（元素在数组里就是装箱载荷的类型）。 */
    substVal(t: T, tps: Vector<string>, binds: Vector<T>): T {
        if t == nil {
            return nil
        }
        if t.kind == "tparam" {
            var idx = this.tpIndex(tps, t.name)
            if idx < 0 || idx >= binds.length || binds[idx] == nil {
                return t
            }
            return this.boxedOf(binds[idx])
        }
        if t.kind == "array" || t.kind == "set" || t.kind == "map" {
            var n = new T(t.kind, t.name)
            n.cls = t.cls
            n.width = t.width
            n.elem = this.substElemVal(t.elem, tps, binds)
            n.elem2 = this.substElemVal(t.elem2, tps, binds)
            var i = 0
            while i < t.args.length {
                n.args.add(this.substElemVal(t.args[i], tps, binds))
                i += 1
            }
            return n
        }
        if t.kind == "fn" {
            var f = new T("fn", t.name)
            var j = 0
            while j < t.args.length {
                f.args.add(this.substVal(t.args[j], tps, binds))
                j += 1
            }
            f.elem = this.substVal(t.elem, tps, binds)
            return f
        }
        return t
    }

    substElemVal(t: T, tps: Vector<string>, binds: Vector<T>): T {
        if t == nil {
            return nil
        }
        if t.kind == "tparam" {
            var idx = this.tpIndex(tps, t.name)
            if idx < 0 || idx >= binds.length || binds[idx] == nil {
                return t
            }
            return binds[idx]
        }
        if t.kind == "array" || t.kind == "set" || t.kind == "map" {
            return this.substVal(t, tps, binds)
        }
        return t
    }

    /* ------------------------------------------------------- async / await */

    /* 任务类型 Task<R>：运行期值是任务上下文指针 */
    taskOf(t: T): T {
        var tt = new T("task", "Task")
        tt.elem = t
        return tt
    }

    /* 合成 AST：运行时内存原语调用（mem.y 的 rt_mem_*）
     * 上下文里的实参/结果都是裸 8 字节槽，需要按类型读/写。 */
    memCall(name: string, args: Vector<Node>): Node {
        var callN = new Node("call", 0, 0)
        var fn = new Node("ident", 0, 0)
        if name == "load" {
            fn.name = "rt_mem_load"
        } else if name == "store" {
            fn.name = "rt_mem_store"
        } else if name == "asString" {
            fn.name = "rt_mem_as_string"
        } else if name == "bitsF64" {
            fn.name = "rt_mem_bits_f64"
        } else if name == "f64Bits" {
            fn.name = "rt_mem_f64_bits"
        } else {
            fn.name = name
        }
        callN.a = fn
        callN.params = args
        return callN
    }

    ctxIdent(line: int, col: int): Node {
        var c = new Node("ident", line, col)
        c.name = "zzctx"
        return c
    }

    intLit(v: int): Node {
        var n = new Node("int", 0, 0)
        n.ival = v
        return n
    }

    /* 为 async 函数生成线程入口：
     *   function f$thunk(zzctx: int): int
     * 上下文布局：[0]=线程句柄 [8]=结果 [16+8*i]=第 i 个实参
     * 无线程平台由 runtime 的 rt_task_spawn 同步调用它。 */
    makeThunk(fs: Sym): void {
        var d = fs.decl
        var fn = new Node("function", d.line, d.col)
        fn.name = fs.name + "$thunk"
        fn.pkg = d.pkg
        fn.src = d.src
        var cp = new Node("param", d.line, d.col)
        cp.name = "zzctx"
        cp.tref = new TypeRef("int")
        fn.params.add(cp)
        fn.tref = new TypeRef("int")
        var body = new Node("block", d.line, d.col)
        var names: Vector<string> = []
        var i = 0
        while i < d.params.length {
            var pd = d.params[i]
            var vd = new Node("var", pd.line, pd.col)
            vd.op = "var"
            vd.name = "zza" + (string)i
            vd.tref = pd.tref
            var ld = this.memCall("load", [this.ctxIdent(pd.line, pd.col),
                                          this.intLit(16 + 8 * i)])
            if fs.ptypes[i] != nil && fs.ptypes[i].kind == "float" {
                vd.a = this.memCall("bitsF64", [ld])
            } else if fs.ptypes[i] != nil && fs.ptypes[i].kind == "string" {
                /* 字符串是指针：位直通，避免被当成数字格式化 */
                vd.a = this.memCall("asString", [ld])
            } else {
                vd.a = ld
            }
            body.kids.add(vd)
            names.add(vd.name)
            i += 1
        }
        var callN = new Node("call", d.line, d.col)
        var cid = new Node("ident", d.line, d.col)
        if fs.pkg.length > 0 {
            cid.name = fs.pkg + "." + fs.name
        } else {
            cid.name = fs.name
        }
        callN.a = cid
        for nm in names {
            var an = new Node("ident", d.line, d.col)
            an.name = nm
            callN.params.add(an)
        }
        if fs.ret == nil || fs.ret.kind == "void" {
            var stv = new Node("exprstmt", d.line, d.col)
            stv.a = callN
            body.kids.add(stv)
        } else {
            var rv = new Node("var", d.line, d.col)
            rv.op = "var"
            rv.name = "zzr"
            rv.a = callN
            body.kids.add(rv)
            var st = new Node("exprstmt", d.line, d.col)
            var val = new Node("ident", d.line, d.col)
            val.name = "zzr"
            if fs.ret != nil && fs.ret.kind == "float" {
                st.a = this.memCall("store", [this.ctxIdent(d.line, d.col), this.intLit(8),
                                              this.memCall("f64Bits", [val])])
            } else {
                st.a = this.memCall("store", [this.ctxIdent(d.line, d.col), this.intLit(8),
                                              val])
            }
            body.kids.add(st)
        }
        var ret = new Node("return", d.line, d.col)
        ret.a = this.intLit(0)
        body.kids.add(ret)
        fn.a = body
        var ts = new Sym(fn.name, "func")
        ts.pkg = d.pkg
        ts.decl = fn
        var tps: Vector<T> = []
        tps.add(this.t_int)
        ts.ptypes = tps
        ts.ret = this.t_int
        fs.thunk = ts
        this.funcs.add(ts)
        this.pending.add(ts)
        this.prog.kids.add(fn)
    }

    /* 为 async 方法生成线程入口：
     *   function <方法名>$thunk(zzctx: int): int
     * 实例方法的上下文布局：[0]=线程句柄 [8]=结果 [16]=接收者 [24+8*i]=第 i 个实参
     * 静态方法没有接收者，布局与顶层 async 函数一致。 */
    makeMethodThunk(kc: KClass, m: Sym): void {
        var d = m.decl
        if kc.tparams.length > 0 {
            this.err(d, "S0048", "泛型类的 async 方法暂不支持（请先去掉类类型参数）")
            return
        }
        var isStatic = m.is_static
        var fn = new Node("function", d.line, d.col)
        fn.name = d.name + "$thunk"
        fn.pkg = kc.pkg
        fn.src = d.src
        var cp = new Node("param", d.line, d.col)
        cp.name = "zzctx"
        cp.tref = new TypeRef("int")
        fn.params.add(cp)
        fn.tref = new TypeRef("int")
        var body = new Node("block", d.line, d.col)
        var argBase = 16
        if !isStatic {
            /* var zzthis: Cls = (rt_mem_load(zzctx, 16) as Cls) */
            var tv = new Node("var", d.line, d.col)
            tv.op = "var"
            tv.name = "zzthis"
            tv.tref = new TypeRef(kc.name)
            var castN = new Node("as", d.line, d.col)
            castN.a = this.memCall("load", [this.ctxIdent(d.line, d.col), this.intLit(16)])
            castN.tref = new TypeRef(kc.name)
            tv.a = castN
            body.kids.add(tv)
            argBase = 24
        }
        var names: Vector<string> = []
        var i = 0
        while i < d.params.length {
            var pd = d.params[i]
            var vd = new Node("var", pd.line, pd.col)
            vd.op = "var"
            vd.name = "zza" + (string)i
            vd.tref = pd.tref
            var ld = this.memCall("load", [this.ctxIdent(pd.line, pd.col),
                                          this.intLit(argBase + 8 * i)])
            if m.ptypes[i] != nil && m.ptypes[i].kind == "float" {
                vd.a = this.memCall("bitsF64", [ld])
            } else if m.ptypes[i] != nil && m.ptypes[i].kind == "string" {
                vd.a = this.memCall("asString", [ld])
            } else {
                vd.a = ld
            }
            body.kids.add(vd)
            names.add(vd.name)
            i += 1
        }
        /* 调用目标：实例方法 zzthis.m(...)，静态方法 Cls.m(...) */
        var callN = new Node("call", d.line, d.col)
        var mbr = new Node("member", d.line, d.col)
        mbr.name = d.name
        var baseN = new Node("ident", d.line, d.col)
        if isStatic {
            baseN.name = kc.name
        } else {
            baseN.name = "zzthis"
        }
        mbr.a = baseN
        callN.a = mbr
        for nm in names {
            var an = new Node("ident", d.line, d.col)
            an.name = nm
            callN.params.add(an)
        }
        if m.ret == nil || m.ret.kind == "void" {
            var stv = new Node("exprstmt", d.line, d.col)
            stv.a = callN
            body.kids.add(stv)
        } else {
            var rv = new Node("var", d.line, d.col)
            rv.op = "var"
            rv.name = "zzr"
            rv.a = callN
            body.kids.add(rv)
            var st = new Node("exprstmt", d.line, d.col)
            var val = new Node("ident", d.line, d.col)
            val.name = "zzr"
            if m.ret.kind == "float" {
                st.a = this.memCall("store", [this.ctxIdent(d.line, d.col), this.intLit(8),
                                              this.memCall("f64Bits", [val])])
            } else {
                st.a = this.memCall("store", [this.ctxIdent(d.line, d.col), this.intLit(8),
                                              val])
            }
            body.kids.add(st)
        }
        var ret = new Node("return", d.line, d.col)
        ret.a = this.intLit(0)
        body.kids.add(ret)
        fn.a = body
        var ts = new Sym(fn.name, "func")
        ts.pkg = kc.pkg
        ts.decl = fn
        var tps: Vector<T> = []
        tps.add(this.t_int)
        ts.ptypes = tps
        ts.ret = this.t_int
        m.thunk = ts
        m.thunk_recv = !isStatic
        this.funcs.add(ts)
        this.pending.add(ts)
        this.prog.kids.add(fn)
    }

    /* 泛型单态化（实例化） */

    /* 类型实参编码成符号名安全的片段：i=int s=string a=Vector m=Map … */
    mangleT(t: T): string {
        if t == nil {
            return "o"
        }
        var k = t.kind
        if k == "int" {
            return "i"
        }
        if k == "uint" {
            return "u"
        }
        if k == "bool" {
            return "z"
        }
        if k == "float" {
            return "d"
        }
        if k == "string" {
            return "s"
        }
        if k == "any" {
            return "o"
        }
        if k == "nil" {
            return "n"
        }
        if k == "void" {
            return "v"
        }
        if k == "buffer" {
            return "b"
        }
        if k == "array" {
            return "a" + this.mangleT(t.elem)
        }
        if k == "set" {
            return "e" + this.mangleT(t.elem)
        }
        if k == "map" {
            return "m" + this.mangleT(t.elem) + this.mangleT(t.elem2)
        }
        if k == "ptr" {
            return "p" + this.mangleT(t.elem)
        }
        if k == "gen" {
            return "g" + this.mangleT(t.elem)
        }
        if k == "tparam" {
            return "t" + this.safeName(t.name)
        }
        if k == "fn" {
            var s = "f" + (string)t.args.length
            var i = 0
            while i < t.args.length {
                s = s + this.mangleT(t.args[i])
                i += 1
            }
            return s + "r" + this.mangleT(t.elem)
        }
        return "c" + this.safeName(t.name)
    }

    safeName(s: string): string {
        var out = ""
        var i = 0
        while i < s.length {
            var c = s.charCodeAt(i)
            if (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_' {
                out = out + s.substring(i, 1)
            } else {
                out = out + "_"
            }
            i += 1
        }
        return out
    }

    /* 当前生成单元（用户 "" / runtime / 包名）：实例符号按单元区分，避免重复定义 */
    unitTag(pkg: string): string {
        if pkg.length == 0 {
            return "u"
        }
        return this.safeName(pkg)
    }

    /* 按类型实参克隆泛型函数声明（含函数体），类型参数以 rt 直接绑定 */
    cloneTref(tr: TypeRef, tps: Vector<string>, binds: Vector<T>): TypeRef {
        if tr == nil {
            return nil
        }
        var n = new TypeRef(tr.name)
        n.count = tr.count
        n.hasLen = tr.hasLen
        var idx = this.tpIndex(tps, tr.name)
        if idx >= 0 && idx < binds.length && binds[idx] != nil {
            n.rt = binds[idx]
            return n
        }
        for a in tr.args {
            n.args.add(this.cloneTref(a, tps, binds))
        }
        return n
    }

    cloneNode(n: Node, tps: Vector<string>, binds: Vector<T>): Node {
        if n == nil {
            return nil
        }
        var c = new Node(n.kind, n.line, n.col)
        c.name = n.name
        c.op = n.op
        c.text = n.text
        c.ival = n.ival
        c.fval = n.fval
        c.flag = n.flag
        c.exported = n.exported
        c.inline_hint = false
        c.pkg = n.pkg
        c.count = n.count
        c.ovr = n.ovr
        c.is_async = n.is_async
        c.is_weak = n.is_weak
        c.src = n.src
        c.tref = this.cloneTref(n.tref, tps, binds)
        c.a = this.cloneNode(n.a, tps, binds)
        c.b = this.cloneNode(n.b, tps, binds)
        c.c = this.cloneNode(n.c, tps, binds)
        c.d = this.cloneNode(n.d, tps, binds)
        for k in n.kids {
            c.kids.add(this.cloneNode(k, tps, binds))
        }
        for p in n.params {
            c.params.add(this.cloneNode(p, tps, binds))
        }
        return c
    }

    /* 取得（或创建）泛型函数的单态实例；同一单元同类型实参只生成一份 */
    instantiate(s: Sym, binds: Vector<T>): Sym {
        var key = s.name
        var i = 0
        while i < binds.length {
            key = key + "__" + this.mangleT(binds[i])
            i += 1
        }
        var unit = ""
        if this.cur_fn != nil {
            unit = this.cur_fn.pkg
        }
        key = key + "__" + this.unitTag(unit)
        if this.insts.has(key) {
            return this.insts[key]
        }
        var clone = this.cloneNode(s.decl, s.decl.tparams, binds)
        clone.name = key
        clone.tparams = []
        clone.inline_hint = false
        clone.pkg = unit
        var inst = new Sym(key, "func")
        inst.pkg = unit
        inst.decl = clone
        this.insts[key] = inst
        this.funcs.add(inst)
        this.prog.kids.add(clone)
        this.pending.add(inst)
        var savedTp = this.cur_tparams
        this.cur_tparams = []
        inst.ptypes = this.paramTypes(clone)
        inst.ret = this.resolveType(clone.tref)
        this.cur_tparams = savedTp
        return inst
    }

    /* 表达式类型所属的类（泛型实参不影响：Vector<int> 仍是 Vector 类） */
    clsOfType(t: T): KClass {
        if t == nil {
            return nil
        }
        return t.cls
    }

    /* 表达式语句：赋值需要特殊处理（下标/字段目标） */
    semaStmtExpr(e: Node): void {
        if e != nil && e.kind == "assign" {
            /* 属性写入：obj.prop = v → set_prop(v)（没有同名字段时）。
             * 复合赋值（+= 等）仍按读取解析出 get_，由代码生成改调 set_。 */
            if e.op == "=" && e.a != nil && e.a.kind == "member" && e.a.a != nil {
                var recvT0 = this.semaExpr(e.a.a)
                var kc0 = this.clsOfType(recvT0)
                if kc0 != nil && kc0.findField(e.a.name) == nil {
                    var setter = kc0.findMethod("set_" + e.a.name)
                    if setter != nil {
                        this.resolveClass(kc0)
                        e.a.sym = setter
                        e.a.ty = this.t_void
                        this.semaExpr(e.b)
                        e.ty = this.t_void
                        return
                    }
                    if kc0.findMethod("get_" + e.a.name) != nil {
                        this.err(e.a, "S0022", "属性 '" + e.a.name + "' 只读（只定义了 get），不能赋值")
                        this.semaExpr(e.b)
                        e.ty = this.t_err
                        return
                    }
                }
            }
            var lt = this.semaExpr(e.a)
            var rt = this.semaExpr(e.b)
            this.adaptLit(e.b, lt)
            this.checkArrayFieldWrite(e)
            e.ty = lt
            return
        }
        if e != nil && (e.kind == "preinc" || e.kind == "postinc") {
            this.semaExpr(e.a)
            return
        }
        this.semaExpr(e)
    }

    /* ------------------------------------------------------------ 函数体 */

    checkFunction(s: Sym): void {
        var d = s.decl
        if d == nil || d.a == nil {
            return
        }
        var savedPkg = this.cur_pkg
        this.cur_pkg = s.pkg
        this.cur_fn = s
        this.cur_ret = s.ret
        var savedFnSrc = this.cur_src
        this.cur_src = d.src
        var savedInThunk = this.in_thunk
        this.in_thunk = s.name.endsWith("$thunk")
        this.cur_tparams = d.tparams
        this.cur_wheres = new Map<string, KClass>()
        if d.where_tps != nil {
            var wi = 0
            while wi < d.where_tps.length {
                if this.class_map.has(d.where_ifs[wi]) {
                    this.cur_wheres[d.where_tps[wi]] = this.class_map[d.where_ifs[wi]]
                } else {
                    this.err(d, "S0044", "未知约束接口 '" + d.where_ifs[wi] + "'")
                }
                wi += 1
            }
        }
        this.local_count = 0
        this.scopes = []
        this.pushScope()
        /* 参数 */
        var idx = 0
        for p in d.params {
            var ps = new Sym(p.name, "param")
            ps.ty = this.resolveType(p.tref)
            if p.op == "..." {
                ps.ty = this.makeContainer("array", "Vector", ps.ty, nil)
            }
            ps.decl = p
            this.allocLocal(ps)
            this.define(ps)
            p.sym = ps
            idx += 1
        }
        this.semaBlock(d.a)
        this.popScope()
        d.extra = this.local_count
        this.cur_fn = nil
        this.in_thunk = savedInThunk
        this.cur_pkg = savedPkg
        this.cur_src = savedFnSrc
    }

    checkMethod(c: KClass, m: Sym): void {
        var d = m.decl
        if d == nil || d.a == nil {
            return
        }
        var savedPkg = this.cur_pkg
        /* 诊断定位：方法体按所在类声明文件报错 */
        var savedSrcM = this.cur_src
        this.cur_src = d.src
        if this.cur_src.length == 0 && c.node != nil {
            this.cur_src = c.node.src
        }
        this.cur_pkg = c.pkg
        this.cur_fn = m
        this.cur_ret = m.ret
        this.cur_class = c
        this.cur_tparams = c.tparams
        this.cur_wheres = new Map<string, KClass>()
        if d.where_tps != nil {
            var wj = 0
            while wj < d.where_tps.length {
                if this.class_map.has(d.where_ifs[wj]) {
                    this.cur_wheres[d.where_tps[wj]] = this.class_map[d.where_ifs[wj]]
                } else {
                    this.err(d, "S0044", "未知约束接口 '" + d.where_ifs[wj] + "'")
                }
                wj += 1
            }
        }
        this.local_count = 0
        this.scopes = []
        this.pushScope()
        /* 隐藏参数 this */
        var selfSym = new Sym("this", "param")
        selfSym.ty = this.classType(c)
        this.allocLocal(selfSym)
        this.define(selfSym)
        for p in d.params {
            var ps = new Sym(p.name, "param")
            ps.ty = this.resolveType(p.tref)
            if p.op == "..." {
                ps.ty = this.makeContainer("array", "Vector", ps.ty, nil)
            }
            ps.decl = p
            this.allocLocal(ps)
            this.define(ps)
            p.sym = ps
        }
        this.semaBlock(d.a)
        this.popScope()
        d.extra = this.local_count
        this.cur_class = nil
        this.cur_tparams = []
        this.cur_pkg = savedPkg
        this.cur_src = savedSrcM
    }

    /* ------------------------------------------------------------ 主流程 */

    /* 全局变量初始化表达式：类型检查与（无显式类型时的）类型推断。
     * 之前这里完全没分析，导致 var g: Vector<int> = [] 的初始化器被丢弃。 */
    analyzeGlobals(): void {
        this.pushScope()
        for d in this.prog.kids {
            if d.kind != "global" || d.a == nil {
                continue
            }
            this.cur_pkg = d.pkg
            /* 诊断定位：初始化表达式按声明所在文件报错 */
            var savedSrc2 = this.cur_src
            this.cur_src = d.src
            var it = this.semaExpr(d.a)
            this.cur_src = savedSrc2
            var gs = d.sym
            if gs == nil {
                gs = this.globals[d.name]
            }
            if gs != nil && it != nil {
                if d.tref == nil || gs.ty == nil || gs.ty.kind == "void" {
                    gs.ty = it
                }
            }
            d.ty = it
        }
        this.popScope()
    }

    analyze(): bool {
        this.declareTop()
        this.setupFuncOverloads()
        for kc in this.classes {
            this.cur_pkg = kc.pkg
            this.resolveClass(kc)
            this.setupMethodOverloads(kc)
        }
        this.cur_pkg = ""
        this.computeIfaces()
        /* 字段默认值表达式类型检查（new 时由代码生成求值） */
        for kc in this.classes {
            if kc.kind != "class" {
                continue
            }
            this.cur_class = kc
            this.cur_pkg = kc.pkg
            this.cur_tparams = kc.tparams
            for f in kc.fields {
                if f.defNode != nil {
                    this.semaExpr(f.defNode)
                }
            }
            this.cur_class = nil
            this.cur_tparams = []
        }
        this.cur_pkg = ""
        var base: Vector<Sym> = []
        for s in this.funcs {
            base.add(s)
        }
        for s in base {
            if !s.is_lambda {
                this.checkFunction(s)
            }
        }
        this.cur_pkg = ""
        /* 单态化实例：分析过程中还会派生新实例，循环直到队列清空 */
        this.drainPending()
        for kc in this.classes {
            if kc.kind != "class" {
                continue
            }
            this.cur_pkg = kc.pkg
            for m in kc.methods {
                this.checkMethod(kc, m)
            }
        }
        this.cur_pkg = ""
        this.analyzeGlobals()
        this.drainPending()
        return this.errors == 0 && !this.bag.hasErrors()
    }

    drainPending(): void {
        var pi = 0
        while pi < this.pending.length {
            var inst = this.pending[pi]
            pi += 1
            if inst != nil && inst.decl != nil {
                this.checkFunction(inst)
            }
        }
    }
}
