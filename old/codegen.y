// ============================================================================
// YI 正式编译器 —— 代码生成（与指令集 / 操作系统解耦）
//
// 设计说明：
//   本文件只做"AST → 抽象操作"的翻译，所有机器相关细节委托给两个接口：
//     * AsmBackend（backend.y）：指令选择、寄存器、调用约定、数据段指令
//     * Platform（platform.y）  ：符号装饰、段名、工具链命令
//   因此同一份语义与流程可以生成 x86-64 / x86-32 / arm64 / armv7 / riscv64
//   汇编，并适配 windows / linux / darwin 的目标文件格式。
//
// 帧布局（相对帧指针，每个槽 8 字节）：
//   [fp-8 .. fp-8N]  局部变量（sema 分配）
//   临时区           128 个表达式临时槽
//   box0 / box1      各 16 字节（yi_value 装箱：tag + payload）
//   zero             常量 0 槽（用于 ! 与返回值清零）
//   栈实参区         96 字节（影子空间 + 最多 8 个栈上实参）
// ============================================================================


/* 二分拼接：把多行合并成一个字符串，复制量 O(n log n) 而不是 O(n^2) */
function joinLines(lines: Vector<string>): string {
    var cur = lines
    while cur.length > 1 {
        var nxt: Vector<string> = []
        var i = 0
        while i + 1 < cur.length {
            nxt.add(cur[i] + cur[i + 1])
            i += 2
        }
        if i < cur.length {
            nxt.add(cur[i])
        }
        cur = nxt
    }
    if cur.length == 0 {
        return ""
    }
    return cur[0]
}

/* 分块写文本文件（每块 256 行先二分拼接再追加） */
function writeLinesBatched(path: string, lines: Vector<string>): void {
    fileRemove(path)
    var batch: Vector<string> = []
    var i = 0
    while i < lines.length {
        batch.add(lines[i] + "\n")
        if batch.length >= 256 {
            fileAppendText(path, joinLines(batch))
            batch = []
        }
        i += 1
    }
    if batch.length > 0 {
        fileAppendText(path, joinLines(batch))
    }
}

class Cg {
    var sema: Sema
    var be: AsmBackend
    var pf: Platform
    var out: Vector<string>
    var strs: Vector<string>
    var str_map: Map<string, int>
    var floats: Vector<string>
    var fn_id: int = 0
    var label_id: int = 0
    var ntemp: int = 0
    var temp_base: int = 0
    var frame: int = 0
    var box0: int = 0
    var box1: int = 0
    var zero: int = 0
    var end_label: string = ""
    var breaks: Vector<string>
    var continues: Vector<string>
    var cur_ret: T
    var cur_cls: KClass
    var errors: int = 0
    var emit_main: bool = true
    var selfHosted: bool = false
    var tests: Vector<Node>
    /* 当前函数收集到的 defer 语句（函数出口逆序执行） */
    var defers: Vector<Node>
    /* 当前函数是否属于 runtime 包：运行时代码允许把裸指针直接当泛型值传 */
    var cur_rt: bool = false
    /* 生成单元：见 inUnit（"*" 单单元；"" 用户；其它为包名） */
    var unitPkg: string = "*"
    /* 目标平台 / 架构：入口桩写入 runtime/const.y 的 PLATFORM / ARCH */
    var targetOs: string = "windows"
    var targetArch: string = "x64"
    /* --leak-check：main 返回前打印内存统计 */
    var leakCheck: bool = false
    /* --memleak：启动时打开运行时存活块跟踪（退出时打印泄漏报告） */
    var memLeak: bool = false
    /* 窥孔优化：禁止递归处理 + 删除行数统计 */
    var ph_off: bool = false
    var ph_removed: int = 0
    /* 当前源文件（.file 指令去重） */
    var cur_src: string = ""
    /* 作用域内的对象局部变量（离开作用域时调用 deinit） */
    var scope_objs: Vector<Sym>
    var obj_count: int = 0
    /* ARC：作用域内"拥有引用计数"的局部变量（离开作用域时 release） */
    var arc_objs: Vector<Sym>
    var arc_count: int = 0

    init(s: Sema, emit_main: bool, be: AsmBackend, pf: Platform, out: Vector<string>) {
        this.sema = s
        this.be = be
        this.pf = pf
        this.out = out
        this.strs = []
        this.str_map = new Map<string, int>()
        this.floats = []
        this.breaks = []
        this.continues = []
        this.tests = []
        this.defers = []
        this.scope_objs = []
        this.obj_count = 0
        this.arc_objs = []
        this.arc_count = 0
        this.emit_main = emit_main
    }

    /* ------------------------------------------------------------ 输出与符号 */

    emit(s: string): void {
        this.out.add(s)
    }

    /* 平台符号装饰（Mach-O 需要前导下划线） */
    sym(name: string): string {
        return this.pf.sym(name)
    }

    /* 运行时符号：自举模式下内置类型由 modules/runtime/ 的 YI 实现提供，
     * yi_xxx 映射为 _YI_F_rt_xxx（yi_rt_xxx 已带 rt_ 前缀则直接 _YI_F_rt_xxx）；
     * 其它目标仍引用 C 实现的 yi_xxx。 */
    rt(name: string): string {
        if this.selfHosted && name.startsWith("yi_math_") {
            /* 数学接口由 modules/math 包提供（math_* 函数）。
             * 包符号带包前缀，函数名本身已有 math_ 前缀：math.sqrt → math_math_sqrt */
            return this.sym("_YI_F_math_" + name.substring(3, name.length - 3))
        }
        /* 断言在 runtime/core.y，函数名不带前缀 */
        if this.selfHosted && name == "yi_panic" {
            return this.sym("_YI_F_panic")
        }
        if this.selfHosted && name == "yi_assert" {
            return this.sym("_YI_F_assert")
        }
        /* 打印入口在 modules/runtime/print.y，函数名不带前缀：
         * print（装箱值）/ prints（字符串）/ println（换行） */
        if this.selfHosted && name == "yi_print_value" {
            return this.sym("_YI_F_print")
        }
        if this.selfHosted && name == "yi_print_str" {
            return this.sym("_YI_F_prints")
        }
        if this.selfHosted && name == "yi_print_nl" {
            return this.sym("_YI_F_println")
        }
        /* 类型判定与接口表在 modules/runtime/type.y（runtime 包：无包前缀） */
        if this.selfHosted && name == "yi_is_instance" {
            return this.sym("_YI_F_rt_is_instance")
        }
        if this.selfHosted && name == "yi_itab" {
            return this.sym("_YI_F_rt_itab")
        }
        /* any 已移除：装箱值的类型判定复用 rt_box_is_*（只看引用标签） */
        if this.selfHosted && name == "yi_any_is_instance" {
            return this.sym("_YI_F_rt_box_is_instance")
        }
        if this.selfHosted && name == "yi_any_is_iface" {
            return this.sym("_YI_F_rt_box_is_iface")
        }
        /* 任务线程入口在 modules/os/plat_*.y：包符号带 os 前缀 */
        if this.selfHosted && name == "yi_rt_set_args" {
            return this.sym("_YI_F_os_rt_set_args")
        }
        if this.selfHosted && name.startsWith("yi_") {
            var rest = name.substring(3, name.length - 3)
            if rest.startsWith("rt_") {
                return this.sym("_YI_F_" + rest)
            }
            return this.sym("_YI_F_rt_" + rest)
        }
        return this.sym(name)
    }

    /* 字符串内建函数 → String 类方法/静态方法符号。
     * 运行时不再有 rt_string_* 自由函数，字符串实现全部在 String 类里；
     * 编译器生成的字符串操作（拼接/比较/转换/字面量）按同样的实参顺序
     * 直接调用对应方法（静态工厂无接收者，其余第一个实参就是接收者）。 */
    strSym(cname: string): string {
        /* 数值 / 布尔与文本的互转在 strconv 包（String 只保留字符串本身的操作） */
        if this.selfHosted {
            if cname == "yi_string_from_i64" {
                return this.sym("_YI_F_strconv_itoa")
            }
            if cname == "yi_string_from_f64" {
                return this.sym("_YI_F_strconv_format_float_g")
            }
            if cname == "yi_string_from_bool" {
                return this.sym("_YI_F_strconv_bool_text")
            }
            if cname == "yi_string_to_int" {
                return this.sym("_YI_F_strconv_atoi")
            }
            if cname == "yi_string_to_float" {
                return this.sym("_YI_F_strconv_atof")
            }
        }
        var kc: KClass = nil
        if this.sema.class_map.has("String") {
            kc = this.sema.class_map["String"]
        }
        var nm = ""
        if cname == "yi_string_new_static" || cname == "yi_string_new" {
            nm = "fromCString"
        } else if cname == "yi_string_len" {
            nm = "length"
        } else if cname == "yi_string_is_empty" {
            nm = "isEmpty"
        } else if cname == "yi_string_eq" {
            nm = "equals"
        } else if cname == "yi_string_cmp" {
            nm = "compareTo"
        } else if cname == "yi_string_concat" {
            nm = "concat"
        } else if cname == "yi_string_at" {
            nm = "charAt"
        } else if cname == "yi_string_char_code_at" {
            nm = "charCodeAt"
        } else if cname == "yi_string_substring" {
            nm = "substring"
        } else if cname == "yi_string_index_of" {
            nm = "indexOf"
        } else if cname == "yi_string_contains" {
            nm = "contains"
        } else if cname == "yi_string_starts_with" {
            nm = "startsWith"
        } else if cname == "yi_string_ends_with" {
            nm = "endsWith"
        } else if cname == "yi_string_trim" {
            nm = "trim"
        } else if cname == "yi_string_upper" {
            nm = "toUpperCase"
        } else if cname == "yi_string_lower" {
            nm = "toLowerCase"
        } else if cname == "yi_string_replace" {
            nm = "replace"
        } else if cname == "yi_string_split" {
            nm = "split"
        } else if cname == "yi_string_self" {
            nm = "toString"
        }
        if kc == nil || nm.length == 0 {
            return this.rt(cname)
        }
        var m = kc.findMethod(nm)
        if m == nil {
            return this.rt(cname)
        }
        return this.sym(this.methodSymbol(m.owner, this.realSymName(m)))
    }

    newLabel(): string {
        var l = ".L" + (string)this.fn_id + "_" + (string)this.label_id
        this.label_id += 1
        return l
    }

    strLabel(s: string): string {
        if this.str_map.has(s) {
            return ".Lstr" + (string)this.str_map[s]
        }
        var idx = this.strs.length
        this.strs.add(s)
        this.str_map[s] = idx
        return ".Lstr" + (string)idx
    }

    /* 字符串字面量的静态对象标签（与 .Lstr 字节表一一对应） */
    strObjLabel(s: string): string {
        var lbl = this.strLabel(s)
        return ".LstrO" + lbl.substring(5, lbl.length - 5)
    }

    floatLabel(text: string): string {
        var idx = this.floats.length
        this.floats.add(text)
        return ".Lflt" + (string)idx
    }

    /* ------------------------------------------------------------ 槽分配 */

    localOff(slot: int): int {
        return -8 * slot
    }

    allocTemp(): int {
        var off = this.temp_base - 8 * this.ntemp
        this.ntemp += 1
        if this.ntemp > 254 {
            this.errors += 1
            return this.temp_base
        }
        return off
    }

    /* 装箱：把槽 off 的值按类型 t 写入 16 字节箱区 boxOff */
    boxInto(off: int, t: T, boxOff: int): void {
        /* 泛型擦除值本身就是 16 字节箱的指针：整箱复制 */
        if t != nil && (t.kind == "gen" || t.kind == "tparam") {
            var gb = this.allocTemp()
            this.be.addrOf(gb, boxOff)
            this.callMethodDirect(gb, "Any", "copy", [off])
            return
        }
        /* 静态类型未知（any）：由运行时按指针范围判定标签 */
        if t != nil && t.kind == "any" {
            var bp = this.allocTemp()
            this.be.addrOf(bp, boxOff)
            this.callMethodDirect(bp, "Any", "setAuto", [off])
            return
        }
        var tag = this.elemTag(t)
        this.be.immW(boxOff, tag)
        this.be.copyW(off, boxOff + 8)
    }

    /* ------------------------------------------------------------ 类型转换 */

    convert(off: int, from: T, to: T): int {
        if to == nil || from == nil {
            return off
        }
        if from.kind == to.kind {
            return off
        }
        /* 泛型擦除：
         *   - 目标是类型参数 T：恒等（调用方已按约定传装箱指针）
         *   - 目标是已实例化的装箱元素 T<X>：具体值 → 构造 16 字节箱并传地址
         *   - 来源是类型参数：恒等（泛型体内一律按指针处理）
         *   - 来源是装箱元素：取出 payload（载荷） */
        if to.kind == "tparam" {
            /* 泛型体内约定：类型参数的值一律是装箱指针，不做数值转换 */
            return off
        }
        if to.kind == "gen" {
            if from.kind == "gen" || from.kind == "tparam" || from.kind == "any" {
                return off
            }
            var hi = this.allocTemp()
            var lo = this.allocTemp()
            this.boxInto(off, from, lo)
            var bp = this.allocTemp()
            this.be.addrOf(bp, lo)
            return bp
        }
        if from.kind == "tparam" {
            /* 类型参数的值是 16 字节装箱值的地址。
             * 目标是字符串时按标签分派（数值也能正确转文本）；
             * 目标是对象类（字符串除外）时取载荷；
             * 目标是整数/浮点时保持恒等——运行时代码常把裸指针当泛型值传给 int 形参。 */
            if to.kind == "string" {
                return this.callMethodDirect(off, "Any", "text", [])
            }
            if to.isInt() || to.kind == "bool" || to.kind == "float" || to.kind == "enum" {
                return off
            }
            var pl1 = this.allocTemp()
            this.be.loadFld(off, 8, pl1)
            return pl1
        }
        if from.kind == "gen" {
            var pl = this.allocTemp()
            this.be.loadFld(off, 8, pl)
            return this.convert(pl, from.elem, to)
        }
        if to.kind == "float" && from.isInt() {
            var r = this.allocTemp()
            var tmp = this.allocTemp()
            this.be.copyW(off, tmp)
            this.be.sitof(tmp, r)
            return r
        }
        if to.isInt() && from.kind == "float" {
            var r2 = this.allocTemp()
            var t2 = this.allocTemp()
            this.be.copyD(off, t2)
            this.be.ftoi(t2, r2)
            return r2
        }
        if to.kind == "string" {
            var r3 = this.allocTemp()
            /* 布尔转 "true"/"false"（与 print 一致），其余数值走整数格式化 */
            if from.kind == "bool" {
                var ab = this.allocTemp()
                this.be.copyW(off, ab)
                this.be.placeArgs([ab], [false])
                this.be.call(this.strSym("yi_string_from_bool"))
                this.be.endArgs()
                this.be.takeRet(r3, false)
                return r3
            }
            if from.isInt() || from.kind == "enum" {
                var a1 = this.allocTemp()
                this.be.copyW(off, a1)
                this.be.placeArgs([a1], [false])
                this.be.call(this.strSym("yi_string_from_i64"))
                this.be.endArgs()
                this.be.takeRet(r3, false)
                return r3
            }
            if from.kind == "float" {
                var a2 = this.allocTemp()
                this.be.copyD(off, a2)
                this.be.placeArgs([a2], [true])
                this.be.call(this.strSym("yi_string_from_f64"))
                this.be.endArgs()
                this.be.takeRet(r3, false)
                return r3
            }
            /* String 类实例本身就是 string（同一个对象、同一套布局）：
             * 按位直通，不走"装箱 + rt_box_text"。那条路会给对象多加一个引用
             * 计数（rt_box_text → rt_obj_text 返回借用视图时 retain），而新建
             * 的字符串本来就带一个计数，于是每创建一个字符串就永久泄漏一份。 */
            if from.kind == "class" && from.cls != nil && from.cls.name == "String" {
                return off
            }
            /* 引用型值（容器 / 用户对象 / nil）：装箱后交给运行时展开成文本，
             * 与 print 的显示规则一致（Vector → [..]、Map → {..}、类 → <T>）。
             * 裸指针不在此列：那是有意的地址直转，仍按指针位模式处理。 */
            if from.kind == "class" || from.kind == "iface" || from.kind == "array" ||
               from.kind == "narr" || from.kind == "map" || from.kind == "set" ||
               from.kind == "buffer" || from.kind == "nil" || from.kind == "any" {
                if !this.selfHosted {
                    return off
                }
                var rb = this.allocTemp()
                this.boxInto(off, from, this.box0)
                this.be.addrOf(rb, this.box0)
                this.be.placeArgs([rb], [false])
                this.be.call(this.rt("yi_rt_box_text"))
                this.be.endArgs()
                this.be.takeRet(r3, false)
                return r3
            }
            return off
        }
        return off
    }

    /* 条件/布尔上下文：装箱元素先拆箱 */
    unboxed(off: int, t: T): int {
        if t != nil && t.kind == "gen" && t.elem != nil {
            return this.convert(off, t, t.elem)
        }
        return off
    }

    /* ------------------------------------------------------------ 函数 */

    genFunc(fnNode: Node, sym: Sym, cls: KClass, symName: string): void {
        this.fn_id += 1
        this.label_id = 0
        this.ntemp = 0
        var locals = 0
        if fnNode != nil {
            locals = fnNode.extra
        }
        this.temp_base = -(8 * locals + 8)
        this.box0 = -(8 * locals + 8 * 256 + 16)
        this.box1 = this.box0 - 16
        this.zero = this.box1 - 8
        this.frame = 8 * locals + 8 * 256 + 48 + 8 + 96
        this.frame = (this.frame + 15) / 16 * 16
        this.end_label = ".Lret" + (string)this.fn_id
        this.cur_ret = sym.ret
        this.cur_cls = cls
        this.cur_rt = false
        if sym != nil && sym.pkg == "runtime" {
            this.cur_rt = true
        }
        if cls != nil && cls.pkg == "runtime" {
            this.cur_rt = true
        }
        this.scope_objs = []
        this.obj_count = 0
        this.arc_objs = []
        this.arc_count = 0

        this.emit("")
        /* 调试信息：函数所属源文件（汇编器收集为文件表） */
        if fnNode != nil && fnNode.src != nil && fnNode.src.length > 0 {
            if fnNode.src != this.cur_src {
                this.cur_src = fnNode.src
                this.emit(".file \"" + fnNode.src + "\"")
            }
        }
        this.emit("  .globl " + symName)
        this.emit(symName + ":")
        this.be.prologue(this.frame)
        this.be.immW(this.zero, 0)

        /* 参数落槽：实例方法 this 占第 0 个形参位（静态方法没有接收者） */
        var pi = 0
        var hasRecv = cls != nil && fnNode != nil && fnNode.kind != "function" &&
                      (sym == nil || !sym.is_static)
        if hasRecv {
            this.be.spillArg(0, this.localOff(1), false)
            pi = 1
        }
        if fnNode != nil {
            for p in fnNode.params {
                var ps = p.sym
                if ps == nil {
                    continue
                }
                var isFloat = ps.ty != nil && ps.ty.kind == "float"
                this.be.spillArg(pi, this.localOff(ps.slot), isFloat)
                pi += 1
            }
        }

        /* --memleak：入口打开存活块跟踪，并记下"启动基线"（运行时自身常驻） */
        var isMain = this.emit_main && sym != nil && sym.name == "main"
        if this.memLeak && isMain && this.selfHosted {
            this.be.placeArgs([], [])
            this.be.call(this.rt("yi_rt_leak_enable"))
            this.be.endArgs()
        }
        /* 全局变量初始化器：main 开头统一执行（此前只做了 .data 零初始化，
         * 导致 var g: Vector<int> = [] 这类全局容器在运行期仍是 0 → 崩溃） */
        if this.emit_main && sym != nil && sym.name == "main" {
            /* 字段回收开关：告诉运行时本二进制的类型描述符带 +72 字段回收表。
             * stage-0（C 实现）不生成这句，它产出的描述符只有 7 个字，
             * 读 +72 会越界，因此只有 YI 自己生成的代码才打开这个开关。 */
            var fon = this.allocTemp()
            this.be.immW(fon, 1)
            var faddr = this.allocTemp()
            this.be.addrSym(faddr, this.sym("_YI_G_g_field_rel_on"))
            this.be.storeFld(faddr, 0, fon)
            this.genGlobalsInit()
            /* init() 在全局初始化之后、main 语句之前执行（可重复定义） */
            this.genInitCalls()
        }
        if this.memLeak && isMain && this.selfHosted {
            this.be.placeArgs([], [])
            this.be.call(this.rt("yi_rt_leak_snapshot"))
            this.be.endArgs()
        }

        if fnNode != nil && fnNode.a != nil {
            this.genBlock(fnNode.a)
        }

        /* defer：按后进先出在函数出口执行（return 之前统一走这里） */
        if this.defers.length > 0 {
            var di = this.defers.length - 1
            while di >= 0 {
                var d = this.defers[di]
                if d.kind == "block" {
                    this.genBlock(d)
                } else {
                    this.genExpr(d)
                }
                di -= 1
            }
            this.defers = []
        }

        this.be.lbl(this.end_label)
        /* --memleak：main 出口打印泄漏报告（存活块相对启动基线） */
        if this.memLeak && isMain && this.selfHosted {
            this.be.placeArgs([], [])
            this.be.call(this.rt("yi_rt_leak_report"))
            this.be.endArgs()
        }
        /* --leak-check：main 出口打印目标程序的内存分配统计 */
        if this.leakCheck && this.emit_main && sym != nil && sym.name == "main" {
            this.be.placeArgs([], [])
            this.be.call(this.rt("yi_mem_report"))
            this.be.endArgs()
        }
        /* 仅 void 函数在出口清零返回值，避免覆盖已写入的返回值 */
        if sym.ret == nil || sym.ret.kind == "void" {
            this.be.retVal(this.zero, false)
        }
        this.be.epilogue()
    }

