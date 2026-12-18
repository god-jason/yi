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
//   临时区           64 个表达式临时槽
//   box0 / box1      各 16 字节（yi_value 装箱：tag + payload）
//   zero             常量 0 槽（用于 ! 与返回值清零）
//   栈实参区         96 字节（影子空间 + 最多 8 个栈上实参）
// ============================================================================

class Cg {
    var sema: Sema
    var be: AsmBackend
    var pf: Platform
    var out: Array<string>
    var strs: Array<string>
    var str_map: Map<string, int>
    var floats: Array<string>
    var fn_id: int = 0
    var label_id: int = 0
    var ntemp: int = 0
    var temp_base: int = 0
    var frame: int = 0
    var box0: int = 0
    var box1: int = 0
    var zero: int = 0
    var end_label: string = ""
    var breaks: Array<string>
    var continues: Array<string>
    var cur_ret: T
    var cur_cls: KClass
    var errors: int = 0
    var emit_main: bool = true
    var selfHosted: bool = false
    var tests: Array<Node>

    init(s: Sema, emit_main: bool, be: AsmBackend, pf: Platform, out: Array<string>) {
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

    /* 运行时符号：自举模式下内置类型由 modules/runtime 的 YI 实现提供，
     * yi_xxx 映射为 _YI_F_rt_xxx（yi_rt_xxx 已带 rt_ 前缀则直接 _YI_F_rt_xxx）；
     * 其它目标仍引用 C 实现的 yi_xxx。 */
    rt(name: string): string {
        if this.selfHosted && name.startsWith("yi_") {
            var rest = name.substring(3, name.length - 3)
            if rest.startsWith("rt_") {
                return this.sym("_YI_F_" + rest)
            }
            return this.sym("_YI_F_rt_" + rest)
        }
        return this.sym(name)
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
        if this.ntemp > 62 {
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
            this.be.placeArgs([gb, off], [false, false])
            this.be.call(this.rt("yi_box_copy"))
            this.be.endArgs()
            return
        }
        /* 静态类型未知（any）：由运行时按指针范围判定标签 */
        if t != nil && t.kind == "any" {
            var bp = this.allocTemp()
            this.be.addrOf(bp, boxOff)
            this.be.placeArgs([bp, off], [false, false])
            this.be.call(this.rt("yi_box_auto"))
            this.be.endArgs()
            return
        }
        var tag = 5
        if t != nil {
            if t.kind == "int" || t.kind == "enum" {
                tag = 2
            } else if t.kind == "uint" {
                tag = 3
            } else if t.kind == "bool" {
                tag = 1
            } else if t.kind == "float" {
                tag = 4
            } else if t.kind == "nil" {
                tag = 0
            }
        }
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
            return off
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
            if from.isInt() || from.kind == "bool" || from.kind == "enum" {
                var a1 = this.allocTemp()
                this.be.copyW(off, a1)
                this.be.placeArgs([a1], [false])
                this.be.call(this.rt("yi_string_from_i64"))
                this.be.endArgs()
                this.be.takeRet(r3, false)
                return r3
            }
            if from.kind == "float" {
                var a2 = this.allocTemp()
                this.be.copyD(off, a2)
                this.be.placeArgs([a2], [true])
                this.be.call(this.rt("yi_string_from_f64"))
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
        this.box0 = -(8 * locals + 8 * 64 + 16)
        this.box1 = this.box0 - 16
        this.zero = this.box1 - 8
        this.frame = 8 * locals + 8 * 64 + 48 + 8 + 96
        this.frame = (this.frame + 15) / 16 * 16
        this.end_label = ".Lret" + (string)this.fn_id
        this.cur_ret = sym.ret
        this.cur_cls = cls

        this.emit("")
        this.emit("  .globl " + symName)
        this.emit(symName + ":")
        this.be.prologue(this.frame)
        this.be.immW(this.zero, 0)

        /* 参数落槽：this 占第 0 个形参位 */
        var pi = 0
        if cls != nil && fnNode != nil && fnNode.kind != "function" {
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

        if fnNode != nil && fnNode.a != nil {
            this.genBlock(fnNode.a)
        }

        this.be.lbl(this.end_label)
        /* 仅 void 函数在出口清零返回值，避免覆盖已写入的返回值 */
        if sym.ret == nil || sym.ret.kind == "void" {
            this.be.retVal(this.zero, false)
        }
        this.be.epilogue()
    }

    /* ------------------------------------------------------------ 语句 */

    genBlock(b: Node): void {
        for s in b.kids {
            this.genStmt(s)
        }
    }

    genStmt(n: Node): void {
        if n == nil {
            return
        }
        var mark = this.ntemp
        var k = n.kind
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
        this.be.copyW(v, off)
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

        /* 集合：collT=原集合，iterT=迭代数组（map 取键数组） */
        var coll = this.genExpr(iter)
        if iter.ty != nil && iter.ty.kind == "gen" && iter.ty.elem != nil {
            coll = this.convert(coll, iter.ty, iter.ty.elem)
            it = iter.ty.elem
        }
        /* 运行时容器（类实现）的元素是装箱指针 */
        var useClass = it.cls != nil && it.kind != "string"
        /* map/set 迭代的是 keys()/values() 返回的 Array，长度与取元素走 Array */
        var iterCls = ""
        if useClass {
            iterCls = it.cls.name
        }
        if it.kind == "map" || it.kind == "set" {
            iterCls = "Array"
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
            this.be.call(this.rt("yi_string_len"))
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
            this.be.call(this.rt("yi_string_at"))
            this.be.endArgs()
            this.be.takeRet(elemT, false)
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
            this.be.retVal(v, isF)
        } else {
            this.be.retVal(this.zero, false)
        }
        this.be.jmp(this.end_label)
    }

    /* ------------------------------------------------------------ 赋值 */

    genAssign(n: Node): void {
        var target = n.a
        var v = this.genExpr(n.b)
        var compound = n.op != "="
        if compound {
            var old = this.genExpr(target)
            var op = n.op.substring(0, 1)
            v = this.genArith(op, old, target.ty, v, n.b.ty)
        }
        var tt = target.ty
        if !compound {
            v = this.convert(v, n.b.ty, tt)
        }
        if target.kind == "ident" {
            if target.sym != nil {
                if target.sym.kind == "global" {
                    /* 全局变量：写入 _YI_G_<名字> 指向的 8 字节槽 */
                    var ga = this.allocTemp()
                    this.be.addrSym(ga, this.sym("_YI_G_" + target.sym.name))
                    this.be.storeFld(ga, 0, v)
                    return
                }
                this.be.copyW(v, this.localOff(target.sym.slot))
            }
            return
        }
        if target.kind == "member" && target.sym != nil && target.sym.kind == "field" {
            var base = this.genExpr(target.a)
            this.be.storeFld(base, target.sym.off, v)
            return
        }
        if target.kind == "index" {
            var ct = target.a.ty
            var coll = this.genExpr(target.a)
            var idx = this.genExpr(target.b)
            if target.b.ty != nil && target.b.ty.kind == "gen" && ct.kind != "map" {
                idx = this.unboxed(idx, target.b.ty)
            }
            var boxK = this.allocTemp()
            var boxV = this.allocTemp()
            var useClass = ct != nil && ct.cls != nil
            if ct.kind == "map" {
                this.boxInto(idx, target.b.ty, this.box0)
                this.boxInto(v, tt, this.box1)
                this.be.addrOf(boxK, this.box0)
                this.be.addrOf(boxV, this.box1)
                if useClass {
                    this.callMethodDirect(coll, ct.cls.name, "set", [boxK, boxV])
                    return
                }
                this.be.placeArgs([coll, boxK, boxV], [false, false, false])
                this.be.call(this.rt("yi_map_set"))
                this.be.endArgs()
                return
            }
            this.boxInto(v, tt, this.box1)
            this.be.addrOf(boxV, this.box1)
            if useClass {
                this.callMethodDirect(coll, ct.cls.name, "set", [idx, boxV])
                return
            }
            this.be.placeArgs([coll, idx, boxV], [false, false, false])
            this.be.call(this.rt("yi_array_set"))
            this.be.endArgs()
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
            var ds = this.allocTemp()
            var lbl = this.strLabel(n.text)
            this.be.addrSym(ds, lbl)
            this.be.placeArgs([ds], [false])
            this.be.call(this.rt("yi_string_new_static"))
            this.be.endArgs()
            this.be.takeRet(ds, false)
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
                this.be.addrSym(gs, this.sym("_YI_G_" + n.sym.name))
                var gv = this.allocTemp()
                this.be.loadFld(gs, 0, gv)
                return gv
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
            return this.localOff(1)
        }
        if k == "super" {
            return this.localOff(1)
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
            var off = this.allocTemp()
            this.be.loadFld(base, s.off, off)
            return off
        }
        if s.kind == "method" && s.owner != nil {
            /* 无参方法按属性读取：a.length / m.size */
            this.be.placeArgs([base], [false])
            this.be.call(this.sym(this.methodSymbol(s.owner, s.name)))
            this.be.endArgs()
            var dst = this.allocTemp()
            this.be.takeRet(dst, s.ret != nil && s.ret.kind == "float")
            return dst
        }
        if s.kind == "builtin" {
            var dst2 = this.allocTemp()
            this.be.placeArgs([base], [false])
            this.be.call(this.rt(s.cname))
            this.be.endArgs()
            this.be.takeRet(dst2, s.ret != nil && s.ret.kind == "float")
            return dst2
        }
        return this.zero
    }

    genIndex(n: Node): int {
        var ct = n.a.ty
        var coll = this.genExpr(n.a)
        var idx = this.unboxed(this.genExpr(n.b), n.b.ty)
        if ct != nil && ct.kind == "gen" && ct.elem != nil {
            coll = this.convert(coll, ct, ct.elem)
            ct = ct.elem
        }
        var dst = this.allocTemp()
        /* 运行时容器（类实现）元素以装箱指针返回，由使用处的静态类型拆箱 */
        var useClass = ct != nil && ct.cls != nil && ct.kind != "string"
        if ct != nil && ct.kind == "map" {
            var boxA = this.allocTemp()
            this.boxInto(idx, n.b.ty, this.box0)
            this.be.addrOf(boxA, this.box0)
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
            this.be.call(this.rt("yi_string_at"))
            this.be.endArgs()
            this.be.takeRet(dst, false)
            return dst
        }
        if useClass {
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

    /* 运行时容器由 modules/runtime/rt_coll.y 的泛型类实现：
     * 代码生成不再调用 rt_array_* / rt_map_* / rt_set_* 之类的原语，
     * 而是构造类实例并直接调用其方法。 */
    containerObj(clsName: string): int {
        var kc = this.sema.class_map[clsName]
        var obj = this.allocTemp()
        var desc = this.allocTemp()
        this.be.addrSym(desc, this.sym("_YI_T_" + clsName))
        this.be.placeArgs([desc], [false])
        this.be.call(this.rt("yi_new_object"))
        this.be.endArgs()
        this.be.takeRet(obj, false)
        this.emitDefaults(kc, obj)
        return obj
    }

    /* 直接调用容器类方法（不做虚派发），返回 takeRet 槽（void 方法返回 0） */
    callMethodDirect(recv: int, clsName: string, meth: string, args: Array<int>): int {
        var kc = this.sema.class_map[clsName]
        var m = kc.findMethod(meth)
        var offs: Array<int> = []
        var fl: Array<bool> = []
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

    genNew(n: Node): int {
        var cls_name = n.tref.name
        var obj = this.allocTemp()
        if !this.sema.class_map.has(cls_name) {
            this.be.call(this.rt(this.newBuiltin(cls_name)))
            this.be.endArgs()
            this.be.takeRet(obj, false)
            return obj
        }
        var kc = this.sema.class_map[cls_name]
        var desc = this.allocTemp()
        this.be.addrSym(desc, this.sym("_YI_T_" + cls_name))
        this.be.placeArgs([desc], [false])
        this.be.call(this.rt("yi_new_object"))
        this.be.endArgs()
        this.be.takeRet(obj, false)
        this.emitDefaults(kc, obj)
        var initSym = kc.findMethod("init")
        if initSym != nil {
            var offs: Array<int> = []
            var floats: Array<bool> = []
            offs.add(obj)
            floats.add(false)
            var ai = 0
            for a in n.params {
                var v = this.genExpr(a)
                if ai < initSym.ptypes.length {
                    v = this.convert(v, a.ty, this.substAt(initSym.ptypes[ai], n.ty))
                }
                offs.add(v)
                floats.add(a.ty != nil && a.ty.kind == "float")
                ai += 1
            }
            this.be.placeArgs(offs, floats)
            this.be.call(this.sym(this.methodSymbol(kc, "init")))
            this.be.endArgs()
            this.be.takeRet(this.allocTemp(), false)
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
            v = this.convert(v, f.defNode.ty, f.ty)
            this.be.storeFld(obj, f.off, v)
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
            var a1 = this.genExpr(n.a)
            var la = this.convert(a1, n.a.ty, this.sema.t_string)
            var b1 = this.genExpr(n.b)
            var lb = this.convert(b1, n.b.ty, this.sema.t_string)
            var dst = this.allocTemp()
            this.be.placeArgs([la, lb], [false, false])
            this.be.call(this.rt("yi_string_concat"))
            this.be.endArgs()
            this.be.takeRet(dst, false)
            return dst
        }
        var a = this.genExpr(n.a)
        if n.a.ty != nil && n.a.ty.kind == "gen" && lt != nil {
            a = this.convert(a, n.a.ty, lt)
        }
        var b = this.genExpr(n.b)
        if n.b.ty != nil && n.b.ty.kind == "gen" && rt != nil {
            b = this.convert(b, n.b.ty, rt)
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
                this.be.call(this.rt("yi_string_eq"))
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

    genArrayLit(n: Node): int {
        var useClass = this.sema.class_map.has("Array")
        var arr: int = 0
        if useClass {
            arr = this.containerObj("Array")
        } else {
            arr = this.allocTemp()
            this.be.call(this.rt("yi_array_new"))
            this.be.endArgs()
            this.be.takeRet(arr, false)
        }
        var elemT: T = nil
        if n.ty != nil {
            elemT = n.ty.elem
        }
        var ba = this.allocTemp()
        var baSet = false
        for e in n.kids {
            var v = this.genExpr(e)
            var vt = e.ty
            if elemT != nil {
                v = this.convert(v, vt, elemT)
                vt = elemT
            }
            this.boxInto(v, vt, this.box1)
            if !baSet {
                this.be.addrOf(ba, this.box1)
                baSet = true
            }
            if useClass {
                this.callMethodDirect(arr, "Array", "add", [ba])
            } else {
                this.be.placeArgs([arr, ba], [false, false])
                this.be.call(this.rt("yi_array_add"))
                this.be.endArgs()
            }
        }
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
        }
        return m
    }

    methodSymbol(kc: KClass, name: string): string {
        if name == "init" {
            return "_YI_M_" + kc.name + "_init"
        }
        return "_YI_M_" + kc.name + "_" + name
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
            var offs: Array<int> = []
            var floats: Array<bool> = []
            for a in n.params {
                var v = this.unboxed(this.genExpr(a), a.ty)
                offs.add(v)
                floats.add(a.ty != nil && a.ty.kind == "float")
            }
            this.be.placeArgs(offs, floats)
            this.be.call(this.sym("_YI_F_" + sym.name))
            this.be.endArgs()
            var dst = this.allocTemp()
            this.be.takeRet(dst, sym.ret != nil && sym.ret.kind == "float")
            return dst
        }
        if sym.kind == "extern" {
            /* C ABI 外部函数：按声明名直接调用（链接器生成导入形参） */
            var eoffs: Array<int> = []
            var efloats: Array<bool> = []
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
        if callee.kind != "member" {
            return this.zero
        }
        var recv = this.genExpr(callee.a)
        var recvT = callee.a.ty
        if recvT != nil && recvT.kind == "gen" && recvT.elem != nil {
            recv = this.convert(recv, recvT, recvT.elem)
            recvT = recvT.elem
        }
        var offs2: Array<int> = []
        var floats2: Array<bool> = []
        offs2.add(recv)
        floats2.add(false)
        var ai = 0
        for a in n.params {
            var v = this.genExpr(a)
            if ai < n.ptys.length && n.ptys[ai] != nil {
                v = this.convert(v, a.ty, n.ptys[ai])
            }
            offs2.add(v)
            floats2.add(a.ty != nil && a.ty.kind == "float")
            ai += 1
        }
        if sym.kind == "init" || sym.is_static {
            var owner = sym.owner
            if owner == nil {
                owner = this.cur_cls
            }
            this.be.placeArgs(offs2, floats2)
            this.be.call(this.sym(this.methodSymbol(owner, sym.name)))
            this.be.endArgs()
            var d1 = this.allocTemp()
            this.be.takeRet(d1, sym.ret != nil && sym.ret.kind == "float")
            return d1
        }
        if n.flag && this.cur_cls != nil && this.cur_cls.parent != nil {
            this.be.placeArgs(offs2, floats2)
            this.be.call(this.sym(this.methodSymbol(this.cur_cls.parent, sym.name)))
            this.be.endArgs()
            var d2 = this.allocTemp()
            this.be.takeRet(d2, sym.ret != nil && sym.ret.kind == "float")
            return d2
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
            return d3
        }
        this.be.placeArgs(offs2, floats2)
        this.be.vcallSlot(sym.vt_slot)
        this.be.endArgs()
        var d4 = this.allocTemp()
        this.be.takeRet(d4, sym.ret != nil && sym.ret.kind == "float")
        return d4
    }

    genBuiltinCall(n: Node, sym: Sym): int {
        var callee = n.a
        var cname = sym.cname
        /* 裸内存原语：直接编码为带索引的访存指令（不产生函数调用） */
        if cname == "yi_mem_load" || cname == "yi_mem_load8" {
            var mb = this.genExpr(n.params[0])
            var mo = this.genExpr(n.params[1])
            var md = this.allocTemp()
            this.be.loadIdx(mb, mo, md, cname == "yi_mem_load8")
            return md
        }
        if cname == "yi_mem_store" || cname == "yi_mem_store8" {
            var sb = this.genExpr(n.params[0])
            var so = this.genExpr(n.params[1])
            var sv2 = this.genExpr(n.params[2])
            this.be.storeIdx(sb, so, sv2, cname == "yi_mem_store8")
            return this.zero
        }
        if cname == "yi_mem_f64bits" || cname == "yi_f64_bits" {
            /* 浮点 → 整数位模式：8 字节原样搬运 */
            var fv = this.genExpr(n.params[0])
            var fd = this.allocTemp()
            this.be.copyW(fv, fd)
            return fd
        }
        if cname == "yi_mem_bitsf64" {
            /* 整数位模式 → 浮点：8 字节原样搬运 */
            var bv = this.genExpr(n.params[0])
            var bd = this.allocTemp()
            this.be.copyW(bv, bd)
            return bd
        }
        if cname == "yi_sys_call" {
            /* 系统调用原语：Sys.call(号, a1..a6) → 直接编码 syscall/int 0x80/svc/ecall */
            var so: Array<int> = []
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
            var i = 0
            while i < n.params.length {
                var a = n.params[i]
                var v = this.genExpr(a)
                if i > 0 {
                    var sp = this.allocTemp()
                    this.be.addrSym(sp, this.strLabel(" "))
                    this.be.placeArgs([sp], [false])
                    this.be.call(this.rt("yi_string_new_static"))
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
        var offs: Array<int> = []
        var floats: Array<bool> = []
        var tys: Array<T> = []
        /* 静态构造 Array.from / Set.from 没有接收者实参 */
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
    callBuiltin(cname: string, offs: Array<int>, floats: Array<bool>, tys: Array<T>, ret: T): int {
        var wantsBox = cname == "yi_array_add" || cname == "yi_array_set" ||
                       cname == "yi_array_insert" || cname == "yi_array_contains" ||
                       cname == "yi_array_index_of" || cname == "yi_map_get_box" ||
                       cname == "yi_map_set" || cname == "yi_map_has" ||
                       cname == "yi_map_delete" || cname == "yi_set_add" ||
                       cname == "yi_set_remove" || cname == "yi_set_has" ||
                       cname == "yi_array_from" || cname == "yi_set_from"
        var args: Array<int> = []
        var fl: Array<bool> = []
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
                fl.add(false)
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

        this.emitErrorDesc("RuntimeError")
        this.emitErrorDesc("RangeError")
        this.emitErrorDesc("TypeError")
        this.emitErrorDesc("AssertionError")
        this.emitErrorDesc("IOError")
        this.emitErrorDesc("OverflowError")

        /* 全局变量：每个占 8 字节，零初始化（模块级状态用） */
        var gcount = 0
        for gd in this.sema.prog.kids {
            if gd.kind == "global" {
                gcount += 1
            }
        }
        if gcount > 0 {
            this.emit("")
            this.be.sData()
            this.be.alignTo(3)
            for gd2 in this.sema.prog.kids {
                if gd2.kind != "global" {
                    continue
                }
                this.emit(this.sym("_YI_G_" + gd2.name) + ":")
                this.be.emitWord("0")
            }
        }

        for kc in this.sema.classes {
            if kc.kind != "class" {
                continue
            }
            this.emit("")
            this.be.sData()
            this.be.alignTo(3)
            this.emit(this.sym("_YI_T_" + kc.name) + ":")
            if kc.vt_count > 0 {
                this.be.emitWord(this.sym("_YI_VT_" + kc.name))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitWord("0")
            if kc.parent != nil {
                this.be.emitWord(this.sym("_YI_T_" + kc.parent.name))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitWord((string)kc.size)
            this.be.emitWord(".Lclsnm_" + kc.name)
            this.be.emitWord((string)kc.ifaces.length)
            if kc.ifaces.length > 0 {
                this.be.emitWord(this.sym("_YI_IF_" + kc.name))
            } else {
                this.be.emitWord("0")
            }
            this.be.emitWord("2")
            this.be.emitStr(".Lclsnm_" + kc.name, kc.name)

            if kc.vt_count > 0 {
                this.be.alignTo(3)
                this.emit(this.sym("_YI_VT_" + kc.name) + ":")
                var slot = 0
                while slot < kc.vt_count {
                    this.be.emitWord(this.vtableTarget(kc, slot))
                    slot += 1
                }
            }
            if kc.ifaces.length > 0 {
                this.be.alignTo(3)
                this.emit(this.sym("_YI_IF_" + kc.name) + ":")
                for iface in kc.ifaces {
                    this.be.emitWord((string)iface.iface_id)
                    this.be.emitWord(this.sym("_YI_ITAB_" + kc.name + "_" + iface.name))
                }
                for iface2 in kc.ifaces {
                    this.be.alignTo(3)
                    this.emit(this.sym("_YI_ITAB_" + kc.name + "_" + iface2.name) + ":")
                    for im in iface2.methods {
                        var impl = kc.findMethod(im.name)
                        if impl != nil {
                            this.be.emitWord(this.sym(this.methodSymbol(impl.owner, impl.name)))
                        } else {
                            this.be.emitWord("0")
                        }
                    }
                }
            }
        }
        this.emit("")
        this.be.sText()
    }

    escape(s: string): string {
        var out = ""
        var i = 0
        while i < s.length {
            var c = s.charCodeAt(i)
            if c == 34 {
                out = out + "\\\""
            } else if c == 92 {
                out = out + "\\\\"
            } else if c == 10 {
                out = out + "\\n"
            } else if c == 9 {
                out = out + "\\t"
            } else if c == 13 {
                out = out + "\\r"
            } else {
                out = out + s.substring(i, 1)
            }
            i += 1
        }
        return out
    }

    tAt(tys: Array<T>, i: int): T {
        if i < tys.length {
            return tys[i]
        }
        return nil
    }

    emitErrorDesc(name: string): void {
        this.emit("")
        this.be.sData()
        this.be.alignTo(3)
        this.emit(this.sym("_YI_T_" + name) + ":")
        this.be.emitWord("0")
        this.be.emitWord("0")
        this.be.emitWord("0")
        this.be.emitWord("48")
        this.be.emitWord(".Lerrnm_" + name)
        this.be.emitWord("0")
        this.be.emitWord("0")
        this.be.emitWord("2")
        this.be.emitStr(".Lerrnm_" + name, name)
    }

    vtableTarget(kc: KClass, slot: int): string {
        var chain: Array<KClass> = []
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
                    result = this.sym(this.methodSymbol(cls, m.name))
                }
            }
            i -= 1
        }
        return result
    }

    /* ------------------------------------------------------------ 入口 */

    /* 通用入口：绑定错误描述符与进程参数后调用用户 main */
    genEntry(): void {
        this.fn_id += 1
        this.emit("")
        this.emit("  .globl " + this.sym("main"))
        this.emit(this.sym("main") + ":")
        this.be.prologue(128)
        this.be.spillArg(0, -8, false)
        this.be.spillArg(1, -16, false)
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
            this.genFunc(f.decl, f, nil, this.sym("_YI_F_" + f.name))
        }
        for kc in this.sema.classes {
            if kc.kind != "class" {
                continue
            }
            for m in kc.methods {
                this.genFunc(m.decl, m, kc, this.sym(this.methodSymbol(kc, m.name)))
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
    }

    writeTo(path: string): void {
        File.remove(path)
        var chunk = ""
        var count = 0
        for line in this.out {
            chunk = chunk + line + "\n"
            count += 1
            if count >= 512 {
                File.appendText(path, chunk)
                chunk = ""
                count = 0
            }
        }
        if chunk.length > 0 {
            File.appendText(path, chunk)
        }
    }
}

