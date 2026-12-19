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
    /* 泛型实参（class Array<string> 的 args[0] 是 string） */
    var args: Array<T>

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
               this.kind == "buffer" || this.kind == "any" || this.isBoxed()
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
                return "Array<" + this.elem.describe() + ">"
            }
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
    var ptypes: Array<T>
    var params: Array<Sym>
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
    }
}

class KClass {
    var name: string = ""
    var kind: string = ""
    /* 所属包（modules/<目录名>；runtime 与普通工程文件为空） */
    var pkg: string = ""
    var node: Node
    var parent: KClass
    var fields: Array<Sym>
    var methods: Array<Sym>
    var member_map: Map<string, Sym>
    var vt_count: int = 0
    var size: int = 24
    var iface_id: int = 0
    var ifaces: Array<KClass>
    var imethods: Array<Sym>
    var tparams: Array<string>
    var resolved: bool = false
    var resolving: bool = false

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
    var classes: Array<KClass>
    var class_map: Map<string, KClass>
    var globals: Map<string, Sym>
    /* 类型别名（alias）：声明处的 TypeRef 与已解析结果 */
    var alias_trefs: Map<string, TypeRef>
    var alias_map: Map<string, T>
    var funcs: Array<Sym>
    var scopes: Array<Map<string, Sym>>
    var cur_class: KClass
    var cur_fn: Sym
    var cur_ret: T
    var cur_tparams: Array<string>
    var local_count: int = 0
    var loop_depth: int = 0
    var next_iface_id: int = 1
    var errors: int = 0
    /* 目标字长与对象头大小：64 位 8/24，32 位 4/20 */
    var word: int = 8
    var hdr: int = 24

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
        this.scopes = []
        this.cur_class = nil
        this.cur_fn = nil
        this.cur_ret = nil
        this.cur_tparams = []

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
        this.bag.error(this.path, line, col, code, msg)
        this.errors += 1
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
        if this.globals.has(name) {
            return this.globals[name]
        }
        if this.class_map.has(name) {
            var kc = this.class_map[name]
            var s = new Sym(name, "class")
            s.ty = this.classType(kc)
            return s
        }
        return nil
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
        if t.kind == "array" || t.kind == "set" || t.kind == "map" {
            var n = new T(t.kind, t.name)
            n.cls = t.cls
            n.elem = this.substElem(t.elem, recv)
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
        if t.kind == "array" || t.kind == "set" || t.kind == "map" {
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
        if kc.name == "Array" || kc.name == "List" {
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
        var n = tr.name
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
        if n == "float" || n == "float32" || n == "float64" || n == "double" {
            return this.t_float
        }
        if n == "string" {
            return this.t_string
        }
        if n == "any" || n == "bytes" || n == "Object" {
            return this.t_any
        }
        if n == "nil" {
            return this.t_nil
        }
        if this.isTParam(n) {
            return this.paramType(n)
        }
        /* 类型别名 */
        var at = this.aliasOf(n)
        if at != nil {
            return at
        }
        /* 固定/动态数组后缀：T[] / T[N] */
        if n.endsWith("[]") {
            var el = this.resolveType(new TypeRef(n.substring(0, n.length - 2)))
            return this.makeContainer("array", "Array", el, nil)
        }
        /* 用户/运行时定义的类优先（泛型容器 Array/Map/Set/Buffer 亦由
         * runtime/ 以类形式提供） */
        if this.class_map.has(n) {
            return this.classTypeWith(this.class_map[n], tr)
        }
        if n == "Array" || n == "List" {
            var a = new T("array", "Array")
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
        if recv.kind == "string" {
            if name == "length" {
                s.cname = "yi_string_len"
                s.ret = this.t_int
                s.is_static = true
                return s
            }
            if name == "isEmpty" {
                s.cname = "yi_string_is_empty"
                s.ret = this.t_bool
                s.is_static = true
                return s
            }
            if name == "trim" {
                s.cname = "yi_string_trim"
                s.ret = this.t_string
                return s
            }
            if name == "toUpperCase" {
                s.cname = "yi_string_upper"
                s.ret = this.t_string
                return s
            }
            if name == "toLowerCase" {
                s.cname = "yi_string_lower"
                s.ret = this.t_string
                return s
            }
            if name == "toString" {
                s.cname = "yi_string_self"
                s.ret = this.t_string
                return s
            }
            if name == "contains" {
                s.cname = "yi_string_contains"
                s.ret = this.t_bool
                return s
            }
            if name == "startsWith" {
                s.cname = "yi_string_starts_with"
                s.ret = this.t_bool
                return s
            }
            if name == "endsWith" {
                s.cname = "yi_string_ends_with"
                s.ret = this.t_bool
                return s
            }
            if name == "indexOf" {
                s.cname = "yi_string_index_of"
                s.ret = this.t_int
                return s
            }
            if name == "charCodeAt" {
                s.cname = "yi_string_char_code_at"
                s.ret = this.t_int
                return s
            }
            if name == "charAt" {
                s.cname = "yi_string_at"
                s.ret = this.t_string
                return s
            }
            if name == "substring" {
                s.cname = "yi_string_substring"
                s.ret = this.t_string
                return s
            }
            if name == "replace" {
                s.cname = "yi_string_replace"
                s.ret = this.t_string
                return s
            }
            if name == "split" {
                s.cname = "yi_string_split"
                s.ret = this.makeContainer("array", "Array", this.t_string, nil)
                return s
            }
            if name == "toInt" {
                s.cname = "yi_string_to_int"
                s.ret = this.t_int
                return s
            }
            if name == "toFloat" {
                s.cname = "yi_string_to_float"
                s.ret = this.t_float
                return s
            }
            return nil
        }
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
                var kt = new T("array", "Array")
                kt.elem = recv.elem
                s.ret = kt
                return s
            }
            if name == "values" {
                s.cname = "yi_map_values"
                var vt = new T("array", "Array")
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
                var at = new T("array", "Array")
                at.elem = recv.elem
                s.ret = at
                return s
            }
            return nil
        }
        return nil
    }

    /* 模块静态函数：Math./os./File./Date./Timer./Number./Array.from/Set.from */
    moduleBuiltin(module: string, name: string): Sym {
        var s = new Sym(module + "." + name, "builtin")
        s.ret = this.t_void
        if module == "Math" {
            if name == "abs" {
                s.cname = "yi_math_abs"
                s.ret = this.t_int
                return s
            }
            if name == "min" {
                s.cname = "yi_math_min"
                s.ret = this.t_int
                return s
            }
            if name == "max" {
                s.cname = "yi_math_max"
                s.ret = this.t_int
                return s
            }
            if name == "floor" {
                s.cname = "yi_math_floor"
                s.ret = this.t_float
                return s
            }
            if name == "ceil" {
                s.cname = "yi_math_ceil"
                s.ret = this.t_float
                return s
            }
            if name == "round" {
                s.cname = "yi_math_round"
                s.ret = this.t_float
                return s
            }
            if name == "sqrt" {
                s.cname = "yi_math_sqrt"
                s.ret = this.t_float
                return s
            }
            if name == "pow" {
                s.cname = "yi_math_pow"
                s.ret = this.t_float
                return s
            }
            if name == "log" {
                s.cname = "yi_math_log"
                s.ret = this.t_float
                return s
            }
            if name == "log10" {
                s.cname = "yi_math_log10"
                s.ret = this.t_float
                return s
            }
            if name == "exp" {
                s.cname = "yi_math_exp"
                s.ret = this.t_float
                return s
            }
            if name == "random" {
                s.cname = "yi_math_random"
                s.ret = this.t_float
                return s
            }
            if name == "f64Bits" {
                /* 浮点数的 IEEE-754 位模式（汇编器写 .double 数据） */
                s.cname = "yi_f64_bits"
                s.ret = this.t_int
                return s
            }
            return nil
        }
        if module == "Number" {
            if name == "parseInt" {
                s.cname = "yi_number_parse_int"
                s.ret = this.t_int
                return s
            }
            if name == "parseFloat" {
                s.cname = "yi_number_parse_float"
                s.ret = this.t_float
                return s
            }
            if name == "toString" {
                s.cname = "yi_number_to_string"
                s.ret = this.t_string
                return s
            }
            return nil
        }
        if module == "Date" {
            if name == "now" || name == "timestamp" {
                s.cname = "yi_time_now"
                s.ret = this.t_int
                return s
            }
            if name == "format" {
                s.cname = "yi_time_format"
                s.ret = this.t_string
                return s
            }
            return nil
        }
        if module == "Timer" {
            if name == "sleep" {
                s.cname = "yi_timer_sleep"
                s.ret = this.t_int
                return s
            }
            return nil
        }
        if module == "os" {
            if name == "argc" {
                s.cname = "yi_os_argc"
                s.ret = this.t_int
                return s
            }
            if name == "argv" {
                s.cname = "yi_os_argv"
                s.ret = this.t_string
                return s
            }
            if name == "getenv" {
                s.cname = "yi_os_getenv"
                s.ret = this.t_string
                return s
            }
            if name == "getcwd" {
                s.cname = "yi_os_getcwd"
                s.ret = this.t_string
                return s
            }
            if name == "getpid" {
                s.cname = "yi_os_getpid"
                s.ret = this.t_int
                return s
            }
            if name == "exit" {
                s.cname = "yi_os_exit"
                s.ret = this.t_void
                return s
            }
            if name == "exec" {
                s.cname = "yi_os_run"
                s.ret = this.t_int
                return s
            }
            if name == "mkdir" {
                s.cname = "yi_os_mkdir"
                s.ret = this.t_bool
                return s
            }
            if name == "setenv" {
                s.cname = "yi_os_setenv"
                s.ret = this.t_bool
                return s
            }
            return nil
        }
        if module == "File" {
            if name == "readAll" {
                s.cname = "yi_file_read_all_path"
                s.ret = this.t_string
                return s
            }
            if name == "exists" {
                s.cname = "yi_file_exists"
                s.ret = this.t_bool
                return s
            }
            if name == "writeText" {
                s.cname = "yi_file_write_text"
                s.ret = this.t_void
                return s
            }
            if name == "appendText" {
                s.cname = "yi_file_append_text"
                s.ret = this.t_void
                return s
            }
            if name == "remove" {
                s.cname = "yi_file_remove"
                s.ret = this.t_bool
                return s
            }
            if name == "size" {
                s.cname = "yi_file_size"
                s.ret = this.t_int
                return s
            }
            if name == "readBytes" {
                s.cname = "yi_file_read_bytes"
                /* 自举运行时用类实现 Buffer；C 运行时用内置类型 */
                if this.class_map.has("Buffer") {
                    s.ret = this.classType(this.class_map["Buffer"])
                } else {
                    s.ret = new T("buffer", "Buffer")
                }
                return s
            }
            if name == "writeBytes" {
                s.cname = "yi_file_write_bytes"
                s.ret = this.t_void
                return s
            }
            return nil
        }
        if module == "Memory" {
            /* 裸内存原语：实现 runtime/ 的内置类型用 */
            if name == "load" {
                s.cname = "yi_mem_load"
                s.ret = this.t_int
                return s
            }
            if name == "load8" {
                s.cname = "yi_mem_load8"
                s.ret = this.t_int
                return s
            }
            if name == "store" {
                s.cname = "yi_mem_store"
                s.ret = this.t_void
                return s
            }
            if name == "store8" {
                s.cname = "yi_mem_store8"
                s.ret = this.t_void
                return s
            }
            if name == "f64Bits" {
                /* 浮点位模式 → 整数（位直通，不做数值转换） */
                s.cname = "yi_mem_f64bits"
                s.ret = this.t_int
                return s
            }
            if name == "bitsF64" {
                /* 整数位模式 → 浮点 */
                s.cname = "yi_mem_bitsf64"
                s.ret = this.t_float
                return s
            }
            return nil
        }
        if module == "Sys" {
            /* 系统调用：Sys.call(号, a1..a6)，仅 Linux 目标有意义 */
            if name == "call" {
                s.cname = "yi_sys_call"
                s.ret = this.t_int
                return s
            }
            return nil
        }
        if module == "Array" {
            if name == "from" {
                s.cname = "yi_array_from"
                s.ret = this.t_any
                return s
            }
            return nil
        }
        if module == "Set" {
            if name == "from" {
                s.cname = "yi_set_from"
                s.ret = this.t_any
                return s
            }
            return nil
        }
        return nil
    }

    isModuleName(n: string): bool {
        return n == "Math" || n == "Number" || n == "Date" || n == "Timer" || n == "os" ||
               n == "File" || n == "Array" || n == "Set" || n == "Memory" || n == "Sys"
    }

    /* ------------------------------------------------------------ 登记 */

    declareTop(): void {
        /* 第零遍：类型别名先登记（不立即解析，支持别名互相引用/前向引用） */
        for d in this.prog.kids {
            if d.kind == "alias" && d.tref != nil {
                this.alias_trefs[d.name] = d.tref
            }
        }
        /* 第一遍：先登记全部类型与枚举，支持前向引用 */
        for d in this.prog.kids {
            if d.kind == "class" || d.kind == "interface" {
                if this.class_map.has(d.name) && this.class_map[d.name].pkg == d.pkg {
                    this.err(d, "S0002", "重复的类型声明 '" + d.name + "'")
                } else {
                    var kc = new KClass(d.name, d.kind)
                    kc.pkg = d.pkg
                    kc.node = d
                    kc.tparams = d.tparams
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
                    this.globals[d.name + "." + item.name] = esym
                }
                var etype = new Sym(d.name, "enumtype")
                etype.ty = et
                etype.pkg = d.pkg
                this.globals[d.name] = etype
            }
        }
        /* 第二遍：函数与全局变量。包内名字同时登记为 "包名.名字"，
         * 裸名字只在该名字尚未被占用时登记（工程自身代码优先解析裸名字）。 */
        for d in this.prog.kids {
            if d.kind == "function" {
                var fs = new Sym(d.name, "func")
                fs.pkg = d.pkg
                fs.decl = d
                fs.ptypes = this.paramTypes(d)
                fs.ret = this.resolveType(d.tref)
                this.funcs.add(fs)
                this.declareGlobalName(d.pkg, d.name, fs)
            } else if d.kind == "extern" {
                /* 外部（C ABI）函数：直接按名字调用，不生成函数体 */
                var es = new Sym(d.name, "extern")
                es.pkg = d.pkg
                es.decl = d
                es.cname = d.name
                es.ptypes = this.paramTypes(d)
                es.ret = this.resolveType(d.tref)
                this.globals[d.name] = es
            } else if d.kind == "global" {
                var gs = new Sym(d.name, "global")
                gs.pkg = d.pkg
                gs.ty = this.resolveType(d.tref)
                this.declareGlobalName(d.pkg, d.name, gs)
            }
        }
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

    paramTypes(d: Node): Array<T> {
        var out: Array<T> = []
        for p in d.params {
            out.add(this.resolveType(p.tref))
        }
        return out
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
        }
        if kc.kind == "interface" {
            kc.iface_id = this.next_iface_id
            this.next_iface_id += 1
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
            /* 接口的接口父（extends） */
            if kc.parent != nil && kc.parent.kind == "interface" {
                for pm in kc.parent.methods {
                    if !kc.member_map.has(pm.name) {
                        kc.methods.add(pm)
                        kc.member_map[pm.name] = pm
                    }
                }
            }
            kc.imethods = kc.methods
            kc.resolved = true
            kc.resolving = false
            this.cur_tparams = savedTp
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
               mem.kind == "setter" {
                var m = new Sym(mem.name, "method")
                m.pkg = kc.pkg
                if mem.kind == "init" {
                    m.kind = "init"
                }
                m.decl = mem
                m.owner = kc
                m.is_static = mem.flag
                m.ptypes = this.paramTypes(mem)
                m.ret = this.resolveType(mem.tref)
                if mem.kind == "init" || mem.kind == "setter" {
                    m.ret = this.t_void
                }
                if !m.is_static && mem.kind != "init" {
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
            }
        }
        kc.resolved = true
        kc.resolving = false
        this.cur_tparams = savedTp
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

    /* new Map<K,V>() / new Array<T>() 等内建集合 */
    builtinNewType(name: string, tr: TypeRef): T {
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
        if name == "Array" || name == "List" {
            var a = new T("array", "Array")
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
            if s == nil {
                /* 局部符号优先；没有同名符号时才按模块命名空间解析 */
                if this.isModuleName(n.name) {
                    n.ty = new T("module", n.name)
                    return n.ty
                }
                this.err(n, "S0012", "未定义的标识符 '" + n.name + "'")
                n.ty = this.t_err
                return this.t_err
            }
            n.sym = s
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
            if ct.kind == "array" {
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
            return this.semaCall(n)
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
            if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" ||
               op == "&&" || op == "||" {
                n.ty = this.t_bool
                return this.t_bool
            }
            if op == "+" && (lt.kind == "string" || rt.kind == "string") {
                n.ty = this.t_string
                return this.t_string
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
            var at = this.makeContainer("array", "Array", et, nil)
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
        /* enum 常量：Kind.IDENT */
        if base.kind == "ident" && this.globals.has(base.name + "." + n.name) {
            var es = this.globals[base.name + "." + n.name]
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
        /* Array.from / Set.from / List.from 由运行时泛型类的静态方法提供 */
        if bt.cls != nil {
            var kc = bt.cls
            this.resolveClass(kc)
            var f = kc.findField(n.name)
            if f != nil {
                n.sym = f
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
                if m.ret != nil && m.ret.kind == "tparam" {
                    n.ty = this.boxedOf(this.subst(m.ret, bt))
                } else {
                    n.ty = this.subst(m.ret, bt)
                }
                return n.ty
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
    arrangeArgs(n: Node, declParams: Array<Node>): void {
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
            var slots: Array<Node> = []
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
            var out: Array<Node> = []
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
        var padded: Array<Node> = []
        for a2 in n.params {
            padded.add(a2)
        }
        var q = n.params.length
        while q < declParams.length {
            if declParams[q].a != nil {
                padded.add(declParams[q].a)
            } else {
                this.err(n, "S0032", "缺少实参 '" + declParams[q].name + "'")
            }
            q += 1
        }
        n.params = padded
    }

    semaCall(n: Node): T {
        var callee = n.a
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
            if callee.name == "panic" {
                n.sym = new Sym("panic", "builtin")
                n.sym.cname = "yi_panic"
                n.sym.ret = this.t_void
                for a in n.params {
                    this.semaExpr(a)
                }
                n.ty = this.t_void
                return n.ty
            }
            var s = this.lookup(callee.name)
            if s == nil {
                this.err(callee, "S0020", "未定义的函数 '" + callee.name + "'")
                n.ty = this.t_err
                return this.t_err
            }
            callee.sym = s
            callee.ty = nil
            if s.kind == "func" || s.kind == "extern" {
                if s.decl != nil {
                    this.arrangeArgs(n, s.decl.params)
                }
                for a in n.params {
                    this.semaExpr(a)
                }
                n.sym = s
                n.ty = s.ret
                if n.params.length != s.ptypes.length {
                    this.err(n, "S0021", "函数 '" + s.name + "' 需要 " + (string)s.ptypes.length +
                             " 个参数，实际 " + (string)n.params.length + " 个")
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
                if m == nil {
                    this.err(callee, "S0023", "类型 '" + kc.name + "' 没有方法 '" + callee.name + "'")
                    n.ty = this.t_err
                    return n.ty
                }
                /* 形参名重排与默认值补齐（在实参语义分析之前完成） */
                if m.decl != nil {
                    this.arrangeArgs(n, m.decl.params)
                }
                for a3 in n.params {
                    this.semaExpr(a3)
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
        var t = this.resolveType(n.tref)
        if n.a != nil {
            var it = this.semaExpr(n.a)
            if n.tref == nil {
                t = it
                /* 类型推断不保留"装箱元素"包装：变量里存的是拆箱后的值 */
                if t != nil && t.kind == "gen" && t.elem != nil {
                    t = t.elem
                }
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
        if k == "return" {
            if n.a != nil {
                this.semaExpr(n.a)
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

    /* 表达式语句：赋值需要特殊处理（下标/字段目标） */
    semaStmtExpr(e: Node): void {
        if e != nil && e.kind == "assign" {
            var lt = this.semaExpr(e.a)
            var rt = this.semaExpr(e.b)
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
        this.cur_fn = s
        this.cur_ret = s.ret
        this.cur_tparams = []
        this.local_count = 0
        this.scopes = []
        this.pushScope()
        /* 参数 */
        var idx = 0
        for p in d.params {
            var ps = new Sym(p.name, "param")
            ps.ty = this.resolveType(p.tref)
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
    }

    checkMethod(c: KClass, m: Sym): void {
        var d = m.decl
        if d == nil || d.a == nil {
            return
        }
        this.cur_fn = m
        this.cur_ret = m.ret
        this.cur_class = c
        this.cur_tparams = c.tparams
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
    }

    /* ------------------------------------------------------------ 主流程 */

    analyze(): bool {
        this.declareTop()
        for kc in this.classes {
            this.resolveClass(kc)
        }
        this.computeIfaces()
        /* 字段默认值表达式类型检查（new 时由代码生成求值） */
        for kc in this.classes {
            if kc.kind != "class" {
                continue
            }
            this.cur_class = kc
            this.cur_tparams = kc.tparams
            for f in kc.fields {
                if f.defNode != nil {
                    this.semaExpr(f.defNode)
                }
            }
            this.cur_class = nil
            this.cur_tparams = []
        }
        for s in this.funcs {
            this.checkFunction(s)
        }
        for kc in this.classes {
            if kc.kind != "class" {
                continue
            }
            for m in kc.methods {
                this.checkMethod(kc, m)
            }
        }
        return this.errors == 0 && !this.bag.hasErrors()
    }
}