    /* ------------------------------------------------------------ 语句 */

    genBlock(b: Node): void {
        var mark = this.obj_count
        var amark = this.arc_count
        for s in b.kids {
            this.genStmt(s)
        }
        /* 离开作用域：先逆序调用对象局部变量的 deinit()（此时对象还活着），
         * 再逆序 release 作用域内持有的引用计数。 */
        this.genDeinitRange(mark, this.obj_count)
        this.obj_count = mark
        this.genReleaseRange(amark, this.arc_count, nil)
        this.arc_count = amark
    }

    /* 逆序对 [from, to) 区间内的对象局部变量发 deinit 调用 */
    genDeinitRange(from: int, to: int): void {
        var i = to - 1
        while i >= from {
            if i < this.scope_objs.length {
                this.genDeinit(this.scope_objs[i])
            }
            i -= 1
        }
    }

    /* 单个对象变量的 deinit：非 nil 时按静态类型调用 deinit() */
    genDeinit(s: Sym): void {
        if s == nil || s.ty == nil {
            return
        }
        var ty = s.ty
        if ty.kind == "gen" && ty.elem != nil {
            ty = ty.elem
        }
        var kc = ty.cls
        if kc == nil {
            return
        }
        var dm = kc.findMethod("deinit")
        if dm == nil {
            return
        }
        var off = this.localOff(s.slot)
        var lbl = this.newLabel()
        this.be.brCmpW("==", off, this.zero, lbl)
        this.be.placeArgs([off], [false])
        this.be.call(this.sym(this.methodSymbol(kc, this.realSymName(dm))))
        this.be.endArgs()
        this.be.lbl(lbl)
    }

    /* ------------------------------------------------------------ ARC（引用计数）
     * 归属约定：
     *   * 新建值（new / 容器字面量 / 字符串拼接 / 数值转字符串 / 字符串字面量）
     *     自带一个计数，直接转交给接收方；
     *   * 其它一切值（IdentifierValue、容器元素、字段、调用返回值）都是"借用"，
     *     接收方（局部变量/字段/全局/闭包槽/返回值）自己 retain；
     *   * 字段、全局变量、闭包槽、容器元素都是"持有者"：写入 retain；
     *   * 局部变量离开作用域时的 release 目前未开启（保守策略：只加引用、
     *     不主动减，保证任何顺序下都不会提前释放），残留对象由 teardown
     *     （main 结束时的 releaseCompileState）统一回收。 */

    isArcTy(t: T): bool {
        if t == nil {
            return false
        }
        var k = t.kind
        /* "buffer" 是 sema 给 Buffer 的类型 kind（另有历史名 "buf"/"bytes"/"event"）；
         * 漏掉它会让 Buffer 字段赋值不 retain，右值临时量一归还对象就被回收。
         * 接口值（"iface"）同样是对象指针：接口全局/字段/局部都是持有者，
         * 漏掉它会让 `g = new X()` 存进去后立刻被临时量归还而销毁。 */
        return k == "class" || k == "string" || k == "array" || k == "narr" ||
               k == "map" || k == "set" || k == "buffer" || k == "buf" ||
               k == "bytes" || k == "event" || k == "iface"
    }

    /* 表达式是否"自带一个计数"（调用方无需 retain，用完需 release） */
    isFreshExpr(n: Node): bool {
        if n == nil {
            return false
        }
        var k = n.kind
        if k == "new" || k == "arraylit" || k == "maplit" {
            return true
        }
        /* 字符串字面量是静态常量对象（rc=0）：既不是新分配，也不需要归还 */
        if k == "binary" && n.op == "+" && n.ty != nil && n.ty.kind == "string" {
            return true
        }
        if k == "cast" && n.ty != nil && n.ty.kind == "string" && n.a != nil &&
           n.a.ty != nil && !this.isArcTy(n.a.ty) {
            /* (string)整数/浮点：是新分配的字符串 */
            return true
        }
        return false
    }

    /* 内建"位直通"函数（rt_mem_as_string 等）的返回值只是入参的另一个视图：
     * 既没有新分配对象，也没有为调用方 retain。把它当自有值时，接收方不补
     * retain 却会在作用域结束 release，等于把仍然被别处持有（如容器内部存的
     * 键）的对象提前减到 0 并回收。 */
    isBorrowedBuiltin(n: Node): bool {
        if n == nil || n.kind != "call" || n.sym == nil || n.sym.kind != "builtin" {
            return false
        }
        return n.sym.cname == "yi_mem_asstr"
    }

    /* 表达式是否"自带一个计数"（接收方无需 retain，用完需 release）。
     * 新建值和"返回引用类型的调用"都自带：被调方在 genReturn 里已经 retain
     * 过一份交给调用方，调用方直接接管、离开作用域时再 release，两边平衡。
     * 容器取值这类"返回借用"的方法由运行时自己补 retain（见 vector/map 的
     * get/last 等），保证这条约定对调用方一致。 */
    ownsResult(n: Node): bool {
        if n == nil {
            return false
        }
        if this.isBorrowedBuiltin(n) {
            return false
        }
        if this.isFreshExpr(n) {
            return true
        }
        return n.kind == "call" && n.ty != nil && this.isArcTy(n.ty)
    }

    emitRetain(v: int): void {
        this.be.placeArgs([v], [false])
        this.be.call(this.rt("yi_rt_retain"))
        this.be.endArgs()
    }

    emitRelease(v: int): void {
        this.be.placeArgs([v], [false])
        this.be.call(this.rt("yi_rt_release"))
        this.be.endArgs()
    }


    /* 三类回收点（分开命名便于对照语义）：
     *   relScope  —— 局部变量离开作用域时放掉自己持有的那份
     *   relHolder —— 字段/全局/闭包槽/局部变量被覆盖时放掉旧值
     *   relTemp   —— 新建值作为实参/元素用完后归还临时计数 */
    relScope(s: Sym): void {
        this.genRelease(s)
    }

    relHolder(v: int): void {
        this.emitRelease(v)
    }

    relTemp(v: int): void {
        this.emitRelease(v)
    }

    /* 调用结束后归还"新建实参"的计数（被调方已按需 retain 过） */
    releaseFresh(vs: Vector<int>): void {
        for v in vs {
            this.relTemp(v)
        }
    }

    /* 局部变量登记为"作用域内持有计数"*/
    recordArc(s: Sym): void {
        if s == nil || s.ty == nil || !this.isArcTy(s.ty) {
            return
        }
        if s.decl != nil && s.decl.is_weak {
            return
        }
        if this.arc_count < this.arc_objs.length {
            this.arc_objs[this.arc_count] = s
        } else {
            this.arc_objs.add(s)
        }
        this.arc_count += 1
        s.arc_owned = true
    }

    /* 释放一个持有计数的局部变量（非 nil 时） */
    genRelease(s: Sym): void {
        if s == nil {
            return
        }
        var off = this.localOff(s.slot)
        var lbl = this.newLabel()
        this.be.brCmpW("==", off, this.zero, lbl)
        this.emitRelease(off)
        this.be.lbl(lbl)
    }

    /* 离开作用域：逆序释放 [from, to) 区间内持有计数的局部变量。
     * skip 非 nil 时跳过它（"返回局部变量"把计数移交给调用方）。 */
    genReleaseRange(from: int, to: int, skip: Sym): void {
        var i = to - 1
        while i >= from {
            if i < this.arc_objs.length {
                var s = this.arc_objs[i]
                if skip == nil || s != skip {
                    this.genRelease(s)
                }
            }
            i -= 1
        }
    }

    genStmt(n: Node): void {
        if n == nil {
            return
        }
        var mark = this.ntemp
        var k = n.kind
        /* 调试信息：#loc 行号标记（汇编器收集为行号表） */
        if n.line > 0 {
            this.emit("#loc " + (string)n.line)
        }
        if k == "var" {
            this.genVar(n)
        } else if k == "block" {
            this.genBlock(n)
        } else if k == "exprstmt" {
            if n.a != nil {
                if n.a.kind == "assign" {
                    this.genAssign(n.a)
                } else {
                    this.genExpr(n.a)
                }
            }
        } else if k == "if" {
            this.genIf(n)
        } else if k == "while" {
            this.genWhile(n)
        } else if k == "for" {
            this.genFor(n)
        } else if k == "foreach" {
            this.genForeach(n)
        } else if k == "switch" {
            this.genSwitch(n)
        } else if k == "defer" {
            if n.a != nil {
                this.defers.add(n.a)
            }
        } else if k == "using" {
            this.genUsing(n)
        } else if k == "unsafe" {
            if n.a != nil {
                this.genBlock(n.a)
            }
        } else if k == "try" {
            this.genTry(n)
        } else if k == "throw" {
            this.genThrow(n)
        } else if k == "return" {
            this.genReturn(n)
        } else if k == "break" {
            if this.breaks.length > 0 {
                this.be.jmp(this.breaks[this.breaks.length - 1])
            }
        } else if k == "continue" {
            if this.continues.length > 0 {
                this.be.jmp(this.continues[this.continues.length - 1])
            }
        } else if k == "test" {
            /* 测试体由独立的 __test_N 函数生成 */
        }
        this.ntemp = mark
    }

    genVar(n: Node): void {
        /* 解构声明：var (a, b) = 数组/序列 */
        if n.op == "destructure" {
            var coll = this.genExpr(n.a)
            var arrT = n.a.ty
            var elem: T = nil
            if arrT != nil && (arrT.kind == "array" || arrT.kind == "set") {
                elem = arrT.elem
            }
            var fromBox = new T("gen", "T")
            fromBox.elem = elem
            for dv in n.kids {
                if dv.sym == nil {
                    continue
                }
                var dst = this.localOff(dv.sym.slot)
                var idx = this.allocTemp()
                this.be.immW(idx, dv.extra)
                var raw = this.allocTemp()
                if arrT != nil && arrT.cls != nil {
                    raw = this.inlineArrGet(coll, idx, elem)
                    var val = this.convert(raw, fromBox, dv.sym.ty)
                    this.be.copyW(val, dst)
                } else {
                    this.be.placeArgs([coll, idx], [false, false])
                    this.be.call(this.rt("yi_array_get_box"))
                    this.be.endArgs()
                    this.be.takeRet(raw, false)
                    var pl = this.allocTemp()
                    this.be.loadFld(raw, 8, pl)
                    this.be.copyW(pl, dst)
                }
                /* ARC：解构出来的引用值要自己持有一个计数 */
                if this.isArcTy(dv.sym.ty) {
                    this.emitRetain(dst)
                }
            }
            return
        }
        var s = n.sym
        if s == nil {
            return
        }
        var off = this.localOff(s.slot)
        if n.a == nil {
            this.be.immW(off, 0)
            return
        }
        var v = this.genExpr(n.a)
        v = this.convert(v, n.a.ty, s.ty)
        /* ARC：引用类型的局部变量持有一个计数（右值自带的就直接接管） */
        if this.isArcTy(s.ty) && !(s.decl != nil && s.decl.is_weak) && !this.ownsResult(n.a) {
            this.emitRetain(v)
        }
        this.be.copyW(v, off)
        if this.isArcTy(s.ty) && !(s.decl != nil && s.decl.is_weak) {
            this.recordArc(s)
        }
        this.trackObj(s)
    }

    /* 对象局部变量登记：类型（或其元素类型）的类定义了 deinit() 时，
     * 离开作用域要调用它。 */
    trackObj(s: Sym): void {
        if s == nil || s.ty == nil {
            return
        }
        /* weak 引用不拥有对象：离开作用域不调用 deinit */
        if s.decl != nil && s.decl.is_weak {
            return
        }
        var ty = s.ty
        if ty.kind == "gen" && ty.elem != nil {
            ty = ty.elem
        }
        var kc = ty.cls
        if kc == nil || kc.findMethod("deinit") == nil {
            return
        }
        if this.obj_count < this.scope_objs.length {
            this.scope_objs[this.obj_count] = s
        } else {
            this.scope_objs.add(s)
        }
        this.obj_count += 1
    }

    /* switch：整数/枚举按字比较，字符串按内容比较；每个分支自成一段，不贯穿 */
    genSwitch(n: Node): void {
        var vt = n.ty
        if vt != nil && vt.kind == "gen" && vt.elem != nil {
            vt = vt.elem
        }
        var isStr = vt != nil && vt.kind == "string"
        var v = this.genExpr(n.a)
        var endL = this.newLabel()
        var labels: Vector<string> = []
        var defL = ""
        for c in n.kids {
            var l = this.newLabel()
            labels.add(l)
            if c.kind == "default" {
                defL = l
            }
        }
        var ci = 0
        for c in n.kids {
            if c.kind == "case" {
                for val in c.kids {
                    var cv = this.genExpr(val)
                    if isStr {
                        var r = this.allocTemp()
                        this.be.placeArgs([v, cv], [false, false])
                        this.be.call(this.strSym("yi_string_eq"))
                        this.be.endArgs()
                        this.be.takeRet(r, false)
                        this.be.brNonZero(r, labels[ci])
                    } else {
                        this.be.brCmpW("==", v, cv, labels[ci])
                    }
                }
            }
            ci += 1
        }
        if defL.length > 0 {
            this.be.jmp(defL)
        } else {
            this.be.jmp(endL)
        }
        this.breaks.add(endL)
        ci = 0
        for c in n.kids {
            this.be.lbl(labels[ci])
            for s in c.params {
                this.genStmt(s)
            }
            this.be.jmp(endL)
            ci += 1
        }
        this.breaks.remove(this.breaks.length - 1)
        this.be.lbl(endL)
    }

    /* using name = 表达式 { 块 }：块结束后调用 name.dispose()（若存在） */
    genUsing(n: Node): void {
        var s = n.sym
        if s == nil {
            return
        }
        var off = this.localOff(s.slot)
        if n.a != nil {
            var v = this.genExpr(n.a)
            this.be.copyW(v, off)
        }
        if n.b != nil {
            this.genBlock(n.b)
        }
        var kc = s.ty
        if kc != nil && kc.cls != nil {
            this.resolveDisposeCall(kc.cls, off)
        }
    }

    /* 资源释放：优先 dispose()，其次 close() */
    resolveDisposeCall(kc: KClass, objOff: int): void {
        var m = kc.findMethod("dispose")
        if m == nil {
            m = kc.findMethod("close")
        }
        if m == nil {
            return
        }
        this.be.placeArgs([objOff], [false])
        this.be.call(this.sym(this.methodSymbol(m.owner, this.realSymName(m))))
        this.be.endArgs()
    }

    /* throw：运行时 panic（错误对象取 message()，其它值转字符串） */
    /* throw：有 handler 时沿 handler 链展开到 catch，否则 panic */
    genThrow(n: Node): void {
        var v = this.zero
        var pv = v
        if n.a != nil {
            v = this.genExpr(n.a)
            /* 未捕获时的 panic 文本：Error 取 message()，其它值转字符串 */
            var t = n.a.ty
            if t != nil && t.cls != nil {
                /* 抛出前采集调用栈（Error.capture(fp)，见 modules/runtime/error.y）：
                 * 帧指针由这里传入（运行时没有取帧指针的内建了）。 */
                var cp = t.cls.findMethod("capture")
                if cp != nil {
                    if cp.ptypes.length == 1 {
                        var fpr = this.allocTemp()
                        this.be.addrOf(fpr, 0)
                        this.be.placeArgs([v, fpr], [false, false])
                    } else {
                        this.be.placeArgs([v], [false])
                    }
                    this.be.call(this.sym(this.methodSymbol(cp.owner, this.realSymName(cp))))
                    this.be.endArgs()
                }
                var mm = t.cls.findMethod("message")
                if mm != nil {
                    var r = this.allocTemp()
                    this.be.placeArgs([v], [false])
                    this.be.call(this.sym(this.methodSymbol(mm.owner, this.realSymName(mm))))
                    this.be.endArgs()
                    this.be.takeRet(r, false)
                    pv = r
                }
            } else if t != nil && t.kind != "string" && t.kind != "any" {
                pv = this.convert(v, t, this.sema.t_string)
            }
        }
        var gval = this.allocTemp()
        this.be.addrSym(gval, this.excValSym())
        this.be.storeFld(gval, 0, v)
        var gtop = this.allocTemp()
        this.be.addrSym(gtop, this.excTopSym())
        var f = this.allocTemp()
        this.be.loadFld(gtop, 0, f)
        var panicL = this.newLabel()
        var z = this.allocTemp()
        this.be.immW(z, 0)
        this.be.brCmpW("==", f, z, panicL)
        /* 弹出当前 handler：g_exc_top = frame.prev（帧的 +0） */
        var prev = this.allocTemp()
        this.be.loadFld(f, 0, prev)
        this.be.storeFld(gtop, 0, prev)
        this.be.unwindJump(f)
        this.be.lbl(panicL)
        this.be.placeArgs([pv], [false])
        this.be.call(this.rt("yi_panic"))
        this.be.endArgs()
    }

    /* 运行时异常全局槽（modules/runtime/core.y：g_exc_top / g_exc_val） */
    excTopSym(): string {
        return this.sym("_YI_G_g_exc_top")
    }

    excValSym(): string {
        return this.sym("_YI_G_g_exc_val")
    }

    /* try/catch/finally：handler 帧 [prev, rbp, 目标地址] 挂在 g_exc_top 链上，
     * throw 时恢复 rbp 并跳回 catch 标签（同线程栈内展开，不需要 DWARF） */
    genTry(n: Node): void {
        var endL = this.newLabel()
        var catchL = this.newLabel()
        /* handler 帧：连续三个栈槽 [+0]=目标地址 [+8]=保存的 rbp [+16]=上一个 handler */
        var fT = this.allocTemp()
        var fB = this.allocTemp()
        var fP = this.allocTemp()
        var gtop = this.allocTemp()
        this.be.addrSym(gtop, this.excTopSym())
        var prev = this.allocTemp()
        this.be.loadFld(gtop, 0, prev)
        this.be.copyW(prev, fP)
        var rbpv = this.allocTemp()
        this.be.addrOf(rbpv, 0)
        this.be.copyW(rbpv, fB)
        var tgt = this.allocTemp()
        this.be.addrSym(tgt, catchL)
        this.be.copyW(tgt, fT)
        /* 链入：g_exc_top = &fP（最小地址） */
        var fa = this.allocTemp()
        this.be.addrOf(fa, fP)
        this.be.storeFld(gtop, 0, fa)
        this.genBlock(n.a)
        /* 正常出口：弹出 handler */
        this.be.storeFld(gtop, 0, prev)
        this.be.jmp(endL)
        this.be.lbl(catchL)
        /* 进入 catch：g_exc_top 已指回 prev（throw 侧处理） */
        var thrown = this.allocTemp()
        var gval = this.allocTemp()
        this.be.addrSym(gval, this.excValSym())
        this.be.loadFld(gval, 0, thrown)
        for ce in n.kids {
            var nextL = this.newLabel()
            /* 声明了类型的 catch：按运行期类型判定，不匹配则试下一个 */
            var okT = ce.sym != nil && ce.sym.ty != nil && ce.sym.ty.cls != nil
            if okT {
                var desc = this.allocTemp()
                this.be.addrSym(desc, this.sym(this.typeSym(ce.sym.ty.cls)))
                var r = this.allocTemp()
                this.be.placeArgs([thrown, desc], [false, false])
                this.be.call(this.rt("yi_is_instance"))
                this.be.endArgs()
                this.be.takeRet(r, false)
                this.be.brZero(r, nextL)
            }
            if ce.sym != nil {
                var cv = this.allocTemp()
                var want = ce.sym.ty
                var fromT = this.sema.t_any
                this.be.copyW(thrown, cv)
                var conv = this.convert(cv, fromT, want)
                this.be.copyW(conv, this.localOff(ce.sym.slot))
            }
            if ce.a != nil {
                this.genBlock(ce.a)
            }
            this.be.jmp(endL)
            this.be.lbl(nextL)
        }
        /* 没有匹配的 catch：有外层 handler 就继续展开，否则 panic */
        var gtop2 = this.allocTemp()
        this.be.addrSym(gtop2, this.excTopSym())
        var f2 = this.allocTemp()
        this.be.loadFld(gtop2, 0, f2)
        var nz = this.newLabel()
        this.be.brNonZero(f2, nz)
        this.be.placeArgs([thrown], [false])
        this.be.call(this.rt("yi_panic"))
        this.be.endArgs()
        this.be.lbl(nz)
        var prev2 = this.allocTemp()
        this.be.loadFld(f2, 0, prev2)
        this.be.storeFld(gtop2, 0, prev2)
        this.be.unwindJump(f2)
        this.be.lbl(endL)
        if n.b != nil {
            this.genBlock(n.b)
        }
    }

    /* 在 main 开头执行所有全局变量的初始化表达式（按声明顺序）。 */
    genGlobalsInit(): void {
        for gd in this.sema.prog.kids {
            if gd.kind != "global" || gd.a == nil {
                continue
            }
            /* runtime 的全局由入口桩/rt_init 维护，不能在这里重置；
             * 例外：const.y 的目标常量由编译器按当前目标注入。 */
            if gd.pkg == "runtime" {
                if gd.name == "PLATFORM" || gd.name == "ARCH" {
                    var gs0 = this.sema.globals[gd.name]
                    if gs0 != nil && gs0.kind == "global" {
                        var asg0 = new Node("assign", gd.line, gd.col)
                        asg0.op = "="
                        var idn0 = new Node("ident", gd.line, gd.col)
                        idn0.name = gd.name
                        idn0.sym = gs0
                        idn0.ty = gs0.ty
                        asg0.a = idn0
                        var lit0 = new Node("string", gd.line, gd.col)
                        if gd.name == "PLATFORM" {
                            lit0.text = this.targetOs
                        } else {
                            lit0.text = this.targetArch
                        }
                        lit0.ty = this.sema.t_string
                        asg0.b = lit0
                        this.genAssign(asg0)
                    }
                }
                continue
            }
            /* 包内全局按 "包名.名字" 登记：优先用声明节点上挂好的符号，
             * 不能按裸名查（裸名可能被别的包的同名符号占用） */
            var gs = gd.sym
            if gs == nil {
                gs = this.sema.globals[gd.name]
            }
            if gs == nil || gs.kind != "global" {
                continue
            }
            var asg = new Node("assign", gd.line, gd.col)
            asg.op = "="
            var idn = new Node("ident", gd.line, gd.col)
            idn.name = gd.name
            idn.sym = gs
            idn.ty = gs.ty
            asg.a = idn
            asg.b = gd.a
            this.genAssign(asg)
        }
    }

    genIf(n: Node): void {
        var elseL = this.newLabel()
        var endL = this.newLabel()
        var mark = this.ntemp
        var c = this.unboxed(this.genExpr(n.a), n.a.ty)
        this.be.brZero(c, elseL)
        this.ntemp = mark
        this.genBlock(n.b)
        this.be.jmp(endL)
        this.be.lbl(elseL)
        if n.c != nil {
            if n.c.kind == "if" {
                this.genStmt(n.c)
            } else {
                this.genBlock(n.c)
            }
        }
        this.be.lbl(endL)
    }

    genWhile(n: Node): void {
        var condL = this.newLabel()
        var endL = this.newLabel()
        this.be.lbl(condL)
        var mark = this.ntemp
        var c = this.unboxed(this.genExpr(n.a), n.a.ty)
        this.be.brZero(c, endL)
        this.ntemp = mark
        this.breaks.add(endL)
        this.continues.add(condL)
        this.genBlock(n.b)
        this.breaks.remove(this.breaks.length - 1)
        this.continues.remove(this.continues.length - 1)
        this.be.jmp(condL)
        this.be.lbl(endL)
    }

    genFor(n: Node): void {
        var condL = this.newLabel()
        var postL = this.newLabel()
        var endL = this.newLabel()
        if n.a != nil {
            if n.a.kind == "var" {
                this.genVar(n.a)
            } else if n.a.kind == "exprstmt" && n.a.a != nil {
                if n.a.a.kind == "assign" {
                    this.genAssign(n.a.a)
                } else {
                    this.genExpr(n.a.a)
                }
            } else {
                this.genExpr(n.a)
            }
        }
        this.be.lbl(condL)
        if n.b != nil {
            var mark = this.ntemp
            var c = this.genExpr(n.b)
            this.be.brZero(c, endL)
            this.ntemp = mark
        }
        this.breaks.add(endL)
        this.continues.add(postL)
        if n.d != nil {
            this.genBlock(n.d)
        }
        this.breaks.remove(this.breaks.length - 1)
        this.continues.remove(this.continues.length - 1)
        this.be.lbl(postL)
        if n.c != nil {
            if n.c.kind == "assign" {
                this.genAssign(n.c)
            } else {
                this.genExpr(n.c)
            }
        }
        this.be.jmp(condL)
        this.be.lbl(endL)
    }

    /* for 循环的区间形式与集合形式 */
    genForeach(n: Node): void {
        var iter = n.a
        var it = iter.ty
        if it == nil {
            return
        }
        if it.kind == "gen" && it.elem != nil {
            it = it.elem
        }
        var varSlot = n.sym
        var condL = this.newLabel()
        var stepL = this.newLabel()
        var endL = this.newLabel()

        if iter.kind == "binary" && (iter.op == ".." || iter.op == "..=") {
            var lo = this.genExpr(iter.a)
            var hi = this.genExpr(iter.b)
            var iv = this.allocTemp()
            var hv = this.allocTemp()
            this.be.copyW(lo, iv)
            this.be.copyW(hi, hv)
            this.be.lbl(condL)
            if iter.op == "..=" {
                this.be.brCmpW(">", iv, hv, endL)
            } else {
                this.be.brCmpW(">=", iv, hv, endL)
            }
            this.be.copyW(iv, this.localOff(varSlot.slot))
            this.breaks.add(endL)
            this.continues.add(stepL)
            this.genBlock(n.b)
            this.breaks.remove(this.breaks.length - 1)
            this.continues.remove(this.continues.length - 1)
            this.be.lbl(stepL)
            var one = this.allocTemp()
            this.be.immW(one, 1)
            this.be.arithW("+", iv, one, iv)
            this.be.jmp(condL)
            this.be.lbl(endL)
            return
        }

        /* 原生数组：按下标顺序读元素值（元素宽度取自对象头 ESz） */
        if it.kind == "narr" {
            var coll0 = this.genExpr(iter)
            if iter.ty != nil && iter.ty.kind == "gen" && iter.ty.elem != nil {
                coll0 = this.convert(coll0, iter.ty, iter.ty.elem)
            }
            var idx0 = this.allocTemp()
            this.be.immW(idx0, 0)
            this.be.lbl(condL)
            /* 越界直接结束循环；边界检查与地址计算合并为一条后端操作 */
            var addr0 = this.allocTemp()
            this.be.elemAddrN(coll0, idx0, addr0, endL)
            var raw0 = this.loadAt(addr0, 0, it.elem)
            var kSlot0 = varSlot
            if kSlot0.ty == nil {
                kSlot0.ty = it.elem
            }
            var kv0 = this.convert(raw0, it.elem, kSlot0.ty)
            this.be.copyW(kv0, this.localOff(kSlot0.slot))
            this.breaks.add(endL)
            this.continues.add(stepL)
            this.genBlock(n.b)
            this.breaks.remove(this.breaks.length - 1)
            this.continues.remove(this.continues.length - 1)
            this.be.lbl(stepL)
            var one0 = this.allocTemp()
            this.be.immW(one0, 1)
            this.be.arithW("+", idx0, one0, idx0)
            this.be.jmp(condL)
            this.be.lbl(endL)
            return
        }

        /* 集合：collT=原集合，iterT=迭代数组（map 取键数组） */
        var coll = this.genExpr(iter)
        if iter.ty != nil && iter.ty.kind == "gen" && iter.ty.elem != nil {
            coll = this.convert(coll, iter.ty, iter.ty.elem)
            it = iter.ty.elem
        }
        /* 运行时容器（类实现）的元素是装箱指针 */
        var useClass = it.cls != nil && it.kind != "string"
        /* map/set 迭代的是 keys()/values() 返回的 Vector，长度与取元素走 Vector */
        var iterCls = ""
        if useClass {
            iterCls = it.cls.name
        }
        if it.kind == "map" || it.kind == "set" {
            iterCls = "Vector"
        }
        var collT = this.allocTemp()
        var iterT = this.allocTemp()
        this.be.copyW(coll, collT)
        this.be.copyW(coll, iterT)
        if it.kind == "map" {
            if useClass {
                var ks = this.callMethodDirect(collT, it.cls.name, "keys", [])
                this.be.copyW(ks, iterT)
            } else {
                this.be.placeArgs([collT], [false])
                this.be.call(this.rt("yi_map_keys"))
                this.be.endArgs()
                this.be.takeRet(iterT, false)
            }
        } else if it.kind == "set" {
            if useClass {
                var vs = this.callMethodDirect(collT, it.cls.name, "values", [])
                this.be.copyW(vs, iterT)
            } else {
                this.be.placeArgs([collT], [false])
                this.be.call(this.rt("yi_set_values"))
                this.be.endArgs()
                this.be.takeRet(iterT, false)
            }
        }

        var lenT = this.allocTemp()
        var idxT = this.allocTemp()
        if it.kind == "string" {
            this.be.placeArgs([iterT], [false])
            this.be.call(this.strSym("yi_string_len"))
            this.be.endArgs()
            this.be.takeRet(lenT, false)
        } else if useClass {
            var ln = this.callMethodDirect(iterT, iterCls, "length", [])
            this.be.copyW(ln, lenT)
        } else {
            this.be.placeArgs([iterT], [false])
            this.be.call(this.rt("yi_array_len"))
            this.be.endArgs()
            this.be.takeRet(lenT, false)
        }
        this.be.immW(idxT, 0)

        this.be.lbl(condL)
        this.be.brCmpW(">=", idxT, lenT, endL)

        var elemT = this.allocTemp()
        var elemTy = it.elem
        if it.kind == "string" {
            this.be.placeArgs([iterT, idxT], [false, false])
            this.be.call(this.strSym("yi_string_at"))
            this.be.endArgs()
            this.be.takeRet(elemT, false)
        } else if iterCls == "Vector" && this.selfHosted {
            /* Vector 迭代：内联取元素箱（紧凑元素在临时箱里还原），
             * 省掉每次迭代一次 get 调用与一次装箱分配 */
            var eg = this.inlineArrGet(iterT, idxT, it.elem)
            this.be.copyW(eg, elemT)
            elemTy = this.wrapGen(it.elem)
        } else if useClass {
            var ep = this.callMethodDirect(iterT, iterCls, "get", [idxT])
            this.be.copyW(ep, elemT)
            elemTy = this.wrapGen(it.elem)
        } else {
            var boxPtr = this.allocTemp()
            this.be.placeArgs([iterT, idxT], [false, false])
            this.be.call(this.rt("yi_array_get_box"))
            this.be.endArgs()
            this.be.takeRet(boxPtr, false)
            this.be.loadFld(boxPtr, 8, elemT)
        }

        /* 绑定循环变量 */
        var kSlot = varSlot
        var vSlot: Sym = nil
        if n.text.length > 0 {
            kSlot = new Sym("k", "var")
            kSlot.slot = n.extra
            vSlot = varSlot
        }
        if kSlot.ty == nil {
            kSlot.ty = it.elem
        }
        var kv = this.convert(elemT, elemTy, kSlot.ty)
        this.be.copyW(kv, this.localOff(kSlot.slot))

        if vSlot != nil {
            var boxA = this.allocTemp()
            this.boxInto(kv, kSlot.ty, this.box0)
            this.be.addrOf(boxA, this.box0)
            var ptr = this.allocTemp()
            if useClass {
                var vp = this.callMethodDirect(collT, it.cls.name, "get", [boxA])
                this.be.copyW(vp, ptr)
            } else {
                this.be.placeArgs([collT, boxA], [false, false])
                this.be.call(this.rt("yi_map_get_box"))
                this.be.endArgs()
                this.be.takeRet(ptr, false)
            }
            var vt = this.allocTemp()
            var vtTy = it.elem2
            if useClass {
                this.be.copyW(ptr, vt)
                vtTy = this.wrapGen(it.elem2)
            } else {
                this.be.loadFld(ptr, 8, vt)
            }
            var vv = this.convert(vt, vtTy, vSlot.ty)
            this.be.copyW(vv, this.localOff(vSlot.slot))
        }

        this.breaks.add(endL)
        this.continues.add(stepL)
        this.genBlock(n.b)
        this.breaks.remove(this.breaks.length - 1)
        this.continues.remove(this.continues.length - 1)
        this.be.lbl(stepL)
        var one2 = this.allocTemp()
        this.be.immW(one2, 1)
        this.be.arithW("+", idxT, one2, idxT)
        this.be.jmp(condL)
        this.be.lbl(endL)
    }

    genReturn(n: Node): void {
        if n.a != nil {
            var v = this.genExpr(n.a)
            v = this.convert(v, n.a.ty, this.cur_ret)
            var isF = this.cur_ret != nil && this.cur_ret.kind == "float"
            /* ARC：返回值交给调用方一个计数（新建值本身就已带有该计数）。
             * 判定同时看右值类型与函数声明的返回类型：运行时的桥接函数常把
             * 对象指针声明成 int 返回；泛型返回 string 时右值类型是类型参数，
             * 这两种情况都必须补 retain，否则被调方退出时会释放调用方仍在用的对象。 */
            var retArc = this.isArcTy(this.cur_ret) ||
                         (n.a.ty != nil && this.isArcTy(n.a.ty))
            /* 直接返回本作用域的局部变量：把这份计数"移"给调用方，
             * 既不额外 retain，也不在退出时 release（否则每层返回都多留一个计数）。 */
            var moveSym: Sym = nil
            if !this.ownsResult(n.a) && n.a.kind == "ident" && n.a.sym != nil &&
               n.a.sym.kind != "param" && n.a.sym.arc_owned {
                moveSym = n.a.sym
            }
            if retArc && !this.ownsResult(n.a) && moveSym == nil {
                this.emitRetain(v)
            }
            /* 提前返回：先逆序调用仍在作用域内的对象 deinit，再 release 持有计数，
             * 最后写返回值（返回值已经持有计数，不会被回收）。 */
            this.genDeinitRange(0, this.obj_count)
            this.genReleaseRange(0, this.arc_count, moveSym)
            this.be.retVal(v, isF)
        } else {
            this.genDeinitRange(0, this.obj_count)
            this.genReleaseRange(0, this.arc_count, nil)
            this.be.retVal(this.zero, false)
        }
        this.be.jmp(this.end_label)
    }

    /* ------------------------------------------------------------ 赋值 */

    genAssign(n: Node): void {
        var target = n.a
        var v = this.genExpr(n.b)
        var vraw = v
        var compound = n.op != "="
        if compound {
            var old = this.genExpr(target)
            var op = n.op.substring(0, 1)
            /* 字符串 += 走拼接，不能按整数加法编码 */
            if op == "+" && target.ty != nil && target.ty.kind == "string" {
                var la2 = this.convert(old, target.ty, this.sema.t_string)
                var lb2 = this.convert(v, n.b.ty, this.sema.t_string)
                var cd2 = this.allocTemp()
                this.be.placeArgs([la2, lb2], [false, false])
                this.be.call(this.strSym("yi_string_concat"))
                this.be.endArgs()
                this.be.takeRet(cd2, false)
                /* 右值若是新建字符串，拼接后归还 */
                if this.ownsResult(n.b) {
                    this.relTemp(lb2)
                }
                v = cd2
            } else {
                v = this.genArith(op, old, target.ty, v, n.b.ty)
            }
        }
        var tt = target.ty
        if !compound {
            v = this.convert(v, n.b.ty, tt)
        }
        var ownsNew = this.ownsResult(n.b)
        if compound && tt != nil && tt.kind == "string" {
            /* 复合赋值的自有值是拼接结果（v），不是右值操作数（借用） */
            ownsNew = true
            vraw = v
        }
        if target.kind == "ident" {
            if target.sym != nil {
                if target.sym.kind == "global" {
                    /* 全局变量：写入 _YI_G_<名字> 指向的 8 字节槽。
                     * 全局是持有者：新值 retain、旧值 release，右值临时计数归还。 */
                    var ga = this.allocTemp()
                    this.be.addrSym(ga, this.sym(this.globSym(target.sym)))
                    if this.isArcTy(tt) {
                        var gold = this.allocTemp()
                        this.be.loadFld(ga, 0, gold)
                        /* 全局是持有者：不管右值是新建值还是借用值，都先 retain
                         * 一份（新建值的那份临时计数在下面归还），再放掉旧值。 */
                        this.emitRetain(v)
                        this.be.storeFld(ga, 0, v)
                        this.relHolder(gold)
                    } else {
                        this.be.storeFld(ga, 0, v)
                    }
                    if ownsNew {
                        this.relTemp(vraw)
                    }
                    return
                }
                if target.sym.kind == "capture" {
                    var cbase = this.allocTemp()
                    this.be.loadFld(this.localOff(1), target.sym.off, cbase)
                    if this.isArcTy(tt) {
                        var cold = this.allocTemp()
                        this.be.loadFld(cbase, 0, cold)
                        /* 闭包槽同理是持有者：先 retain 新值，再放掉旧值 */
                        this.emitRetain(v)
                        this.be.storeFld(cbase, 0, v)
                        this.relHolder(cold)
                    } else {
                        this.be.storeFld(cbase, 0, v)
                    }
                    /* 闭包槽同样是持有者：右值自带的临时计数要还回去 */
                    if ownsNew {
                        this.relTemp(vraw)
                    }
                    return
                }
                var lsym = target.sym
                if this.isArcTy(tt) {
                    /* 先 retain 新值（自赋值安全），再放掉旧值，最后写槽。
                     * 右值如果是新建值就直接接管它的那份计数（不额外 retain），
                     * 因此这里也不能再 release 右值 —— 否则会把变量手上唯一
                     * 的引用放掉，变成悬垂指针。 */
                    if !ownsNew {
                        this.emitRetain(v)
                    }
                    if lsym.arc_owned {
                        this.relScope(lsym)
                    }
                    this.be.copyW(v, this.localOff(lsym.slot))
                    if !lsym.arc_owned {
                        this.recordArc(lsym)
                    }
                } else {
                    this.be.copyW(v, this.localOff(lsym.slot))
                }
            }
            return
        }
        /* *p = v：按地址写入（宽度由 Ptr<T> 的 T 决定） */
        if target.kind == "deref" {
            if this.isArcTy(tt) {
                this.emitRetain(v)
            }
            var dp = this.genExpr(target.a)
            this.storeAt(dp, 0, this.ptrElemType(target.a.ty), v)
            if ownsNew {
                this.relTemp(vraw)
            }
            return
        }
        if target.kind == "member" && target.sym != nil && target.sym.kind == "method" {
            /* 属性写入：obj.prop = v → set_prop(v)（get_ 解析出的读取换回对应的 set_） */
            var owner3 = target.sym.owner
            var setter3 = target.sym
            if target.sym.name.startsWith("get_") && owner3 != nil {
                var pn = target.sym.name.substring(4, target.sym.name.length - 4)
                var sp3 = owner3.findMethod("set_" + pn)
                if sp3 != nil {
                    setter3 = sp3
                }
            }
            if owner3 == nil || setter3.name.startsWith("get_") {
                return
            }
            var want3: T = nil
            if setter3.ptypes.length > 1 {
                want3 = setter3.ptypes[1]
            }
            if want3 != nil && want3.kind != "tparam" {
                v = this.convert(v, n.b.ty, want3)
            }
            var recv3 = this.genExpr(target.a)
            this.be.placeArgs([recv3, v], [false, false])
            this.be.call(this.sym(this.methodSymbol(owner3, this.realSymName(setter3))))
            this.be.endArgs()
            return
        }
        if target.kind == "member" && target.sym != nil && target.sym.kind == "field" {
            var base = this.genExpr(target.a)
            /* 基址是泛型擦除的装箱元素（如 arr[i].f = v）：先拆箱成具体对象指针 */
            if target.a.ty != nil && target.a.ty.kind == "gen" && target.a.ty.elem != nil {
                base = this.convert(base, target.a.ty, target.a.ty.elem)
            }
            /* 泛型擦除字段：把 16 字节装箱值整块复制进字段区 */
            if target.sym.ty != nil && (target.sym.ty.kind == "tparam" ||
                                        target.sym.ty.kind == "gen") {
                var offc = this.allocTemp()
                this.be.immW(offc, target.sym.off)
                var addr = this.allocTemp()
                this.be.arithW("+", base, offc, addr)
                var src = v
                if n.b.ty != nil && !n.b.ty.isBoxed() && n.b.ty.kind != "any" {
                    /* 具体值：先装箱再整块复制 */
                    var btag2 = this.allocTemp()
                    var bpay2 = this.allocTemp()
                    this.boxInto(v, n.b.ty, bpay2)
                    var baddr2 = this.allocTemp()
                    this.be.addrOf(baddr2, bpay2)
                    src = baddr2
                }
                this.callMethodDirect(addr, "Any", "copyHold", [src])
                return
            }
            /* 字段是持有者：以"字段声明类型"为准判断是否引用类型并 retain 新值。
             * 解析阶段的右值常常还没有静态类型（n.b.ty 为 nil，如 n.name = tok.text），
             * 只看右值会漏掉 retain，字段就成了借用 —— 一旦词法单元被回收，
             * 字段里的字符串也跟着释放。 */
            var fty = target.sym.ty
            if fty != nil && this.isArcTy(fty) {
                if n.b != nil && n.b.kind != "nil" {
                    this.emitRetain(v)
                }
                /* 字段是持有者：覆盖前先放掉旧值（先 retain 新值，自赋值也安全） */
                var fofs = this.allocTemp()
                this.be.immW(fofs, target.sym.off)
                var faddr = this.allocTemp()
                this.be.arithW("+", base, fofs, faddr)
                var oldv = this.allocTemp()
                this.be.loadFld(faddr, 0, oldv)
                this.relHolder(oldv)
            } else if n.b != nil && this.isArcTy(n.b.ty) {
                this.emitRetain(v)
            }
            this.storeAt(base, target.sym.off, fty, v)
            /* 右值自带的计数归调用方：字段已经 retain 过一份，这里把临时量还掉，
             * 否则每写一个字段就多一个引用（字段指向的对象越堆越多）。 */
            if ownsNew {
                this.relTemp(vraw)
            }
            return
        }
        if target.kind == "index" {
            var ct = target.a.ty
            var coll = this.genExpr(target.a)
            /* 容器本身是装箱元素（Vector<Map<...>>[i]）：先拆箱成具体容器 */
            if ct != nil && ct.kind == "gen" && ct.elem != nil {
                coll = this.convert(coll, ct, ct.elem)
                ct = ct.elem
            }
            var idx = this.genExpr(target.b)
            if target.b.ty != nil && target.b.ty.kind == "gen" && ct.kind != "map" {
                idx = this.unboxed(idx, target.b.ty)
            }
            var boxK = this.allocTemp()
            var boxV = this.allocTemp()
            var useClass = ct != nil && ct.cls != nil
            /* 指针下标写入 p[i] = v：地址 = p + sizeof(T)*i，按 T 的宽度写 */
            if ct != nil && ct.kind == "ptr" {
                var pesz2 = this.ptrElemSize(ct)
                var paddr2 = this.ptrIndexAddr(coll, idx, pesz2)
                if this.isArcTy(tt) {
                    this.emitRetain(v)
                }
                this.storeAt(paddr2, 0, ct.elem, v)
                if ownsNew {
                    this.relTemp(vraw)
                }
                return
            }
            /* 原生数组：按下标直接写元素值（越界忽略） */
            if ct != nil && ct.kind == "narr" {
                var skip0 = this.newLabel()
                var addr1 = this.allocTemp()
                this.be.elemAddrN(coll, idx, addr1, skip0)
                this.storeAt(addr1, 0, ct.elem, v)
                this.be.lbl(skip0)
                return
            }
            if ct.kind == "map" {
                this.boxInto(idx, target.b.ty, this.box0)
                this.boxInto(v, tt, this.box1)
                this.be.addrOf(boxK, this.box0)
                this.be.addrOf(boxV, this.box1)
                if useClass {
                    this.callMethodDirect(coll, ct.cls.name, "set", [boxK, boxV])
                    if ownsNew {
                        this.relTemp(vraw)
                    }
                    return
                }
                this.be.placeArgs([coll, boxK, boxV], [false, false, false])
                this.be.call(this.rt("yi_map_set"))
                this.be.endArgs()
                if ownsNew {
                    this.relTemp(vraw)
                }
                return
            }
            this.boxInto(v, tt, this.box1)
            this.be.addrOf(boxV, this.box1)
            /* 裸写元素（内联 Vector 写 / yi_array_set）不经过容器的 set/add：
             * 元素是引用时必须在这里补一次 retain，否则容器析构时会把元素多减
             * 一次（提前释放，留下悬垂引用）。判定要用"容器元素类型"——泛型
             * Vector<T> 的下标 target.ty 可能是擦除后的 gen，isArcTy(gen) 为 false。 */
            /* 元素是否需要计数，按"容器元素类型"判定：泛型容器下标的 target.ty
             * 是擦除后的 T<X>（gen），isArcTy(gen) 为 false，照它判断会漏掉 retain，
             * 结果容器析构时把元素多减一次（提前释放，悬垂引用）。 */
            var ety2: T = tt
            if ct != nil && ct.elem != nil {
                ety2 = ct.elem
            }
            var boxed2 = tt != nil && (tt.kind == "gen" || tt.kind == "tparam")
            if useClass {
                if this.isArrayCls(ct) {
                    if this.isArcTy(ety2) {
                        if boxed2 && this.selfHosted {
                            /* 值本身是 16 字节箱：retain 箱里的载荷 */
                            this.be.placeArgs([boxV], [false])
                            this.be.call(this.rt("yi_rt_coll_retain_box"))
                            this.be.endArgs()
                        } else {
                            this.emitRetain(v)
                        }
                    }
                    this.inlineArrSet(coll, idx, boxV, ct.elem)
                    if ownsNew {
                        this.relTemp(vraw)
                    }
                    return
                }
                this.callMethodDirect(coll, ct.cls.name, "set", [idx, boxV])
                if ownsNew {
                    this.relTemp(vraw)
                }
                return
            }
            /* 运行时数组写入同样是裸写元素：引用元素先 retain */
            if this.isArcTy(ety2) {
                if boxed2 && this.selfHosted {
                    this.be.placeArgs([boxV], [false])
                    this.be.call(this.rt("yi_rt_coll_retain_box"))
                    this.be.endArgs()
                } else {
                    this.emitRetain(v)
                }
            }
            this.be.placeArgs([coll, idx, boxV], [false, false, false])
            this.be.call(this.rt("yi_array_set"))
            this.be.endArgs()
            if ownsNew {
                this.relTemp(vraw)
            }
            return
        }
    }

    /* ------------------------------------------------------------ 表达式 */

    genExpr(n: Node): int {
        if n == nil {
            return this.zero
        }
        var k = n.kind
        if k == "int" {
            var d = this.allocTemp()
            this.be.immW(d, n.ival)
            return d
        }
        if k == "float" {
            var df = this.allocTemp()
            this.be.constD(df, this.floatLabel(n.text))
            return df
        }
        if k == "bool" {
            var db = this.allocTemp()
            if n.flag {
                this.be.immW(db, 1)
            } else {
                this.be.immW(db, 0)
            }
            return db
        }
        if k == "nil" {
            return this.zero
        }
        if k == "string" {
            /* 字面量是静态常量对象（见 genData 的 .LstrO 表）：
             * 直接取地址，不再每次求值都新建 String（那会把比较/判断密集的
             * 代码变成海量短命字符串分配，自举时峰值可达数 GB）。 */
            var ds = this.allocTemp()
            this.be.addrSym(ds, this.sym(this.strObjLabel(n.text)))
            return ds
        }
        if k == "ident" {
            if n.sym == nil {
                return this.zero
            }
            if n.sym.kind == "enumitem" {
                var de = this.allocTemp()
                this.be.immW(de, n.sym.enum_val)
                return de
            }
            if n.sym.kind == "global" {
                /* 全局变量：从 _YI_G_<名字> 读取 */
                var gs = this.allocTemp()
                this.be.addrSym(gs, this.sym(this.globSym(n.sym)))
                var gv = this.allocTemp()
                this.be.loadFld(gs, 0, gv)
                return gv
            }
            /* 函数名当作值：取函数地址（供线程入口 / Call 使用） */
            if n.sym.kind == "func" {
                var fa = this.allocTemp()
                this.be.addrSym(fa, this.sym(this.funcSym(n.sym.pkg, this.realSymName(n.sym))))
                return fa
            }
            /* 闭包捕获变量：从环境指针（槽 1）的 off 处读取 */
            if n.sym.kind == "capture" {
                var cv = this.allocTemp()
                this.be.loadFld(this.localOff(1), n.sym.off, cv)
                return cv
            }
            return this.localOff(n.sym.slot)
        }
        if k == "enumref" {
            var de2 = this.allocTemp()
            if n.sym != nil {
                this.be.immW(de2, n.sym.enum_val)
            } else {
                this.be.immW(de2, 0)
            }
            return de2
        }
        if k == "this" {
            if n.sym != nil && n.sym.kind == "capture" {
                var tc = this.allocTemp()
                this.be.loadFld(this.localOff(1), n.sym.off, tc)
                return tc
            }
            return this.localOff(1)
        }
        if k == "super" {
            return this.localOff(1)
        }
        if k == "sizeof" {
            /* sizeof(T)：语义阶段已算成常量 */
            var dsz = this.allocTemp()
            this.be.immW(dsz, n.ival)
            return dsz
        }
        if k == "addrof" {
            return this.genAddrOf(n.a)
        }
        if k == "deref" {
            var dp = this.genExpr(n.a)
            return this.loadAt(dp, 0, this.ptrElemType(n.a.ty))
        }
        if k == "lambda" {
            return this.genLambda(n)
        }
        if k == "member" {
            return this.genMember(n)
        }
        if k == "index" {
            return this.genIndex(n)
        }
        if k == "call" {
            return this.genCall(n)
        }
        if k == "new" {
            return this.genNew(n)
        }
        if k == "cast" {
            var v = this.genExpr(n.a)
            return this.convert(v, n.a.ty, n.ty)
        }
        if k == "is" {
            /* x is T：沿类型描述符的 parent 链比较 */
            var o = this.unboxed(this.genExpr(n.a), n.a.ty)
            var tgt: T = nil
            if n.sym != nil {
                tgt = n.sym.ty
            }
            var r = this.allocTemp()
            if tgt == nil || tgt.cls == nil {
                this.be.immW(r, 0)
                return r
            }
            /* 数值/布尔/nil/any/类型参数的值不是对象指针本身：走带标签或
             * 分配器标记判定的入口，避免把数值载荷当对象指针（否则 any 上
             * 的 is 会踩空指针）；指针型 int（运行时的裸指针）同样适用。 */
            var opndT = n.a.ty
            var helper = ""
            if opndT != nil && opndT.kind == "tparam" {
                helper = "box"
            } else if opndT == nil || opndT.kind == "any" || opndT.isInt() ||
                      opndT.kind == "float" || opndT.kind == "bool" || opndT.kind == "nil" {
                helper = "any"
            }
            if helper.length > 0 {
                var bd = this.allocTemp()
                var hname = ""
                if tgt.cls.kind == "interface" {
                    this.be.immW(bd, tgt.cls.iface_id)
                    if helper == "any" {
                        hname = "yi_any_is_iface"
                    } else {
                        hname = "yi_box_is_iface"
                    }
                } else {
                    this.be.addrSym(bd, this.sym(this.typeSym(tgt.cls)))
                    if helper == "any" {
                        hname = "yi_any_is_instance"
                    } else {
                        hname = "yi_box_is_instance"
                    }
                }
                this.be.placeArgs([o, bd], [false, false])
                this.be.call(this.rt(hname))
                this.be.endArgs()
                this.be.takeRet(r, false)
                return r
            }
            var desc = this.allocTemp()
            if tgt.cls.kind == "interface" {
                /* 接口判定：接口表里存在该接口即成立 */
                this.be.immW(desc, tgt.cls.iface_id)
                this.be.placeArgs([o, desc], [false, false])
                this.be.call(this.rt("yi_itab"))
                this.be.endArgs()
                this.be.takeRet(r, false)
                var zslot = this.allocTemp()
                this.be.immW(zslot, 0)
                var r2 = this.allocTemp()
                this.be.setCmpW("!=", r, zslot, r2)
                return r2
            }
            this.be.addrSym(desc, this.sym(this.typeSym(tgt.cls)))
            this.be.placeArgs([o, desc], [false, false])
            this.be.call(this.rt("yi_is_instance"))
            this.be.endArgs()
            this.be.takeRet(r, false)
            return r
        }
        if k == "as" {
            /* x as T：受检转换，失败即 panic */
            var o2 = this.unboxed(this.genExpr(n.a), n.a.ty)
            var tgt2 = n.ty
            if tgt2 == nil || tgt2.cls == nil {
                return o2
            }
            /* 数值/布尔/nil/any 操作数：用带分配器标记判定的入口
             *（运行时会把裸指针放在 int/any 里，需要按"是否对象块"区分） */
            var opndA = n.a.ty
            var anyOpnd = opndA != nil && (opndA.kind == "any" || opndA.isInt() ||
                          opndA.kind == "float" || opndA.kind == "bool" || opndA.kind == "nil")
            var d2 = this.allocTemp()
            if tgt2.cls.kind == "interface" {
                /* 接口转换：查接口表 */
                this.be.immW(d2, tgt2.cls.iface_id)
                var tab = this.allocTemp()
                this.be.placeArgs([o2, d2], [false, false])
                if anyOpnd {
                    this.be.call(this.rt("yi_any_is_iface"))
                } else {
                    this.be.call(this.rt("yi_itab"))
                }
                this.be.endArgs()
                this.be.takeRet(tab, false)
                var okL2 = this.newLabel()
                this.be.brNonZero(tab, okL2)
                var msg2 = new Node("string", n.line, n.col)
                msg2.text = "类型转换失败（as 接口）"
                msg2.ty = this.sema.t_string
                var m2 = this.genExpr(msg2)
                this.be.placeArgs([m2], [false])
                this.be.call(this.rt("yi_panic"))
                this.be.endArgs()
                this.be.lbl(okL2)
                return o2
            }
            this.be.addrSym(d2, this.sym(this.typeSym(tgt2.cls)))
            var ok = this.allocTemp()
            this.be.placeArgs([o2, d2], [false, false])
            if anyOpnd {
                this.be.call(this.rt("yi_any_is_instance"))
            } else {
                this.be.call(this.rt("yi_is_instance"))
            }
            this.be.endArgs()
            this.be.takeRet(ok, false)
            var okL = this.newLabel()
            this.be.brNonZero(ok, okL)
            var msg = new Node("string", n.line, n.col)
            msg.text = "类型转换失败（as）"
            msg.ty = this.sema.t_string
            var m = this.genExpr(msg)
            this.be.placeArgs([m], [false])
            this.be.call(this.rt("yi_panic"))
            this.be.endArgs()
            this.be.lbl(okL)
            return o2
        }
        if k == "unary" {
            return this.genUnary(n)
        }
        if k == "binary" {
            return this.genBinary(n)
        }
        if k == "ternary" {
            return this.genTernary(n)
        }
        if k == "assign" {
            this.genAssign(n)
            return this.genExpr(n.a)
        }
        if k == "preinc" {
            return this.genIncDec(n.a, n.op == "++", true)
        }
        if k == "postinc" {
            return this.genIncDec(n.a, n.op == "++", false)
        }
        if k == "arraylit" {
            return this.genArrayLit(n)
        }
        if k == "maplit" {
            return this.genMapLit(n)
        }
        return this.zero
    }

    genMember(n: Node): int {
        var s = n.sym
        if s == nil {
            return this.zero
        }
        var base = this.genExpr(n.a)
        if n.a.ty != nil && n.a.ty.kind == "gen" && n.a.ty.elem != nil {
            base = this.convert(base, n.a.ty, n.a.ty.elem)
        }
        if s.kind == "field" {
            /* 泛型擦除字段：字段里存的是 16 字节装箱值，读出其地址 */
            if s.ty != nil && (s.ty.kind == "tparam" || s.ty.kind == "gen") {
                var offc = this.allocTemp()
                this.be.immW(offc, s.off)
                var addr = this.allocTemp()
                this.be.arithW("+", base, offc, addr)
                return addr
            }
            return this.loadAt(base, s.off, s.ty)
        }
        if s.kind == "method" && s.owner != nil {
            /* Vector.length：直接读对象头里的 len（offset 32） */
            if this.isArrayK(s.owner) && s.name == "length" {
                var dl = this.allocTemp()
                this.be.loadFld(base, Off.Len, dl)
                return dl
            }
            /* String.length：字符串类实例布局与字符串对象一致，同样读 len */
            if s.owner.name == "String" && s.name == "length" {
                var dls = this.allocTemp()
                this.be.loadFld(base, Off.Len, dls)
                return dls
            }
            /* 无参方法按属性读取：a.length / m.size */
            this.be.placeArgs([base], [false])
            this.be.call(this.sym(this.methodSymbol(s.owner, this.realSymName(s))))
            this.be.endArgs()
            var dst = this.allocTemp()
            this.be.takeRet(dst, s.ret != nil && s.ret.kind == "float")
            return dst
        }
        if s.kind == "builtin" {
            /* 字符串长度：直接读对象头里的 len（offset 32） */
            if s.cname == "yi_string_len" {
                var dsl = this.allocTemp()
                this.be.loadFld(base, Off.Len, dsl)
                return dsl
            }
            var dst2 = this.allocTemp()
            this.be.placeArgs([base], [false])
            this.be.call(this.rt(s.cname))
            this.be.endArgs()
            this.be.takeRet(dst2, s.ret != nil && s.ret.kind == "float")
            return dst2
        }
        return this.zero
    }

    /* 类型在内存里的字节宽度：装箱元素（T / T<X>）16，其余取自然宽度 */
    memBytes(t: T): int {
        if t == nil {
            return 8
        }
        if t.kind == "tparam" || t.kind == "gen" {
            return 16
        }
        return t.bwidth
    }

    /* 读入时是否符号扩展（有符号整数 true；float/bool/无符号 false） */
    memSigned(t: T): bool {
        if t == nil {
            return false
        }
        return t.bsign
    }

    /* 容器元素的存储宽度：装箱元素（any / T / T<X>）整箱 16，其余取自然宽度 */
    elemWidth(t: T): int {
        if t == nil {
            return 16
        }
        if t.kind == "any" || t.kind == "tparam" || t.kind == "gen" {
            return 16
        }
        return t.bwidth
    }

    /* 容器元素的装箱标签（紧凑存放时运行时据此还原标签） */
    elemTag(t: T): int {
        if t != nil {
            if t.kind == "int" || t.kind == "enum" {
                return BoxTag.Int
            }
            if t.kind == "uint" {
                return BoxTag.Uint
            }
            if t.kind == "bool" {
                return BoxTag.Bool
            }
            if t.kind == "float" {
                return BoxTag.Float
            }
            if t.kind == "nil" {
                return BoxTag.Nil
            }
        }
        return BoxTag.Ref
    }

    /* 写入容器对象的元素布局字段（Vector 的 esz / etag）：
     * 创建点静态类型已知时用自然宽度紧凑存放，泛型擦除处保持默认整箱。 */
    emitVecMeta(obj: int, elemT: T): void {
        var w = this.allocTemp()
        this.be.immW(w, this.elemWidth(elemT))
        this.be.storeFld(obj, Off.ESz, w)
        var g = this.allocTemp()
        this.be.immW(g, this.elemTag(elemT))
        this.be.storeFld(obj, Off.ETag, g)
    }

    /* 指针元素宽度（Ptr<T> 的 T 的自然宽度：1/2/4/8） */
    ptrElemSize(t: T): int {
        if t != nil && t.kind == "ptr" {
            if t.elem != nil {
                return t.elem.bwidth
            }
            return t.esz
        }
        return 8
    }

    /* 指针元素类型（Ptr<T> 的 T），没有元素信息时返回 nil */
    ptrElemType(t: T): T {
        if t != nil && t.kind == "ptr" {
            return t.elem
        }
        return nil
    }

    /* 从地址槽 addr + off 按类型读一个值并返回结果槽：
     *   8 字节整字直读；1/2/4 字节按符号/零扩展；
     *   float32 再把 32 位位模式展开成双精度（运行期 f32_to_f64）。 */
    loadAt(addr: int, off: int, t: T): int {
        var w = this.memBytes(t)
        var dst = this.allocTemp()
        if w == 8 {
            this.be.loadFld(addr, off, dst)
            return dst
        }
        this.be.loadFldN(addr, off, dst, w, this.memSigned(t))
        if t != nil && t.kind == "float" && w == 4 {
            var d = this.allocTemp()
            this.be.placeArgs([dst], [false])
            this.be.call(this.sym(this.funcSym("runtime", "f32_to_f64")))
            this.be.endArgs()
            this.be.takeRet(d, true)
            return d
        }
        return dst
    }

    /* 把值 src 按类型写进地址槽 addr + off（float32 先压成 32 位位模式） */
    storeAt(addr: int, off: int, t: T, src: int): void {
        var w = this.memBytes(t)
        if w == 8 {
            this.be.storeFld(addr, off, src)
            return
        }
        if t != nil && t.kind == "float" && w == 4 {
            var b = this.allocTemp()
            this.be.placeArgs([src], [true])
            this.be.call(this.sym(this.funcSym("runtime", "f64_to_f32")))
            this.be.endArgs()
            this.be.takeRet(b, false)
            this.be.storeFldN(addr, off, b, 4)
            return
        }
        this.be.storeFldN(addr, off, src, w)
    }

    /* 指针下标地址：base + sizeof(T) * idx（不做越界检查） */
    ptrIndexAddr(base: int, idx: int, esz: int): int {
        var step = this.allocTemp()
        this.be.immW(step, esz)
        var off = this.allocTemp()
        this.be.arithW("*", idx, step, off)
        var addr = this.allocTemp()
        this.be.arithW("+", base, off, addr)
        return addr
    }

    genIndex(n: Node): int {
        var ct = n.a.ty
        var coll = this.genExpr(n.a)
        var idxRaw = this.genExpr(n.b)
        var idx = idxRaw
        var idxBoxed = n.b.ty != nil && n.b.ty.isBoxed()
        if !idxBoxed {
            idx = this.unboxed(idxRaw, n.b.ty)
        }
        if ct != nil && ct.kind == "gen" && ct.elem != nil {
            coll = this.convert(coll, ct, ct.elem)
            ct = ct.elem
        }
        var dst = this.allocTemp()
        /* 指针下标 p[i]：地址 = p + sizeof(T)*i，按 T 的宽度读取 */
        if ct != nil && ct.kind == "ptr" {
            var pesz = this.ptrElemSize(ct)
            var paddr = this.ptrIndexAddr(coll, idx, pesz)
            return this.loadAt(paddr, 0, ct.elem)
        }
        /* 原生数组：按下标直接取元素值（越界得 0），元素宽度取自对象头 esz */
        if ct != nil && ct.kind == "narr" {
            var bad0 = this.newLabel()
            var fin0 = this.newLabel()
            var addr0 = this.allocTemp()
            /* 边界检查 + 地址计算合成一条后端操作（步长取对象头 ESz） */
            this.be.elemAddrN(coll, idx, addr0, bad0)
            var ev = this.loadAt(addr0, 0, ct.elem)
            this.be.copyW(ev, dst)
            this.be.jmp(fin0)
            this.be.lbl(bad0)
            this.be.immW(dst, 0)
            this.be.lbl(fin0)
            return dst
        }
        /* 运行时容器（类实现）元素以装箱指针返回，由使用处的静态类型拆箱 */
        var useClass = ct != nil && ct.cls != nil && ct.kind != "string"
        if ct != nil && ct.kind == "map" {
            var boxA = this.allocTemp()
            if idxBoxed {
                /* 键本身就是 16 字节装箱指针（如 map[array[i]]）：直接传地址 */
                boxA = idxRaw
            } else {
                this.boxInto(idx, n.b.ty, this.box0)
                this.be.addrOf(boxA, this.box0)
            }
            if useClass {
                return this.callMethodDirect(coll, ct.cls.name, "get", [boxA])
            }
            this.be.placeArgs([coll, boxA], [false, false])
            this.be.call(this.rt("yi_map_get_box"))
            this.be.endArgs()
            var ptr = this.allocTemp()
            this.be.takeRet(ptr, false)
            this.be.loadFld(ptr, 8, dst)
            return dst
        }
        if ct != nil && ct.kind == "string" {
            this.be.placeArgs([coll, idx], [false, false])
            this.be.call(this.strSym("yi_string_at"))
            this.be.endArgs()
            this.be.takeRet(dst, false)
            return dst
        }
        if useClass {
            if this.isArrayCls(ct) {
                return this.inlineArrGet(coll, idx, ct.elem)
            }
            return this.callMethodDirect(coll, ct.cls.name, "get", [idx])
        }
        this.be.placeArgs([coll, idx], [false, false])
        this.be.call(this.rt("yi_array_get_box"))
        this.be.endArgs()
        var bptr = this.allocTemp()
        this.be.takeRet(bptr, false)
        this.be.loadFld(bptr, 8, dst)
        return dst
    }

    /* 泛型实参替换（仅用于 new/迭代等没有 sema 结果的点） */
    substAt(t: T, recv: T): T {
        if t == nil || recv == nil || recv.cls == nil {
            return t
        }
        if t.kind != "tparam" {
            return t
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
            return t
        }
        var a = recv.args[idx]
        if a == nil || a.kind == "tparam" || a.kind == "gen" {
            return a
        }
        return this.wrapGen(a)
    }

    /* 具体类型 → 装箱元素类型 T<X> */
    wrapGen(t: T): T {
        if t == nil {
            return nil
        }
        if t.kind == "gen" || t.kind == "tparam" {
            return t
        }
        var g = new T("gen", "T")
        g.elem = t
        return g
    }

    /* 运行时容器由 modules/runtime/ 的泛型类（Vector/Map/Set 等）实现：
     * 代码生成不再调用 rt_array_* / rt_map_* / rt_set_* 之类的原语，
     * 而是构造类实例并直接调用其方法。 */
    containerObj(clsName: string): int {
        var kc = this.sema.class_map[clsName]
        var obj = this.allocTemp()
        var desc = this.allocTemp()
        this.be.addrSym(desc, this.sym(this.typeSymOf(clsName)))
        this.be.placeArgs([desc], [false])
        this.be.call(this.rt("yi_new_object"))
        this.be.endArgs()
        this.be.takeRet(obj, false)
        this.emitObjKind(obj, this.objKindOf(clsName))
        this.emitDefaults(kc, obj)
        return obj
    }

    /* 容器/内置类在对象头 flags（+16）里的 kind 标记：运行时 rt_destroy 据此
     * 归还 data 缓冲与元素。用户类返回 Plain（只回收对象块本身）。 */
    objKindOf(clsName: string): int {
        if clsName == "String" {
            /* String 的对象就是字符串：flags 标记为字符串，rt_destroy 归还 data */
            return ObjKind.OkString
        }
        if clsName == "Vector" || clsName == "List" {
            return ObjKind.OkVector
        }
        if clsName == "Map" {
            return ObjKind.OkMap
        }
        if clsName == "Set" {
            return ObjKind.OkSet
        }
        if clsName == "Buffer" {
            return ObjKind.OkBuffer
        }
        if clsName == "Array" {
            return ObjKind.OkArray
        }
        if clsName == "Event" {
            return ObjKind.OkEvent
        }
        return ObjKind.OkPlain
    }

    /* 写对象头 flags（+16）：Plain 不写（rt_new_object 已置 0） */
    emitObjKind(obj: int, kind: int): void {
        if kind == ObjKind.OkPlain {
            return
        }
        var kt = this.allocTemp()
        this.be.immW(kt, kind)
        this.be.storeFld(obj, Off.Flags, kt)
    }

    /* 直接调用容器类方法（不做虚派发），返回 takeRet 槽（void 方法返回 0） */
    callMethodDirect(recv: int, clsName: string, meth: string, args: Vector<int>): int {
        var kc = this.sema.class_map[clsName]
        var m = kc.findMethod(meth)
        var offs: Vector<int> = []
        var fl: Vector<bool> = []
        offs.add(recv)
        fl.add(false)
        for a in args {
            offs.add(a)
            fl.add(false)
        }
        this.be.placeArgs(offs, fl)
        this.be.call(this.sym(this.methodSymbol(kc, meth)))
        this.be.endArgs()
        if m != nil && (m.ret == nil || m.ret.kind == "void") {
            return 0
        }
        var d = this.allocTemp()
        this.be.takeRet(d, false)
        return d
    }

    /* ------------------------------------------------------------ 内置容器内联
     * 运行时 Vector 的布局固定（kind 24 / len 32 / cap 40 / data 48 /
     * esz 56 / etag 64），元素按 esz 紧凑存放（16 表示整箱），且 Vector 没有
     * 子类：静态类型为 Vector 时下标读写与尾部追加都可以直接展开，省掉一次
     * 函数调用。 */

    isArrayK(kc: KClass): bool {
        if !this.selfHosted || kc == nil {
            return false
        }
        return kc.name == "Vector" && kc.kind != "interface"
    }

    isArrayCls(t: T): bool {
        if !this.selfHosted || t == nil || t.cls == nil {
            return false
        }
        if t.kind == "string" || t.kind == "map" || t.kind == "iface" {
            return false
        }
        return this.isArrayK(t.cls)
    }

    /* 字节级元素读（String.charCodeAt / Buffer.getUint8）：
     * 越界取 badv（charCodeAt 是 -1，getUint8 是 0） */
    inlineByteGet(coll: int, idx: int, badv: int): int {
        var bad = this.newLabel()
        var fin = this.newLabel()
        var addr = this.allocTemp()
        this.be.elemAddr(coll, idx, 1, addr, bad)
        var out = this.allocTemp()
        this.be.loadFldN(addr, 0, out, 1, false)
        this.be.jmp(fin)
        this.be.lbl(bad)
        this.be.immW(out, badv)
        this.be.lbl(fin)
        return out
    }

    /* 取元素箱地址（借用语义）：越界返回 rt_nil()（与 Vector.get 语义一致）。
     * 元素按对象头的 esz 存放：
     *   esz == 16（any / 泛型擦除）→ 直接返回缓冲里的箱地址，零拷贝；
     *   esz < 16（基础类型紧凑存放）→ 把该元素还原到当前语句的临时箱再返回。
     * 宽度用运行时的 esz 分派而不是静态宽度：泛型擦除处创建的 Vector 是整箱，
     * 具体类型处创建的是紧凑布局，同一个 Vector 类型两种布局都要能读。 */
    inlineArrGet(coll: int, idx: int, elemT: T): int {
        var bad = this.newLabel()
        var done = this.newLabel()
        var got = this.newLabel()
        var isBox = this.newLabel()
        var c8 = this.newLabel()
        var c4 = this.newLabel()
        var c2 = this.newLabel()
        var out = this.allocTemp()
        var lenS = this.allocTemp()
        this.be.loadFld(coll, Off.Len, lenS)
        this.be.brCmpW("<", idx, this.zero, bad)
        this.be.brCmpW(">=", idx, lenS, bad)
        var esz = this.allocTemp()
        this.be.loadFld(coll, Off.ESz, esz)
        var k16 = this.allocTemp()
        this.be.immW(k16, 16)
        this.be.brCmpW("==", esz, k16, isBox)
        /* 紧凑元素：算地址，再按宽度搬进临时箱（两个连续临时槽 = 16 字节箱） */
        var data = this.allocTemp()
        this.be.loadFld(coll, Off.Data, data)
        var off = this.allocTemp()
        this.be.arithW("*", idx, esz, off)
        var ea = this.allocTemp()
        this.be.arithW("+", data, off, ea)
        this.allocTemp()
        var blo = this.allocTemp()
        var bp = this.allocTemp()
        this.be.addrOf(bp, blo)
        var tag = this.allocTemp()
        this.be.loadFld(coll, Off.ETag, tag)
        this.be.storeFld(bp, 0, tag)
        var v = this.allocTemp()
        var k8 = this.allocTemp()
        this.be.immW(k8, 8)
        var k4 = this.allocTemp()
        this.be.immW(k4, 4)
        var k2 = this.allocTemp()
        this.be.immW(k2, 2)
        this.be.brCmpW("==", esz, k8, c8)
        this.be.brCmpW("==", esz, k4, c4)
        this.be.brCmpW("==", esz, k2, c2)
        /* 兜底按 1 字节读（byte / bool / int8 / uint8） */
        this.be.loadFldN(ea, 0, v, 1, this.memSigned(elemT))
        this.be.storeFld(bp, 8, v)
        this.be.jmp(got)
        this.be.lbl(c2)
        this.be.loadFldN(ea, 0, v, 2, this.memSigned(elemT))
        this.be.storeFld(bp, 8, v)
        this.be.jmp(got)
        this.be.lbl(c4)
        this.be.loadFldN(ea, 0, v, 4, this.memSigned(elemT))
        if elemT != nil && elemT.kind == "float" && elemT.bwidth == 4 {
            /* float32 元素：槽里是双精度位模式，展开后再装进箱 */
            var d = this.allocTemp()
            this.be.placeArgs([v], [false])
            this.be.call(this.sym(this.funcSym("runtime", "f32_to_f64")))
            this.be.endArgs()
            this.be.takeRet(d, true)
            this.be.copyW(d, v)
        }
        this.be.storeFld(bp, 8, v)
        this.be.jmp(got)
        this.be.lbl(c8)
        this.be.loadFld(ea, 0, v)
        this.be.storeFld(bp, 8, v)
        this.be.lbl(got)
        this.be.copyW(bp, out)
        this.be.jmp(done)
        this.be.lbl(isBox)
        /* 整箱存放：边界检查 + 地址计算合成一条后端操作 */
        this.be.elemAddr(coll, idx, 16, out, bad)
        this.be.jmp(done)
        this.be.lbl(bad)
        this.be.call(this.rt("yi_rt_nil"))
        this.be.takeRet(out, false)
        this.be.lbl(done)
        return out
    }

    /* 写元素：越界直接忽略（与 Vector.set 语义一致）；boxPtr 指向 16 字节箱。
     * 与读对称：esz == 16 整箱复制，esz < 16 只写载荷那部分。 */
    inlineArrSet(coll: int, idx: int, boxPtr: int, elemT: T): void {
        var skip = this.newLabel()
        var done = this.newLabel()
        var c16 = this.newLabel()
        var c8 = this.newLabel()
        var c4 = this.newLabel()
        var c2 = this.newLabel()
        var lenS = this.allocTemp()
        this.be.loadFld(coll, Off.Len, lenS)
        this.be.brCmpW("<", idx, this.zero, skip)
        this.be.brCmpW(">=", idx, lenS, skip)
        var esz = this.allocTemp()
        this.be.loadFld(coll, Off.ESz, esz)
        var data = this.allocTemp()
        this.be.loadFld(coll, Off.Data, data)
        var off = this.allocTemp()
        this.be.arithW("*", idx, esz, off)
        var ea = this.allocTemp()
        this.be.arithW("+", data, off, ea)
        var k16 = this.allocTemp()
        this.be.immW(k16, 16)
        this.be.brCmpW("==", esz, k16, c16)
        var v = this.allocTemp()
        this.be.loadFld(boxPtr, 8, v)
        var k8 = this.allocTemp()
        this.be.immW(k8, 8)
        var k4 = this.allocTemp()
        this.be.immW(k4, 4)
        var k2 = this.allocTemp()
        this.be.immW(k2, 2)
        this.be.brCmpW("==", esz, k8, c8)
        this.be.brCmpW("==", esz, k4, c4)
        this.be.brCmpW("==", esz, k2, c2)
        this.be.storeFldN(ea, 0, v, 1)
        this.be.jmp(done)
        this.be.lbl(c2)
        this.be.storeFldN(ea, 0, v, 2)
        this.be.jmp(done)
        this.be.lbl(c4)
        if elemT != nil && elemT.kind == "float" && elemT.bwidth == 4 {
            /* float32 元素：先把双精度压成 32 位位模式再写 */
            var b = this.allocTemp()
            this.be.placeArgs([v], [true])
            this.be.call(this.sym(this.funcSym("runtime", "f64_to_f32")))
            this.be.endArgs()
            this.be.takeRet(b, false)
            this.be.storeFldN(ea, 0, b, 4)
        } else {
            this.be.storeFldN(ea, 0, v, 4)
        }
        this.be.jmp(done)
        this.be.lbl(c8)
        this.be.storeFld(ea, 0, v)
        this.be.jmp(done)
        this.be.lbl(c16)
        var t0 = this.allocTemp()
        var t1 = this.allocTemp()
        this.be.loadFld(boxPtr, 0, t0)
        this.be.loadFld(boxPtr, 8, t1)
        this.be.storeFld(ea, 0, t0)
        this.be.storeFld(ea, 8, t1)
        this.be.lbl(done)
        this.be.lbl(skip)
    }

    /* 取左值地址：&x / &obj.f / &arr[i] / &*p */
    /* 原生数组变量的取址：&arr 给出元素 0 的地址（数组退化），指针才能下标遍历。
     * addr 是"变量槽的地址"，先取出数组对象，再取它的 data 缓冲。 */
    decayArrAddr(addr: int, t: T): int {
        if t != nil && t.kind == "narr" {
            var obj = this.allocTemp()
            this.be.loadFld(addr, 0, obj)
            var dp = this.allocTemp()
            this.be.loadFld(obj, Off.Data, dp)
            return dp
        }
        return addr
    }

    genAddrOf(t: Node): int {
        var a = this.allocTemp()
        if t == nil {
            this.be.immW(a, 0)
            return a
        }
        if t.kind == "ident" && t.sym != nil {
            if t.sym.kind == "global" {
                this.be.addrSym(a, this.sym(this.globSym(t.sym)))
                return this.decayArrAddr(a, t.ty)
            }
            if t.sym.kind == "capture" {
                var base = this.allocTemp()
                this.be.loadFld(this.localOff(1), t.sym.off, base)
                if t.ty != nil && t.ty.kind == "narr" {
                    var cdp = this.allocTemp()
                    this.be.loadFld(base, Off.Data, cdp)
                    return cdp
                }
                return base
            }
            this.be.addrOf(a, this.localOff(t.sym.slot))
            return this.decayArrAddr(a, t.ty)
        }
        if t.kind == "member" && t.sym != nil && t.sym.kind == "field" {
            var base2 = this.genExpr(t.a)
            var offs = this.allocTemp()
            this.be.immW(offs, t.sym.off)
            this.be.arithW("+", base2, offs, a)
            return a
        }
        if t.kind == "deref" {
            return this.genExpr(t.a)
        }
        if t.kind == "index" {
            var coll3 = this.genExpr(t.a)
            var idx3 = this.genExpr(t.b)
            var ct3 = t.a.ty
            /* &p[i]：地址 = p + sizeof(T)*i */
            if ct3 != nil && ct3.kind == "ptr" {
                var pe = this.ptrElemSize(ct3)
                return this.ptrIndexAddr(coll3, idx3, pe)
            }
            var data = this.allocTemp()
            this.be.loadFld(coll3, Off.Data, data)
            var s16 = this.allocTemp()
            if ct3 != nil && (ct3.kind == "narr" || this.isArrayCls(ct3)) {
                /* 原生数组与 Vector 都按对象头里的 ESz 取元素步长 */
                this.be.loadFld(coll3, Off.ESz, s16)
            } else {
                this.be.immW(s16, 16)
            }
            var o16 = this.allocTemp()
            this.be.arithW("*", idx3, s16, o16)
            this.be.arithW("+", data, o16, a)
            return a
        }
        this.be.immW(a, 0)
        return a
    }

    /* 匿名函数：构造闭包对象（[0]=代码地址，[8+8i]=按值捕获的外层变量） */
    genLambda(n: Node): int {
        var s = n.sym
        var ncap = n.kids.length
        var sz = this.allocTemp()
        this.be.immW(sz, 8 + 8 * ncap)
        var env = this.allocTemp()
        this.be.placeArgs([sz], [false])
        this.be.call(this.rt("yi_alloc"))
        this.be.endArgs()
        this.be.takeRet(env, false)
        var code = this.allocTemp()
        if s != nil {
            this.be.addrSym(code, this.sym(this.funcSym(s.pkg, this.realSymName(s))))
        } else {
            this.be.immW(code, 0)
        }
        this.be.storeFld(env, 0, code)
        var i = 0
        for c in n.kids {
            var v = this.genExpr(c.a)
            /* 环境槽是普通分配（不是对象），捕获值交给它持有：先 retain，
             * 否则闭包内对捕获变量赋值时 release 旧值会减掉别人的计数。 */
            var ct: T = nil
            if c.sym != nil {
                ct = c.sym.ty
            }
            if ct == nil && c.a != nil {
                ct = c.a.ty
            }
            if this.isArcTy(ct) {
                this.emitRetain(v)
            }
            this.be.storeFld(env, 8 + i * 8, v)
            i += 1
        }
        return env
    }

    /* 原生数组分配：Array 实例 + data 缓冲（长度 = 容量 = 初值，元素按 esz 紧凑存放） */
    genNewNarr(n: Node): int {
        var t = n.ty
        var obj = this.containerObj("Array")
        /* 无长度信息（new Array<T>()）：先建空数组，由调用方填字段 */
        if (n.tref == nil || !n.tref.hasLen) && n.params.length == 0 {
            return obj
        }
        var lenT = this.allocTemp()
        if n.tref != nil && n.tref.hasLen {
            this.be.immW(lenT, n.tref.count)
        } else if n.params.length > 0 {
            var v = this.genExpr(n.params[0])
            v = this.convert(v, n.params[0].ty, this.sema.t_int)
            this.be.copyW(v, lenT)
        } else {
            this.be.immW(lenT, 0)
        }
        this.be.storeFld(obj, Off.Len, lenT)
        this.be.storeFld(obj, Off.Cap, lenT)
        var eszT = this.allocTemp()
        this.be.immW(eszT, t.esz)
        this.be.storeFld(obj, Off.ESz, eszT)
        var etagT = this.allocTemp()
        this.be.immW(etagT, t.etag)
        this.be.storeFld(obj, Off.ETag, etagT)
        var bytes = this.allocTemp()
        this.be.arithW("*", lenT, eszT, bytes)
        var pad = this.allocTemp()
        this.be.immW(pad, 8)
        var need = this.allocTemp()
        this.be.arithW("+", bytes, pad, need)
        var data = this.allocTemp()
        this.be.placeArgs([need], [false])
        this.be.call(this.rt("yi_rt_alloc"))
        this.be.endArgs()
        this.be.takeRet(data, false)
        var zero = this.allocTemp()
        this.be.immW(zero, 0)
        this.be.placeArgs([data, zero, bytes], [false, false, false])
        this.be.call(this.sym(this.funcSym("runtime", "memset")))
        this.be.endArgs()
        this.be.storeFld(obj, Off.Data, data)
        return obj
    }

    genNew(n: Node): int {
        var cls_name = n.tref.name
        var obj = this.allocTemp()
        /* 原生数组：new T[N] / new T[](n) */
        if n.ty != nil && n.ty.kind == "narr" {
            return this.genNewNarr(n)
        }
        if !this.sema.class_map.has(cls_name) {
            this.be.call(this.rt(this.newBuiltin(cls_name)))
            this.be.endArgs()
            this.be.takeRet(obj, false)
            return obj
        }
        var kc = this.sema.class_map[cls_name]
        var desc = this.allocTemp()
        this.be.addrSym(desc, this.sym(this.typeSym(kc)))
        this.be.placeArgs([desc], [false])
        this.be.call(this.rt("yi_new_object"))
        this.be.endArgs()
        this.be.takeRet(obj, false)
        this.emitObjKind(obj, this.objKindOf(kc.name))
        this.emitDefaults(kc, obj)
        /* Vector 的元素布局按静态元素类型写死（List 仍固定整箱，不写） */
        if kc.name == "Vector" && n.ty != nil && n.ty.kind == "array" {
            this.emitVecMeta(obj, n.ty.elem)
        }
        var initSym = kc.findMethod("init")
        if initSym != nil {
            var offs: Vector<int> = []
            var floats: Vector<bool> = []
            offs.add(obj)
            floats.add(false)
            var ai = 0
            var fsn: Vector<int> = []
            for a in n.params {
                var v = this.genExpr(a)
                if this.ownsResult(a) {
                    fsn.add(v)
                }
                var isF = a.ty != nil && a.ty.kind == "float"
                if ai < initSym.ptypes.length {
                    var want = initSym.ptypes[ai]
                    if want != nil && want.kind == "tparam" && a.ty != nil &&
                       !a.ty.isBoxed() && a.ty.kind != "any" {
                        var ntag = this.allocTemp()
                        var npay = this.allocTemp()
                        this.boxInto(v, a.ty, npay)
                        var naddr = this.allocTemp()
                        this.be.addrOf(naddr, npay)
                        v = naddr
                        isF = false
                    } else {
                        v = this.convert(v, a.ty, this.substAt(want, n.ty))
                    }
                }
                offs.add(v)
                floats.add(isF)
                ai += 1
            }
            this.be.placeArgs(offs, floats)
            this.be.call(this.sym(this.methodSymbol(kc, "init")))
            this.be.endArgs()
            this.be.takeRet(this.allocTemp(), false)
            this.releaseFresh(fsn)
        }
        return obj
    }

    emitDefaults(kc: KClass, obj: int): void {
        if kc.parent != nil {
            this.emitDefaults(kc.parent, obj)
        }
        for f in kc.fields {
            if f.defNode == nil {
                continue
            }
            var mark = this.ntemp
            var v = this.genExpr(f.defNode)
            if f.ty != nil && (f.ty.kind == "tparam" || f.ty.kind == "gen") &&
               f.defNode.ty != nil && !f.defNode.ty.isBoxed() &&
               f.defNode.ty.kind != "any" {
                /* 泛型字段的默认值：装箱后整块复制 */
                var dt = this.allocTemp()
                var dp = this.allocTemp()
                var bxt = this.allocTemp()
                this.boxInto(v, f.defNode.ty, dp)
                this.be.addrOf(bxt, dp)
                var fa = this.allocTemp()
                var fo = this.allocTemp()
                this.be.immW(fo, f.off)
                this.be.arithW("+", obj, fo, fa)
                this.callMethodDirect(fa, "Any", "copyHold", [bxt])
            } else {
                v = this.convert(v, f.defNode.ty, f.ty)
                this.storeAt(obj, f.off, f.ty, v)
            }
            this.ntemp = mark
        }
    }

    newBuiltin(name: string): string {
        if name == "Map" {
            return "yi_map_new"
        }
        if name == "Set" {
            return "yi_set_new"
        }
        if name == "Buffer" {
            return "yi_buffer_new"
        }
        return "yi_array_new"
    }

    genUnary(n: Node): int {
        var v = this.unboxed(this.genExpr(n.a), n.a.ty)
        if n.op == "-" {
            var d = this.allocTemp()
            this.be.copyW(v, d)
            if n.ty != nil && n.ty.kind == "float" {
                this.be.copyD(v, d)
                this.be.negD(d)
            } else {
                this.be.negW(d)
            }
            return d
        }
        if n.op == "!" {
            var db = this.allocTemp()
            var z = this.allocTemp()
            this.be.immW(z, 0)
            this.be.setCmpW("==", v, z, db)
            return db
        }
        if n.op == "~" {
            var dn = this.allocTemp()
            this.be.copyW(v, dn)
            this.be.notW(dn)
            return dn
        }
        return v
    }

    genTernary(n: Node): int {
        var elseL = this.newLabel()
        var endL = this.newLabel()
        var res = this.allocTemp()
        var c = this.unboxed(this.genExpr(n.a), n.a.ty)
        this.be.brZero(c, elseL)
        var m1 = this.ntemp
        var v1 = this.genExpr(n.b)
        this.be.copyW(v1, res)
        this.ntemp = m1
        this.be.jmp(endL)
        this.be.lbl(elseL)
        var m2 = this.ntemp
        var v2 = this.genExpr(n.c)
        this.be.copyW(v2, res)
        this.ntemp = m2
        this.be.lbl(endL)
        return res
    }

    genArith(op: string, aOff: int, aT: T, bOff: int, bT: T): int {
        /* 泛型容器元素（装箱指针）先拆箱再参与运算 */
        if aT != nil && aT.kind == "gen" && aT.elem != nil {
            aOff = this.convert(aOff, aT, aT.elem)
            aT = aT.elem
        }
        if bT != nil && bT.kind == "gen" && bT.elem != nil {
            bOff = this.convert(bOff, bT, bT.elem)
            bT = bT.elem
        }
        var off = this.allocTemp()
        var aIsF = aT != nil && aT.kind == "float"
        var bIsF = bT != nil && bT.kind == "float"
        if aIsF || bIsF {
            var la = this.convert(aOff, aT, this.sema.t_float)
            var lb = this.convert(bOff, bT, this.sema.t_float)
            this.be.arithD(op, la, lb, off)
            return off
        }
        if op == "/" || op == "%" {
            this.be.divW(aOff, bOff, off, op == "%")
            return off
        }
        this.be.arithW(op, aOff, bOff, off)
        return off
    }

    /* 拆出字符串 + 链上的所有操作数（只拆两侧静态类型都是 string 的节点） */
    concatOperands(n: Node, out: Vector<Node>): void {
        if n.kind == "binary" && n.op == "+" && n.a.ty != nil && n.b.ty != nil &&
           n.a.ty.kind == "string" && n.b.ty.kind == "string" {
            this.concatOperands(n.a, out)
            this.concatOperands(n.b, out)
            return
        }
        out.add(n)
    }

    /* 用 Buffer 拼接：new Buffer() → 逐段 writeString → toString() */
    genConcatBuffer(parts: Vector<Node>): int {
        var bf = this.containerObj("Buffer")
        var fresh: Vector<int> = []
        for p in parts {
            var v = this.genExpr(p)
            var sv = this.convert(v, p.ty, this.sema.t_string)
            this.callMethodDirect(bf, "Buffer", "writeString", [sv])
            if this.ownsResult(p) {
                fresh.add(sv)
            }
        }
        var out = this.callMethodDirect(bf, "Buffer", "toString", [])
        this.releaseFresh(fresh)
        return out
    }

    genBinary(n: Node): int {
        var op = n.op
        if op == "&&" || op == "||" {
            return this.genLogic(n)
        }
        var lt = n.a.ty
        var rt = n.b.ty
        /* 泛型容器取出的元素是装箱指针：先按静态类型拆箱 */
        if lt != nil && lt.kind == "gen" && lt.elem != nil {
            lt = lt.elem
        }
        if rt != nil && rt.kind == "gen" && rt.elem != nil {
            rt = rt.elem
        }
        if op == "+" && ((lt != nil && lt.kind == "string") || (rt != nil && rt.kind == "string")) {
            /* 多段拼接（a + b + c …）：用 Buffer 顺序追加，避免反复分配中间字符串 */
            var parts: Vector<Node> = []
            this.concatOperands(n, parts)
            if parts.length > 2 {
                return this.genConcatBuffer(parts)
            }
            var a1 = this.genExpr(n.a)
            var la = this.convert(a1, n.a.ty, this.sema.t_string)
            var b1 = this.genExpr(n.b)
            var lb = this.convert(b1, n.b.ty, this.sema.t_string)
            var dst = this.allocTemp()
            this.be.placeArgs([la, lb], [false, false])
            this.be.call(this.strSym("yi_string_concat"))
            this.be.endArgs()
            this.be.takeRet(dst, false)
            /* 两个操作数若是新建的临时字符串，拼接后归还（否则每次 "a"+b 漏两份） */
            var fs3: Vector<int> = []
            if this.ownsResult(n.a) {
                fs3.add(la)
            }
            if this.ownsResult(n.b) {
                fs3.add(lb)
            }
            this.releaseFresh(fs3)
            return dst
        }
        /* 原生数组拼接：a + b → Array.concat（返回新数组，原数组不变） */
        if op == "+" && lt != nil && rt != nil && lt.kind == "narr" && rt.kind == "narr" {
            var an = this.genExpr(n.a)
            var bn = this.genExpr(n.b)
            return this.callMethodDirect(an, "Array", "concat", [bn])
        }
        var a = this.genExpr(n.a)
        if n.a.ty != nil && n.a.ty.kind == "gen" && lt != nil {
            a = this.convert(a, n.a.ty, lt)
        }
        var b = this.genExpr(n.b)
        if n.b.ty != nil && n.b.ty.kind == "gen" && rt != nil {
            b = this.convert(b, n.b.ty, rt)
        }
        /* 指针算术：p ± n / n + p 按元素宽度步进（结果仍是 Ptr<T>） */
        if op == "+" || op == "-" {
            if lt != nil && lt.kind == "ptr" {
                var stp = this.allocTemp()
                this.be.immW(stp, this.ptrElemSize(lt))
                var sco = this.allocTemp()
                this.be.arithW("*", b, stp, sco)
                return this.genArith(op, a, this.sema.t_int, sco, this.sema.t_int)
            }
            if op == "+" && rt != nil && rt.kind == "ptr" {
                var stp2 = this.allocTemp()
                this.be.immW(stp2, this.ptrElemSize(rt))
                var sco2 = this.allocTemp()
                this.be.arithW("*", a, stp2, sco2)
                return this.genArith(op, sco2, this.sema.t_int, b, this.sema.t_int)
            }
        }
        if op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "&" ||
           op == "|" || op == "^" || op == "<<" || op == ">>" {
            return this.genArith(op, a, lt, b, rt)
        }
        var dst2 = this.allocTemp()
        var lIsS = lt != nil && lt.kind == "string"
        var rIsS = rt != nil && rt.kind == "string"
        if op == "==" || op == "!=" {
            if lIsS && rIsS {
                this.be.placeArgs([a, b], [false, false])
                this.be.call(this.strSym("yi_string_eq"))
                this.be.endArgs()
                this.be.takeRet(dst2, false)
                if op == "!=" {
                    var one = this.allocTemp()
                    this.be.immW(one, 1)
                    this.be.arithW("^", dst2, one, dst2)
                }
                return dst2
            }
            var aF = (lt != nil && lt.kind == "float") || (rt != nil && rt.kind == "float")
            if aF {
                var fa = this.convert(a, lt, this.sema.t_float)
                var fb = this.convert(b, rt, this.sema.t_float)
                this.be.setCmpD(op, fa, fb, dst2)
                return dst2
            }
            this.be.setCmpW(op, a, b, dst2)
            return dst2
        }
        /* 字符串的大小比较按内容（String.compareTo） */
        if lIsS && rIsS {
            var cr = this.allocTemp()
            this.be.placeArgs([a, b], [false, false])
            this.be.call(this.strSym("yi_string_cmp"))
            this.be.endArgs()
            this.be.takeRet(cr, false)
            var zc = this.allocTemp()
            this.be.immW(zc, 0)
            this.be.setCmpW(op, cr, zc, dst2)
            return dst2
        }
        var isF2 = (lt != nil && lt.kind == "float") || (rt != nil && rt.kind == "float")
        if isF2 {
            var fa2 = this.convert(a, lt, this.sema.t_float)
            var fb2 = this.convert(b, rt, this.sema.t_float)
            this.be.setCmpD(op, fa2, fb2, dst2)
            return dst2
        }
        this.be.setCmpW(op, a, b, dst2)
        return dst2
    }

    genLogic(n: Node): int {
        var endL = this.newLabel()
        var shortL = this.newLabel()
        var off = this.allocTemp()
        var a = this.unboxed(this.genExpr(n.a), n.a.ty)
        if n.op == "&&" {
            this.be.brZero(a, shortL)
        } else {
            this.be.brNonZero(a, shortL)
        }
        var m = this.ntemp
        var b = this.unboxed(this.genExpr(n.b), n.b.ty)
        var z = this.allocTemp()
        this.be.immW(z, 0)
        this.be.setCmpW("!=", b, z, off)
        this.ntemp = m
        this.be.jmp(endL)
        this.be.lbl(shortL)
        if n.op == "&&" {
            this.be.immW(off, 0)
        } else {
            this.be.immW(off, 1)
        }
        this.be.lbl(endL)
        return off
    }

    genIncDec(target: Node, inc: bool, pre: bool): int {
        var off = this.allocTemp()
        if target.kind == "ident" && target.sym != nil {
            var loff = this.localOff(target.sym.slot)
            this.be.copyW(loff, off)
            var one = this.allocTemp()
            this.be.immW(one, 1)
            if inc {
                this.be.arithW("+", loff, one, loff)
            } else {
                this.be.arithW("-", loff, one, loff)
            }
            if pre {
                this.be.copyW(loff, off)
            }
            return off
        }
        return off
    }

    /* 原生数组字面量：Array 实例 + 按 esz 紧凑写入各元素 */
    genNarrLit(n: Node): int {
        var cnt = n.kids.length
        var arr = this.containerObj("Array")
        var lenT = this.allocTemp()
        this.be.immW(lenT, cnt)
        this.be.storeFld(arr, Off.Len, lenT)
        this.be.storeFld(arr, Off.Cap, lenT)
        var eszT = this.allocTemp()
        this.be.immW(eszT, n.ty.esz)
        this.be.storeFld(arr, Off.ESz, eszT)
        var etagT = this.allocTemp()
        this.be.immW(etagT, n.ty.etag)
        this.be.storeFld(arr, Off.ETag, etagT)
        var bytes = this.allocTemp()
        this.be.arithW("*", lenT, eszT, bytes)
        var pad = this.allocTemp()
        this.be.immW(pad, 8)
        var need = this.allocTemp()
        this.be.arithW("+", bytes, pad, need)
        var data = this.allocTemp()
        this.be.placeArgs([need], [false])
        this.be.call(this.rt("yi_rt_alloc"))
        this.be.endArgs()
        this.be.takeRet(data, false)
        var zero = this.allocTemp()
        this.be.immW(zero, 0)
        this.be.placeArgs([data, zero, bytes], [false, false, false])
        this.be.call(this.sym(this.funcSym("runtime", "memset")))
        this.be.endArgs()
        this.be.storeFld(arr, Off.Data, data)
        var elemT = n.ty.elem
        var i = 0
        for e in n.kids {
            var v = this.genExpr(e)
            v = this.convert(v, e.ty, elemT)
            var idx = this.allocTemp()
            this.be.immW(idx, i)
            var off = this.allocTemp()
            this.be.arithW("*", idx, eszT, off)
            var addr = this.allocTemp()
            this.be.arithW("+", data, off, addr)
            this.storeAt(addr, 0, elemT, v)
            /* 引用元素：数组持有引用，写入时 retain（新建值用完归还临时计数），
             * 否则数组元素会被当成借用值，局部释放时提前回收 data。 */
            if this.isArcTy(elemT) {
                this.emitRetain(v)
                if this.ownsResult(e) {
                    this.relTemp(v)
                }
            }
            i += 1
        }
        return arr
    }

    genArrayLit(n: Node): int {
        /* 原生数组字面量（上下文类型是 T[]）：构造定长 Array<T> 并逐元素写入 */
        if n.ty != nil && n.ty.kind == "narr" {
            return this.genNarrLit(n)
        }
        var useClass = this.sema.class_map.has("Vector")
        var elemT: T = nil
        if n.ty != nil {
            elemT = n.ty.elem
        }
        var arr: int = 0
        if useClass {
            arr = this.containerObj("Vector")
            /* 元素布局按静态元素类型写死：基础类型紧凑存放，any/泛型整箱 */
            this.emitVecMeta(arr, elemT)
        } else {
            arr = this.allocTemp()
            this.be.call(this.rt("yi_array_new"))
            this.be.endArgs()
            this.be.takeRet(arr, false)
        }
        var ba = this.allocTemp()
        var baSet = false
        var fs: Vector<int> = []
        for e in n.kids {
            var v = this.genExpr(e)
            var vt = e.ty
            /* 元素类型是 any 时保留元素自身的静态类型装箱：float/bool 才能拿到
             * 正确的装箱标签（否则会按 setAuto 猜测成整数/引用）。 */
            if elemT != nil && elemT.kind != "any" {
                v = this.convert(v, vt, elemT)
                vt = elemT
            }
            this.boxInto(v, vt, this.box1)
            if !baSet {
                this.be.addrOf(ba, this.box1)
                baSet = true
            }
            if useClass {
                this.callMethodDirect(arr, "Vector", "add", [ba])
            } else {
                this.be.placeArgs([arr, ba], [false, false])
                this.be.call(this.rt("yi_array_add"))
                this.be.endArgs()
            }
            /* 元素是新建值：容器已经复制并 retain 过，临时量归还 */
            if this.ownsResult(e) {
                fs.add(v)
            }
        }
        this.releaseFresh(fs)
        return arr
    }

    genMapLit(n: Node): int {
        var useClass = this.sema.class_map.has("Map")
        var m: int = 0
        if useClass {
            m = this.containerObj("Map")
        } else {
            m = this.allocTemp()
            this.be.call(this.rt("yi_map_new"))
            this.be.endArgs()
            this.be.takeRet(m, false)
        }
        var ka = this.allocTemp()
        var va = this.allocTemp()
        var kaSet = false
        var fsk: Vector<int> = []
        var fsv: Vector<int> = []
        for kv in n.kids {
            var k = this.genExpr(kv.a)
            var v = this.genExpr(kv.b)
            this.boxInto(k, kv.a.ty, this.box0)
            this.boxInto(v, kv.b.ty, this.box1)
            if !kaSet {
                this.be.addrOf(ka, this.box0)
                this.be.addrOf(va, this.box1)
                kaSet = true
            }
            if useClass {
                this.callMethodDirect(m, "Map", "set", [ka, va])
            } else {
                this.be.placeArgs([m, ka, va], [false, false, false])
                this.be.call(this.rt("yi_map_set"))
                this.be.endArgs()
            }
            if this.ownsResult(kv.a) {
                fsk.add(k)
            }
            if this.ownsResult(kv.b) {
                fsv.add(v)
            }
        }
        this.releaseFresh(fsk)
        this.releaseFresh(fsv)
        return m
    }

    /* ------------------------------------------------------------ 符号命名
     * 规则（pkg 为 modules/<目录名>，runtime 与工程自身代码为空）：
     *   函数  _YI_F_<pkg>_<name>        方法  _YI_M_<pkg>_<cls>_<name>
     *   类型  _YI_T_<pkg>_<cls>         虚表  _YI_VT_<pkg>_<cls>
     *   接口  _YI_IF_<pkg>_<cls>        接口表 _YI_ITAB_<pkg>_<cls>_<pkg>_<iface>
     *   全局  _YI_G_<pkg>_<name>
     * pkg 为空时保持无前缀形式，runtime 与编译器自身符号不变。 */

    pkgPrefix(pkg: string): string {
        /* runtime 包（运行时自身实现）不加前缀：符号保持 _YI_F_rt_xxx 形式 */
        if pkg.length == 0 || pkg == "runtime" {
            return ""
        }
        return pkg + "_"
    }

    funcSym(pkg: string, name: string): string {
        return "_YI_F_" + this.pkgPrefix(pkg) + name
    }

    /* 符号实际名字：重载函数/方法用 cname（名字 + 形参类型编码） */
    realSymName(s: Sym): string {
        if s == nil {
            return ""
        }
        if s.cname.length > 0 {
            return s.cname
        }
        return s.name
    }

    typeSym(kc: KClass): string {
        return "_YI_T_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    /* 按类名取类型描述符符号（类型名不含包时按工程全局类查找） */
    typeSymOf(name: string): string {
        var kc = this.sema.class_map[name]
        if kc != nil {
            return this.typeSym(kc)
        }
        return "_YI_T_" + name
    }

    vtSym(kc: KClass): string {
        return "_YI_VT_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    ifSym(kc: KClass): string {
        return "_YI_IF_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    itabSym(kc: KClass, iface: KClass): string {
        return "_YI_ITAB_" + this.pkgPrefix(kc.pkg) + kc.name + "_" +
               this.pkgPrefix(iface.pkg) + iface.name
    }

    clsNameLabel(kc: KClass): string {
        return ".Lclsnm_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    /* 字段回收表符号：对象销毁时运行时按表释放持有引用的字段 */
    fldRelSym(kc: KClass): string {
        return "_YI_FT_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    /* 该类（含祖先链）上所有"持有引用"的字段偏移。
     * 泛型擦除字段（tparam / gen）存的是 16 字节箱，不能按指针释放，必须排除；
     * 其余按 isArcTy 判断，与字段赋值时的 retain 一一对应。 */
    fieldRelOffsets(kc: KClass): Vector<int> {
        var res: Vector<int> = []
        var k: KClass = kc
        while k != nil {
            for f in k.fields {
                if f.ty == nil {
                    continue
                }
                var fk = f.ty.kind
                if fk == "tparam" || fk == "gen" {
                    continue
                }
                if this.isArcTy(f.ty) {
                    res.add(f.off)
                }
            }
            k = k.parent
        }
        return res
    }

    /* @meta 元数据符号 / 字段表符号（反射已移除，符号名保留给类型描述符占位） */
    metaSym(kc: KClass): string {
        return "_YI_META_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    metaFldsSym(kc: KClass): string {
        return "_YI_METAF_" + this.pkgPrefix(kc.pkg) + kc.name
    }

    globSym(s: Sym): string {
        return "_YI_G_" + this.pkgPrefix(s.pkg) + s.name
    }

    /* 全局变量声明节点（sema 尚未回填 Sym 时使用） */
    globSymOf(n: Node): string {
        return "_YI_G_" + this.pkgPrefix(n.pkg) + n.name
    }

    methodSymbol(kc: KClass, name: string): string {
        if name == "init" {
            return "_YI_M_" + this.pkgPrefix(kc.pkg) + kc.name + "_init"
        }
        return "_YI_M_" + this.pkgPrefix(kc.pkg) + kc.name + "_" + name
    }

    /* ------------------------------------------------------------ 调用 */

    genCall(n: Node): int {
        var sym = n.sym
        if sym == nil {
            return this.zero
        }
        var callee = n.a
        if sym.kind == "builtin" {
            return this.genBuiltinCall(n, sym)
        }
        if sym.kind == "func" {
            var offs: Vector<int> = []
            var floats: Vector<bool> = []
            var fs: Vector<int> = []
            var fi = 0
            for a in n.params {
                var v = this.genExpr(a)
                if this.ownsResult(a) {
                    fs.add(v)
                }
                var wantF: T = nil
                if fi < n.ptys.length {
                    wantF = n.ptys[fi]
                }
                if wantF != nil && wantF.isBoxed() && a.ty != nil && !a.ty.isBoxed() &&
                   a.ty.kind != "any" {
                    /* 泛型函数的形参是类型参数：装箱后传地址 */
                    var bpayF = this.allocTemp()
                    this.boxInto(v, a.ty, bpayF)
                    var baddrF = this.allocTemp()
                    this.be.addrOf(baddrF, bpayF)
                    offs.add(baddrF)
                    floats.add(false)
                } else {
                    v = this.unboxed(v, a.ty)
                    offs.add(v)
                    floats.add(a.ty != nil && a.ty.kind == "float")
                }
                fi += 1
            }
            this.be.placeArgs(offs, floats)
            this.be.call(this.sym(this.funcSym(sym.pkg, this.realSymName(sym))))
            this.be.endArgs()
            var dst = this.allocTemp()
            this.be.takeRet(dst, sym.ret != nil && sym.ret.kind == "float")
            this.releaseFresh(fs)
            return dst
        }
        if sym.kind == "extern" {
            /* C ABI 外部函数：按声明名直接调用（链接器生成导入形参） */
            var eoffs: Vector<int> = []
            var efloats: Vector<bool> = []
            for a in n.params {
                var ev = this.genExpr(a)
                eoffs.add(ev)
                efloats.add(a.ty != nil && a.ty.kind == "float")
            }
            this.be.placeArgsC(eoffs, efloats)
            this.be.call(this.rt(sym.cname))
            this.be.endArgs()
            var edst = this.allocTemp()
            this.be.takeRet(edst, sym.ret != nil && sym.ret.kind == "float")
            return edst
        }
        if callee.kind != "member" && (sym.kind == "var" || sym.kind == "capture" ||
                                       sym.kind == "param" || sym.kind == "local") &&
           sym.ty != nil && sym.ty.kind == "fn" {
            /* 调用闭包值：env[0] 是代码地址，env 本身作为第 0 个实参传入 */
            var env = this.genExpr(callee)
            var cptr = this.allocTemp()
            this.be.loadFld(env, 0, cptr)
            var co: Vector<int> = []
            var cf: Vector<bool> = []
            co.add(env)
            cf.add(false)
            for a in n.params {
                var av = this.genExpr(a)
                av = this.unboxed(av, a.ty)
                co.add(av)
                cf.add(a.ty != nil && a.ty.kind == "float")
            }
            this.be.placeArgs(co, cf)
            this.be.callPtr(cptr)
            this.be.endArgs()
            var cd = this.allocTemp()
            var crt: T = nil
            if sym.ty != nil {
                crt = sym.ty.elem
            }
            this.be.takeRet(cd, crt != nil && crt.kind == "float")
            return cd
        }
        if callee.kind != "member" {
            /* super(...)：构造父类部分，隐含 this 作为第 0 个实参 */
            if sym != nil && sym.kind == "init" {
                var so: Vector<int> = []
                var sf: Vector<bool> = []
                so.add(this.localOff(1))
                sf.add(false)
                for a2 in n.params {
                    var v2 = this.genExpr(a2)
                    v2 = this.unboxed(v2, a2.ty)
                    so.add(v2)
                    sf.add(a2.ty != nil && a2.ty.kind == "float")
                }
                var owner2 = sym.owner
                if owner2 == nil {
                    owner2 = this.cur_cls
                }
                this.be.placeArgs(so, sf)
                this.be.call(this.sym(this.methodSymbol(owner2, "init")))
                this.be.endArgs()
            }
            return this.zero
        }
        /* 静态方法没有接收者：callee.a 只是类名/接收者表达式，不求值
         * （基础类型的绑定方法把接收者放进了实参列表，这里再求值会重复一次） */
        var recv = this.zero
        var recvT = callee.a.ty
        if sym == nil || !sym.is_static {
            recv = this.genExpr(callee.a)
        }
        if recvT != nil && recvT.kind == "gen" && recvT.elem != nil {
            recv = this.convert(recv, recvT, recvT.elem)
            recvT = recvT.elem
        }
        /* 热点：Buffer.getUint8 内联成"边界检查 + 字节加载"
         * （对象头 len@32 / data@48，元素 1 字节；越界读 0）
         * 注：setUint8 的内联同样写过，但会让自举出来的编译器在链接阶段崩溃
         * （字节写的 base/index 寄存器分配互相挤占），暂不启用，先保留调用。 */
        if sym.kind == "method" && sym.owner != nil && sym.owner.name == "Buffer" &&
           recvT != nil && recvT.cls != nil && recvT.cls.name == "Buffer" {
            if sym.name == "getUint8" && n.params.length == 1 && n.params[0].ty != nil &&
               n.params[0].ty.isInt() {
                var gidx = this.genExpr(n.params[0])
                return this.inlineByteGet(recv, gidx, 0)
            }
        }
        /* 热点：String.charCodeAt 内联成"边界检查 + 字节加载"（越界 -1）。
         * 字符串方法实体在 modules/runtime/string.y，这里保留内联快路径。 */
        if sym.kind == "method" && sym.owner != nil && sym.owner.name == "String" &&
           recvT != nil && recvT.kind == "string" {
            if sym.name == "charCodeAt" && n.params.length == 1 && n.params[0].ty != nil &&
               n.params[0].ty.isInt() {
                var scidx = this.genExpr(n.params[0])
                return this.inlineByteGet(recv, scidx, -1)
            }
        }
        /* 注：Vector.add 的内联曾在 genCall 侧尝试，但运行时代码把裸指针当泛型值传，
         * 内联装箱语义与调用点约定难以统一，改为在 modules/runtime/vector.y 里直接消除
         * 内部 rt_box_copy 调用（见 Vector.add）。 */
        var offs2: Vector<int> = []
        var floats2: Vector<bool> = []
        var fs2: Vector<int> = []
        /* 类名静态调用（String.fromCString 等）：没有接收者实参 */
        var isStaticCall = sym != nil && sym.is_static
        if !isStaticCall &&
           (callee.kind != "member" || callee.a.ty == nil || callee.a.ty.kind != "module") {
            offs2.add(recv)
            floats2.add(false)
        }
        var ai = 0
        for a in n.params {
            var v = this.genExpr(a)
            if this.ownsResult(a) {
                fs2.add(v)
            }
            /* 形参是类型参数时必须传装箱指针；否则按实参替换后的类型转换 */
            var want: T = nil
            if ai < sym.ptypes.length {
                want = sym.ptypes[ai]
            }
            if want == nil || want.kind != "tparam" {
                if ai < n.ptys.length && n.ptys[ai] != nil {
                    want = n.ptys[ai]
                }
            }
            var isF = a.ty != nil && a.ty.kind == "float"
            if want != nil && want.kind == "tparam" && !this.cur_rt && a.ty != nil &&
               !a.ty.isBoxed() && a.ty.kind != "any" {
                /* 形参是类型参数：把具体值装箱后传地址（被调方复制进字段/元素） */
                var btag = this.allocTemp()
                var bpay = this.allocTemp()
                this.boxInto(v, a.ty, bpay)
                var baddr = this.allocTemp()
                this.be.addrOf(baddr, bpay)
                v = baddr
                isF = false
            } else if want != nil {
                v = this.convert(v, a.ty, want)
            }
            offs2.add(v)
            floats2.add(isF)
            ai += 1
        }
        if sym.kind == "init" || sym.is_static {
            var owner = sym.owner
            if owner == nil {
                owner = this.cur_cls
            }
            this.be.placeArgs(offs2, floats2)
            this.be.call(this.sym(this.methodSymbol(owner, this.realSymName(sym))))
            this.be.endArgs()
            var d1 = this.allocTemp()
            this.be.takeRet(d1, sym.ret != nil && sym.ret.kind == "float")
            this.releaseFresh(fs2)
            return d1
        }
        if n.flag && this.cur_cls != nil && this.cur_cls.parent != nil {
            this.be.placeArgs(offs2, floats2)
            this.be.call(this.sym(this.methodSymbol(this.cur_cls.parent, this.realSymName(sym))))
            this.be.endArgs()
            var d2 = this.allocTemp()
            this.be.takeRet(d2, sym.ret != nil && sym.ret.kind == "float")
            this.releaseFresh(fs2)
            return d2
        }
        if recvT != nil && recvT.kind == "tparam" && sym.owner != nil &&
           sym.owner.kind == "interface" {
            /* where T: I 约束下的调用：tparam 值是装箱指针，先取对象再按接口派发 */
            var iface2 = sym.owner
            var obj2 = this.allocTemp()
            this.be.loadFld(recv, 8, obj2)
            var slot2 = 0
            var i2 = 0
            while i2 < iface2.methods.length {
                if iface2.methods[i2].name == sym.name {
                    slot2 = i2
                    break
                }
                i2 += 1
            }
            var iid2 = this.allocTemp()
            this.be.immW(iid2, iface2.iface_id)
            this.be.placeArgs([obj2, iid2], [false, false])
            this.be.call(this.rt("yi_itab"))
            this.be.endArgs()
            var tab2 = this.allocTemp()
            this.be.takeRet(tab2, false)
            offs2[0] = obj2
            this.be.placeArgs(offs2, floats2)
            this.be.callSlotOfTab(tab2, slot2)
            this.be.endArgs()
            var d5 = this.allocTemp()
            this.be.takeRet(d5, sym.ret != nil && sym.ret.kind == "float")
            this.releaseFresh(fs2)
            return d5
        }
        if recvT != nil && recvT.kind == "iface" && recvT.cls != nil {
            var iface = recvT.cls
            var slot = 0
            var i = 0
            while i < iface.methods.length {
                if iface.methods[i].name == sym.name {
                    slot = i
                    break
                }
                i += 1
            }
            /* 先查接口表，再重载实参并间接调用 */
            var iid = this.allocTemp()
            this.be.immW(iid, iface.iface_id)
            this.be.placeArgs([recv, iid], [false, false])
            this.be.call(this.rt("yi_itab"))
            this.be.endArgs()
            var tab = this.allocTemp()
            this.be.takeRet(tab, false)
            this.be.placeArgs(offs2, floats2)
            this.be.callSlotOfTab(tab, slot)
            this.be.endArgs()
            var d3 = this.allocTemp()
            this.be.takeRet(d3, sym.ret != nil && sym.ret.kind == "float")
            this.releaseFresh(fs2)
            return d3
        }
        this.be.placeArgs(offs2, floats2)
        this.be.vcallSlot(sym.vt_slot)
        this.be.endArgs()
        var d4 = this.allocTemp()
        this.be.takeRet(d4, sym.ret != nil && sym.ret.kind == "float")
        this.releaseFresh(fs2)
        return d4
    }

    genBuiltinCall(n: Node, sym: Sym): int {
        var callee = n.a
        var cname = sym.cname
        /* 热点：String.charCodeAt 内联成"边界检查 + 字节加载"（越界 -1） */
        if cname == "yi_string_char_code_at" && n.params.length == 1 && callee.kind == "member" &&
           callee.a.ty != nil && callee.a.ty.kind == "string" &&
           n.params[0].ty != nil && n.params[0].ty.isInt() {
            var ccv = this.genExpr(callee.a)
            var cci = this.genExpr(n.params[0])
            return this.inlineByteGet(ccv, cci, -1)
        }
        /* 裸内存读写已改为语言级指针语法（`*p` / `&x`），不再有内建访存原语 */
        if cname == "yi_mem_asstr" {
            var asv = this.genExpr(n.params[0])
            var asd = this.allocTemp()
            this.be.copyW(asv, asd)
            return asd
        }
        if cname == "yi_addr_of" {
            var af = this.allocTemp()
            var fs3 = n.params[0].sym
            this.be.addrSym(af, this.sym(this.funcSym(fs3.pkg, this.realSymName(fs3))))
            return af
        }
        if cname == "yi_closure_call" {
            var cenv = this.genExpr(n.params[0])
            var cfn = this.allocTemp()
            this.be.loadFld(cenv, 0, cfn)
            this.be.placeArgs([cenv], [false])
            this.be.callPtr(cfn)
            this.be.endArgs()
            var ccr = this.allocTemp()
            this.be.takeRet(ccr, false)
            return ccr
        }
        if cname == "yi_call_ptr" {
            /* 按函数地址间接调用（无参）：线程入口桩用 */
            var fp2 = this.genExpr(n.params[0])
            this.be.callPtr(fp2)
            var dptr = this.allocTemp()
            this.be.takeRet(dptr, false)
            return dptr
        }
        if cname == "yi_call_ptr1" {
            /* 带一个整型实参的间接调用（任务入口 / 线程体） */
            var faddr = this.genExpr(n.params[0])
            var av1 = this.genExpr(n.params[1])
            var fsv = this.allocTemp()
            this.be.copyW(faddr, fsv)
            this.be.placeArgs([av1], [false])
            this.be.callPtr(fsv)
            this.be.endArgs()
            var r1 = this.allocTemp()
            this.be.takeRet(r1, false)
            return r1
        }
        if cname == "yi_sys_call" {
            /* 系统调用原语：rt_sys_call(号, a1..a6) → 直接编码 syscall/int 0x80/svc/ecall */
            var so: Vector<int> = []
            var si = 0
            while si < n.params.length {
                so.add(this.genExpr(n.params[si]))
                si += 1
            }
            this.be.syscall(so)
            var sd = this.allocTemp()
            this.be.takeRet(sd, false)
            return sd
        }
        if cname == "yi_print" {
            if this.selfHosted {
                /* 语言层 print(...) → 运行时变参 println：变参只接受 string，
                 * 实参在调用点先转成字符串，再打包成 Vector<string> 传入。 */
                var vt = this.sema.makeContainer("array", "Vector", this.sema.t_string, nil)
                var packed = new Node("arraylit", n.line, n.col)
                packed.ty = vt
                for a in n.params {
                    packed.kids.add(a)
                }
                var pv = this.genExpr(packed)
                this.be.placeArgs([pv], [false])
                this.be.call(this.sym("_YI_F_println"))
                this.be.endArgs()
                if this.ownsResult(packed) {
                    this.releaseFresh([pv])
                }
                return this.zero
            }
            var i = 0
            while i < n.params.length {
                var a = n.params[i]
                var v = this.genExpr(a)
                if i > 0 {
                    var sp = this.allocTemp()
                    this.be.addrSym(sp, this.strLabel(" "))
                    this.be.placeArgs([sp], [false])
                    this.be.call(this.strSym("yi_string_new_static"))
                    this.be.endArgs()
                    var sv = this.allocTemp()
                    this.be.takeRet(sv, false)
                    this.be.placeArgs([sv], [false])
                    this.be.call(this.rt("yi_print_str"))
                    this.be.endArgs()
                }
                this.boxInto(v, a.ty, this.box0)
                var bp = this.allocTemp()
                this.be.addrOf(bp, this.box0)
                this.be.placeArgs([bp], [false])
                this.be.call(this.rt("yi_print_value"))
                this.be.endArgs()
                i += 1
            }
            this.be.call(this.rt("yi_print_nl"))
            this.be.endArgs()
            return this.zero
        }
        var offs: Vector<int> = []
        var floats: Vector<bool> = []
        var tys: Vector<T> = []
        /* 静态构造 Vector.from / Set.from 没有接收者实参 */
        if callee.kind == "member" && callee.a.ty != nil && callee.a.ty.kind != "module" {
            offs.add(this.unboxed(this.genExpr(callee.a), callee.a.ty))
            floats.add(false)
            tys.add(callee.a.ty)
        }
        for a in n.params {
            var v = this.unboxed(this.genExpr(a), a.ty)
            offs.add(v)
            floats.add(a.ty != nil && a.ty.kind == "float")
            tys.add(a.ty)
        }
        return this.callBuiltin(cname, offs, floats, tys, sym.ret)
    }

    /* 内建调用：按 C 函数签名把需要 yi_value* 的实参装箱 */
    callBuiltin(cname: string, offs: Vector<int>, floats: Vector<bool>, tys: Vector<T>, ret: T): int {
        var wantsBox = cname == "yi_array_add" || cname == "yi_array_set" ||
                       cname == "yi_array_insert" || cname == "yi_array_contains" ||
                       cname == "yi_array_index_of" || cname == "yi_map_get_box" ||
                       cname == "yi_map_set" || cname == "yi_map_has" ||
                       cname == "yi_map_delete" || cname == "yi_set_add" ||
                       cname == "yi_set_remove" || cname == "yi_set_has" ||
                       cname == "yi_array_from" || cname == "yi_set_from"
        var args: Vector<int> = []
        var fl: Vector<bool> = []
        var i = 0
        while i < offs.length {
            if wantsBox && i == offs.length - 1 && cname != "yi_map_set" {
                this.boxInto(offs[i], this.tAt(tys, i), this.box1)
                var ba = this.allocTemp()
                this.be.addrOf(ba, this.box1)
                args.add(ba)
                fl.add(false)
            } else if cname == "yi_map_set" && i == offs.length - 2 {
                this.boxInto(offs[i], this.tAt(tys, i), this.box0)
                var ka = this.allocTemp()
                this.be.addrOf(ka, this.box0)
                args.add(ka)
                fl.add(false)
            } else if cname == "yi_map_set" && i == offs.length - 1 {
                this.boxInto(offs[i], this.tAt(tys, i), this.box1)
                var va = this.allocTemp()
                this.be.addrOf(va, this.box1)
                args.add(va)
                fl.add(false)
            } else {
                args.add(offs[i])
                /* 浮点实参按调用约定放进 XMM（此前一律按整数传，
                 * 只是依赖上一条指令残留的 XMM 值才"碰巧正确"）。 */
                fl.add(floats[i])
            }
            i += 1
        }
        this.be.placeArgs(args, fl)
        this.be.call(this.rt(cname))
        this.be.endArgs()
        var dst = this.allocTemp()
        this.be.takeRet(dst, ret != nil && ret.kind == "float")
        return dst
    }

    /* ------------------------------------------------------------ 数据段 */

    /* 类里（含基类链）是否有引用类型字段 */
    hasArcFields(kc: KClass): bool {
        var c = kc
        while c != nil {
            for f in c.fields {
                if !f.is_static && f.ty != nil && this.isArcTy(f.ty) {
                    return true
                }
            }
            c = c.parent
        }
        return false
    }

    genData(): void {
        this.emit("")
        this.be.sRo()
        this.be.alignTo(3)
        this.be.emitDbl(".Lnegzero", "-0.0")
        var i = 0
        while i < this.strs.length {
            this.be.emitStr(".Lstr" + (string)i, this.escape(this.strs[i]))
            i += 1
        }
        i = 0
        while i < this.floats.length {
            this.be.emitDbl(".Lflt" + (string)i, this.floats[i])
            i += 1
        }

        /* 字符串字面量的静态对象：rc = 0 表示常量对象（rt_retain/release 直接忽略），
         * 字段布局与 String 类一致（desc, rc, flags, kind, len, cap, data, aux, aux2）。 */
        if this.strs.length > 0 {
            this.be.sData()
            this.be.alignTo(3)
            var si = 0
            var strTy = this.sym(this.typeSymOf("String"))
            while si < this.strs.length {
                var sLen = this.strs[si].length
                this.emit(".LstrO" + (string)si + ":")
                this.be.emitWord(strTy)
                this.be.emitWord("0")
                this.be.emitWord("1")
                this.be.emitWord("1")
                this.be.emitWord((string)sLen)
                this.be.emitWord((string)(sLen + 1))
                this.be.emitWord(".Lstr" + (string)si)
                this.be.emitWord("0")
                this.be.emitWord("0")
                si += 1
            }
        }

        /* 错误描述符属于 runtime 单元（单单元模式下也在这里生成） */
        if this.unitPkg == "*" || this.unitPkg == "runtime" {
            this.emitErrorDesc("RuntimeError")
            this.emitErrorDesc("RangeError")
            this.emitErrorDesc("TypeError")
            this.emitErrorDesc("AssertionError")
            this.emitErrorDesc("IOError")
            this.emitErrorDesc("OverflowError")
        }

        /* 全局变量：每个占 8 字节，零初始化（模块级状态用） */
        var gcount = 0
        for gd in this.sema.prog.kids {
            if gd.kind == "global" && this.inUnit(gd.pkg) {
                gcount += 1
            }
        }
        if gcount > 0 {
            this.emit("")
            this.be.sData()
            this.be.alignTo(3)
            for gd2 in this.sema.prog.kids {
                if gd2.kind != "global" || !this.inUnit(gd2.pkg) {
                    continue
                }
                this.emit("  .globl " + this.sym(this.globSymOf(gd2)))
                this.emit(this.sym(this.globSymOf(gd2)) + ":")
                this.be.emitWord("0")
            }
        }

        for kc in this.sema.classes {
            if kc.kind != "class" || !this.inUnit(kc.pkg) {
                continue
            }
            this.emit("")
            this.be.sData()
            this.be.alignTo(3)
            this.emit("  .globl " + this.sym(this.typeSym(kc)))
            this.emit(this.sym(this.typeSym(kc)) + ":")
            var rofs = this.fieldRelOffsets(kc)
            if kc.vt_count > 0 {
                this.be.emitWord(this.sym(this.vtSym(kc)))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitWord("0")
            if kc.parent != nil {
                this.be.emitWord(this.sym(this.typeSym(kc.parent)))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitWord((string)kc.size)
            this.be.emitWord(this.clsNameLabel(kc))
            this.be.emitWord((string)kc.ifaces.length)
            if kc.ifaces.length > 0 {
                this.be.emitWord(this.sym(this.ifSym(kc)))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitWord("2")
            /* +64：@meta 元数据指针（反射已移除，恒为 0） */
            this.be.emitWord("0")
            /* +72：字段回收表指针。运行时 rt_destroy 在非 0 时按表释放 ARC 字段，
             * 因此每个描述符都必须写满 10 个 8 字节字段，没有表就写 0。 */
            if rofs.length > 0 {
                this.be.emitWord(this.sym(this.fldRelSym(kc)))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitStr(this.clsNameLabel(kc), kc.name)

            /* 字段回收表：[0]=数量 [1..n]=字段偏移（相对对象起点） */
            if rofs.length > 0 {
                this.be.alignTo(3)
                this.emit(this.sym(this.fldRelSym(kc)) + ":")
                this.be.emitWord((string)rofs.length)
                var roi = 0
                while roi < rofs.length {
                    this.be.emitWord((string)rofs[roi])
                    roi += 1
                }
            }

            if kc.vt_count > 0 {
                this.be.alignTo(3)
                this.emit(this.sym(this.vtSym(kc)) + ":")
                var slot = 0
                while slot < kc.vt_count {
                    this.be.emitWord(this.vtableTarget(kc, slot))
                    slot += 1
                }
            }
            if kc.ifaces.length > 0 {
                this.be.alignTo(3)
                this.emit(this.sym(this.ifSym(kc)) + ":")
                for iface in kc.ifaces {
                    this.be.emitWord((string)iface.iface_id)
                    this.be.emitWord(this.sym(this.itabSym(kc, iface)))
                }
                for iface2 in kc.ifaces {
                    this.be.alignTo(3)
                    this.emit(this.sym(this.itabSym(kc, iface2)) + ":")
                    for im in iface2.methods {
                        var impl = kc.findMethod(im.name)
                        if impl != nil {
                            this.be.emitWord(this.sym(this.methodSymbol(impl.owner, this.realSymName(impl))))
                        } else {
                            this.be.emitWord("0")
                        }
                    }
                }
            }
        }
        /* @meta 元数据表：注解不再置位 kc.meta，实际不产出内容 */
        this.genMeta()
        this.emit("")
        this.be.sText()
    }

    /* @meta 类型元数据：反射已移除，只有 sema 标记了 kc.meta 的类型才生成，
     * 而注解现在不再置位（见 sema 的类型声明处理），因此本函数永远不产出内容；
     * 保留调用点是为了维持 ensureData 里的段切换顺序不变。 */
    genMeta(): void {
        for kc in this.sema.classes {
            if !kc.meta || kc.kind != "class" || !this.inUnit(kc.pkg) {
                continue
            }
        }
    }
    metaTag(t: T): int {
        if t == nil {
            return 9
        }
        var k = t.kind
        if k == "int" || k == "enum" {
            return 0
        }
        if k == "uint" {
            return 1
        }
        if k == "float" {
            return 2
        }
        if k == "bool" {
            return 3
        }
        if k == "string" {
            return 4
        }
        if k == "array" {
            return 5
        }
        if k == "map" {
            return 6
        }
        if k == "set" {
            return 7
        }
        if k == "class" || k == "iface" || k == "struct" || k == "ptr" {
            return 8
        }
        return 9
    }

    /* 容器元素标签 */
    metaElemTag(t: T): int {
        if t == nil || t.elem == nil {
            return 9
        }
        return this.metaTag(t.elem)
    }

    /* Map<K,V> 的值标签（第二元素类型） */
    metaElem2Tag(t: T): int {
        if t == nil || t.elem2 == nil {
            return 9
        }
        return this.metaTag(t.elem2)
    }

    fldLabelPrefix(kc: KClass): string {
        return ".Lmetafld_" + this.pkgPrefix(kc.pkg) + kc.name + "_"
    }

    escape(s: string): string {
        var out = ""
        var i = 0
        while i < s.length {
            var c = s.charCodeAt(i)
            if c == '"' {
                out = out + "\\\""
            } else if c == '\\' {
                out = out + "\\\\"
            } else if c == '\n' {
                out = out + "\\n"
            } else if c == '\t' {
                out = out + "\\t"
            } else if c == '\r' {
                out = out + "\\r"
            } else {
                out = out + s.substring(i, 1)
            }
            i += 1
        }
        return out
    }

    tAt(tys: Vector<T>, i: int): T {
        if i < tys.length {
            return tys[i]
        }
        return nil
    }

    emitErrorDesc(name: string): void {
        this.emit("")
        this.be.sData()
        this.be.alignTo(3)
        this.emit("  .globl " + this.sym("_YI_T_" + name))
        this.emit(this.sym("_YI_T_" + name) + ":")
        this.be.emitWord("0")
        this.be.emitWord("0")
        this.be.emitWord("0")
        this.be.emitWord("48")
        this.be.emitWord(".Lerrnm_" + name)
        this.be.emitWord("0")
        this.be.emitWord("0")
        this.be.emitWord("2")
        this.be.emitWord("0")          /* [64] 元数据指针（无 @meta 时为 0） */
        this.be.emitWord("0")          /* [72] 字段回收助手（内置错误类型没有） */
        this.be.emitStr(".Lerrnm_" + name, name)
    }

    vtableTarget(kc: KClass, slot: int): string {
        var chain: Vector<KClass> = []
        var c = kc
        while c != nil {
            chain.add(c)
            c = c.parent
        }
        var i = chain.length - 1
        var result = "0"
        while i >= 0 {
            var cls = chain[i]
            for m in cls.methods {
                if m.is_virtual && m.vt_slot == slot {
                    result = this.sym(this.methodSymbol(cls, this.realSymName(m)))
                }
            }
            i -= 1
        }
        return result
    }

    /* ------------------------------------------------------------ 入口 */

    /* 所有 init()：按声明顺序调用（main / 测试入口在全局初始化之后调用）。
     * 不按单元过滤：模块包的 init 在其独立单元里生成，入口按符号跨单元调用。 */
    genInitCalls(): void {
        for f in this.sema.funcs {
            if f.name != "init" {
                continue
            }
            this.be.call(this.sym(this.funcSym(f.pkg, this.realSymName(f))))
            this.be.endArgs()
        }
    }

    /* 通用入口：绑定错误描述符与进程参数后调用用户 main */
    genEntry(): void {
        this.fn_id += 1
        this.emit("")
        this.emit("  .globl " + this.sym("main"))
        this.emit(this.sym("main") + ":")
        this.be.prologue(128)
        /* 先保存入参（argc/argv 在 RCX/RDX），再做任何调用，避免被覆盖 */
        this.be.spillArg(0, -8, false)
        this.be.spillArg(1, -16, false)
        /* 运行时初始化（Windows 控制台代码页切 UTF-8） */
        if this.selfHosted {
            this.be.call(this.rt("yi_rt_init"))
            this.be.endArgs()
        }
        this.be.addrSym(-24, this.sym("_YI_T_RuntimeError"))
        this.be.addrSym(-32, this.sym("_YI_T_RangeError"))
        this.be.addrSym(-40, this.sym("_YI_T_TypeError"))
        this.be.addrSym(-48, this.sym("_YI_T_AssertionError"))
        this.be.addrSym(-56, this.sym("_YI_T_IOError"))
        this.be.addrSym(-64, this.sym("_YI_T_OverflowError"))
        this.be.placeArgs([-24, -32, -40, -48, -56, -64],
                          [false, false, false, false, false, false])
        this.be.call(this.rt("yi_set_error_descs"))
        this.be.endArgs()
        this.be.placeArgs([-8, -16], [false, false])
        this.be.call(this.rt("yi_rt_set_args"))
        this.be.endArgs()
        this.be.call(this.sym("_YI_F_main"))
        this.be.endArgs()
        /* 把 YI main 的返回值作为进程退出码 */
        this.be.takeRet(-72, false)
        this.be.retVal(-72, false)
        this.be.epilogue()
    }

    genTestMain(): void {
        this.fn_id += 1
        this.emit("")
        this.emit("  .globl " + this.sym("main"))
        this.emit(this.sym("main") + ":")
        this.be.prologue(128)
        this.be.spillArg(0, -8, false)
        this.be.spillArg(1, -16, false)
        if this.selfHosted {
            this.be.call(this.rt("yi_rt_init"))
            this.be.endArgs()
        }
        this.be.addrSym(-24, this.sym("_YI_T_RuntimeError"))
        this.be.addrSym(-32, this.sym("_YI_T_RangeError"))
        this.be.addrSym(-40, this.sym("_YI_T_TypeError"))
        this.be.addrSym(-48, this.sym("_YI_T_AssertionError"))
        this.be.addrSym(-56, this.sym("_YI_T_IOError"))
        this.be.addrSym(-64, this.sym("_YI_T_OverflowError"))
        this.be.placeArgs([-24, -32, -40, -48, -56, -64],
                          [false, false, false, false, false, false])
        this.be.call(this.rt("yi_set_error_descs"))
        this.be.endArgs()
        this.be.placeArgs([-8, -16], [false, false])
        this.be.call(this.rt("yi_rt_set_args"))
        this.be.endArgs()
        /* 测试模式下同样先执行所有 init() */
        this.genInitCalls()
        this.be.immW(-72, this.tests.length)
        this.be.placeArgs([-72], [false])
        this.be.call(this.rt("yi_test_begin"))
        this.be.endArgs()
        var i = 0
        while i < this.tests.length {
            this.be.call("__test_" + (string)i)
            this.be.endArgs()
            this.be.call(this.rt("yi_test_step"))
            this.be.endArgs()
            i += 1
        }
        this.be.call(this.rt("yi_test_end"))
        this.be.endArgs()
        this.be.immW(-72, 0)
        this.be.retVal(-72, false)
        this.be.epilogue()
    }

    /* ------------------------------------------------------------ 总驱动 */

    generate(): void {
        this.be.sText()
        for f in this.sema.funcs {
            if !this.inUnit(f.pkg) {
                continue
            }
            this.genFunc(f.decl, f, nil, this.sym(this.funcSym(f.pkg, this.realSymName(f))))
        }
        for kc in this.sema.classes {
            if kc.kind != "class" || !this.inUnit(kc.pkg) {
                continue
            }
            for m in kc.methods {
                this.genFunc(m.decl, m, kc, this.sym(this.methodSymbol(kc, this.realSymName(m))))
            }
        }
        var ti = 0
        for d in this.sema.prog.kids {
            if d.kind != "test" {
                continue
            }
            this.tests.add(d)
            var ts = new Sym("__test_" + (string)ti, "test")
            ts.ret = this.sema.t_void
            var fnNode = new Node("function", d.line, d.col)
            fnNode.params = []
            fnNode.a = d.a
            fnNode.extra = d.a.extra
            this.genFunc(fnNode, ts, nil, "__test_" + (string)ti)
            ti += 1
        }
        this.genData()
        if this.tests.length > 0 && this.emit_main {
            this.genTestMain()
        } else if this.emit_main {
            this.genEntry()
        }
        /* 汇编级窥孔：删除紧邻的冗余存取/重复加载/跳到下一条 */
        this.peephole()
    }

    /* 拆 "movq X, Y" 的操作数：返回 [X, Y]，不是 movq 返回 nil */
    phOperands(ln: string): Vector<string> {
        if !ln.startsWith("movq ") {
            return nil
        }
        var idx = ln.indexOf(", ")
        if idx < 0 {
            return nil
        }
        var a = ln.substring(5, idx - 5)
        var b = ln.substring(idx + 2, ln.length - idx - 2)
        var r: Vector<string> = []
        r.add(a)
        r.add(b)
        return r
    }

    /* 窥孔优化：只删除相邻两行且前一行不是标签的情形（跳转目标必为标签，故安全） */
    peephole(): void {
        if this.ph_off {
            return
        }
        var src = this.out
        var keep: Vector<bool> = []
        var i = 0
        while i < src.length {
            keep.add(true)
            i += 1
        }
        var removed = 0
        var k = 1
        while k < src.length {
            var pa = ""
            if keep[k - 1] {
                pa = src[k - 1].trim()
            }
            var pb = src[k].trim()
            var drop = false
            if pa.length > 0 && pb.length > 0 && pa.charCodeAt(pa.length - 1) != ':' {
                /* jmp L 后紧跟 L: → 删除 jmp */
                if pb.startsWith("jmp ") && k + 1 < src.length {
                    if src[k + 1].trim() == pb.substring(4, pb.length - 4) + ":" {
                        drop = true
                    }
                }
                if !drop {
                    var oa = this.phOperands(pa)
                    var ob = this.phOperands(pb)
                    if oa != nil && ob != nil {
                        var aReg = oa[0].startsWith("%")
                        var bReg = ob[0].startsWith("%")
                        var aReg2 = oa[1].startsWith("%")
                        var bReg2 = ob[1].startsWith("%")
                        /* movq %r, MEM 后 movq MEM, %r：第二次加载冗余 */
                        if aReg && !aReg2 && !bReg && bReg2 && oa[0] == ob[1] && oa[1] == ob[0] {
                            drop = true
                        }
                        /* movq MEM, %r 后 movq %r, MEM：回写相同值冗余 */
                        if !drop && !aReg && aReg2 && bReg && !bReg2 && oa[1] == ob[0] && oa[0] == ob[1] {
                            drop = true
                        }
                        /* 连续两条完全相同的加载 */
                        if !drop && pa == pb && !bReg && bReg2 {
                            drop = true
                        }
                    }
                }
            }
            if drop {
                keep[k] = false
                removed += 1
            }
            k += 1
        }
        if removed > 0 {
            var out2: Vector<string> = []
            var j = 0
            while j < src.length {
                if keep[j] {
                    out2.add(src[j])
                }
                j += 1
            }
            this.out = out2
        }
        this.ph_removed = removed
    }

    /* 当前编译单元是否包含该包：
     *   "*"      → 单单元模式（所有声明一起生成，--emit=asm/obj 与库编译用）
     *   ""       → 用户单元
     *   "runtime"/"fs"… → 对应库单元 */
    inUnit(pkg: string): bool {
        if this.unitPkg == "*" {
            return true
        }
        if this.unitPkg == "" {
            return pkg == ""
        }
        return pkg == this.unitPkg
    }

    writeTo(path: string): void {
        /* 批量落盘：字符串二分拼接 + 分块写，避免逐行累加造成的 O(n^2) 分配
         * （自举规模 29 万行时曾把峰值内存顶到数 GB）。 */
        writeLinesBatched(path, this.out)
    }
}

