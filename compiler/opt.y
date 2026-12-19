// ============================================================================
// YI 编译器 —— AST 级优化器
//
// 位置：语义分析之后、代码生成之前（类型与符号都已确定，只做保语义的局部变换）。
// 目标：把"运行期才算"的常量工作搬到编译期，并删掉永远不会执行的语句。
//
// 实现的优化：
//   1. 常量折叠：整型的 + - * / % & | ^ << >> 与六种比较、布尔 && || == !=、
//      一元 - ! ~（浮点不折叠，避免十进制文本的精度问题）
//   2. 字符串字面量拼接："a" + "b" → "ab"（省一次运行期分配）
//   3. 代数化简：x+0、x-0、x*1、x*0、x/1、x&0、x|0、x^0、x<<0、!(!x)、-(-x)
//      只删除「无副作用」的子表达式（见 pure），保证不求值也不改变语义
//   4. 常量分支：if 常量条件只保留被选分支、while false 整体删除、
//      三元常量条件只保留被选表达式
//   5. 常量安全：除数为 0 / -1、移位越界、可能溢出的加减乘一律不折叠
//
// 关闭：--no-opt    统计：-v（打印各类化简次数）
// ============================================================================

class Opt {
    var sema: Sema
    /* 优化等级：0=关 / 1=基础 / 2=默认 / 3=激进 / 4=体积优先（-Os） */
    var level: int = 2
    var do_fold: bool = true      /* 常量折叠 / 代数化简 / 字面量拼接 / 常量分支 */
    var do_prop: bool = true      /* 局部常量传播 */
    var do_dead: bool = true      /* 死代码消除 */
    var do_strength: bool = true   /* 强度削弱（2 的幂乘除模） */
    var do_inline: bool = true     /* inline 调用点展开 */
    var no_inline: bool = false    /* 本次遍历禁止内联（内部调度用） */
    var max_inl: int = 6
    var n_fold: int = 0
    var n_alg: int = 0
    var n_branch: int = 0
    var n_cat: int = 0
    var n_inline: int = 0
    var n_prop: int = 0
    var n_dead: int = 0
    var n_strength: int = 0
    /* 内联嵌套深度上限，避免递归函数互相展开导致代码爆炸 */
    var inl_depth: int = 0
    /* 常量传播表（sym ↔ 常量节点），按 block 作用域进出 */
    var cp_syms: Vector<Sym>
    var cp_vals: Vector<Node>
    /* 写入/读取统计表（每个函数重算） */
    var st_syms: Vector<Sym>
    var st_w: Vector<int>
    var st_r: Vector<int>

    init(s: Sema, lv: int) {
        this.sema = s
        this.level = lv
        this.cp_syms = []
        this.cp_vals = []
        this.st_syms = []
        this.st_w = []
        this.st_r = []
        this.do_fold = lv > 0
        this.do_dead = lv > 0
        this.do_prop = lv >= 2
        this.do_strength = lv == 2 || lv == 3
        this.do_inline = lv >= 2
        if lv == 3 {
            this.max_inl = 12
        }
        if lv == 4 {
            this.max_inl = 1
            this.do_strength = false
        }
    }

    stats(): string {
        return "折叠 " + (string)this.n_fold + " 处，化简 " + (string)this.n_alg +
               " 处，常量分支 " + (string)this.n_branch + " 处，字面量拼接 " +
               (string)this.n_cat + " 处，常量传播 " + (string)this.n_prop +
               " 处，死代码 " + (string)this.n_dead + " 处，强度削弱 " +
               (string)this.n_strength + " 处，内联 " + (string)this.n_inline + " 处"
    }

    /* ------------------------------------------------------------ 管线
     * 按 pass 顺序执行（每一遍只做一类变换，便于按等级开关）：
     *   1) 折叠/化简/常量分支/强度削弱
     *   2) 局部常量传播 → 再折一遍（传播出来的常量可能触发新折叠）
     *   3) 死代码消除
     *   4) inline 展开（展开后再折叠） */

    optimize(): void {
        this.no_inline = true
        if this.do_fold || this.do_strength {
            this.visitAll()
        }
        if this.do_prop {
            this.passProp()
            if this.do_fold {
                this.visitAll()
            }
        }
        if this.do_dead {
            this.passDead()
        }
        if this.do_inline {
            this.no_inline = false
            this.visitAll()
        }
    }

    /* 遍历全部函数/方法/测试块体与全局初始化表达式（表达式级 pass 共用） */
    visitAll(): void {
        for f in this.sema.funcs {
            if f.decl == nil {
                continue
            }
            for p in f.decl.params {
                if p.a != nil {
                    p.a = this.expr(p.a)
                }
            }
            if f.decl.a != nil {
                this.block(f.decl.a)
            }
        }
        for kc in this.sema.classes {
            for m in kc.methods {
                if m.decl == nil {
                    continue
                }
                for p2 in m.decl.params {
                    if p2.a != nil {
                        p2.a = this.expr(p2.a)
                    }
                }
                if m.decl.a != nil {
                    this.block(m.decl.a)
                }
            }
        }
        for d in this.sema.prog.kids {
            if d.kind == "test" && d.a != nil {
                this.block(d.a)
            }
            if d.kind == "global" && d.a != nil {
                d.a = this.expr(d.a)
            }
        }
    }

    /* ------------------------------------------------------------ pass 2：局部常量传播
     * 只传播「本函数内只被赋值一次（声明即初始化）、初值是整型/布尔字面量」的局部变量：
     * 这类变量的值在整个生存期不变，替换成常量不会改变语义。
     * 循环内的声明也安全（每次迭代都重新初始化）。 */

    passProp(): void {
        for f in this.sema.funcs {
            if f.decl != nil && f.decl.a != nil {
                this.propFn(f.decl.a)
            }
        }
        for kc in this.sema.classes {
            for m in kc.methods {
                if m.decl != nil && m.decl.a != nil {
                    this.propFn(m.decl.a)
                }
            }
        }
        for d in this.sema.prog.kids {
            if d.kind == "test" && d.a != nil {
                this.propFn(d.a)
            }
        }
    }

    propFn(body: Node): void {
        this.statScan(body)
        this.cp_syms = []
        this.cp_vals = []
        this.propBlock(body)
    }

    propBlock(b: Node): void {
        var mark = this.cp_syms.length
        var i = 0
        while i < b.kids.length {
            var s = b.kids[i]
            this.propStmt(s)
            if s.kind == "var" && s.sym != nil && s.a != nil &&
               s.sym.kind == "var" && this.stGet(this.st_w, s.sym) == 0 &&
               (s.a.kind == "int" || s.a.kind == "bool") &&
               this.lookupConst(s.sym) == nil {
                this.cp_syms.add(s.sym)
                this.cp_vals.add(s.a)
            }
            i += 1
        }
        while this.cp_syms.length > mark {
            this.cp_syms.remove(this.cp_syms.length - 1)
            this.cp_vals.remove(this.cp_vals.length - 1)
        }
    }

    propStmt(s: Node): void {
        if s == nil {
            return
        }
        var k = s.kind
        if k == "block" {
            this.propBlock(s)
            return
        }
        if k == "var" {
            s.a = this.substReads(s.a)
            return
        }
        if k == "exprstmt" {
            if s.a != nil {
                if s.a.kind == "assign" {
                    this.propAssign(s.a)
                } else {
                    s.a = this.substReads(s.a)
                }
            }
            return
        }
        if k == "if" {
            s.a = this.substReads(s.a)
            if s.b != nil {
                this.propBlock(s.b)
            }
            if s.c != nil {
                if s.c.kind == "if" {
                    this.propStmt(s.c)
                } else {
                    this.propBlock(s.c)
                }
            }
            return
        }
        if k == "while" {
            s.a = this.substReads(s.a)
            if s.b != nil {
                this.propBlock(s.b)
            }
            return
        }
        if k == "for" {
            if s.a != nil {
                if s.a.kind == "var" || s.a.kind == "exprstmt" {
                    this.propStmt(s.a)
                } else {
                    s.a = this.substReads(s.a)
                }
            }
            s.b = this.substReads(s.b)
            if s.c != nil {
                if s.c.kind == "assign" {
                    this.propAssign(s.c)
                } else {
                    s.c = this.substReads(s.c)
                }
            }
            if s.d != nil {
                this.propBlock(s.d)
            }
            return
        }
        if k == "foreach" {
            s.a = this.substReads(s.a)
            if s.b != nil {
                this.propBlock(s.b)
            }
            return
        }
        if k == "switch" {
            s.a = this.substReads(s.a)
            for c in s.kids {
                var vi = 0
                while vi < c.kids.length {
                    c.kids[vi] = this.substReads(c.kids[vi])
                    vi += 1
                }
                var si = 0
                while si < c.params.length {
                    c.params[si] = this.propStmtRet(c.params[si])
                    si += 1
                }
            }
            return
        }
        if k == "return" || k == "throw" {
            s.a = this.substReads(s.a)
            return
        }
        if k == "using" {
            s.a = this.substReads(s.a)
            if s.b != nil {
                this.propBlock(s.b)
            }
            return
        }
        if k == "defer" {
            this.propStmt(s.a)
        }
    }

    propStmtRet(s: Node): Node {
        this.propStmt(s)
        return s
    }

    propAssign(e: Node): void {
        e.a = this.substTarget(e.a)
        e.b = this.substReads(e.b)
    }

    /* 读取位置：命中常量表就换成常量克隆 */
    substReads(n: Node): Node {
        if n == nil {
            return nil
        }
        var k = n.kind
        if k == "ident" {
            var v = this.lookupConst(n.sym)
            if v != nil {
                this.n_prop += 1
                return this.cloneExpr(v)
            }
            return n
        }
        if k == "assign" {
            n.a = this.substTarget(n.a)
            n.b = this.substReads(n.b)
            return n
        }
        if k == "preinc" || k == "postinc" {
            n.a = this.substTarget(n.a)
            return n
        }
        /* 取地址/解引用：内部不做替换（地址语义不能被常量传播改写） */
        if k == "addrof" || k == "deref" {
            return n
        }
        n.a = this.substReads(n.a)
        n.b = this.substReads(n.b)
        n.c = this.substReads(n.c)
        n.d = this.substReads(n.d)
        var i = 0
        while i < n.kids.length {
            n.kids[i] = this.substReads(n.kids[i])
            i += 1
        }
        var j = 0
        while j < n.params.length {
            n.params[j] = this.substReads(n.params[j])
            j += 1
        }
        return n
    }

    /* 写入目标：ident 本身不替换，只替换下标/成员里的子表达式 */
    substTarget(n: Node): Node {
        if n == nil {
            return nil
        }
        if n.kind == "ident" {
            return n
        }
        if n.kind == "index" {
            n.a = this.substReads(n.a)
            n.b = this.substReads(n.b)
            return n
        }
        if n.kind == "member" {
            n.a = this.substReads(n.a)
            return n
        }
        return this.substReads(n)
    }

    lookupConst(s: Sym): Node {
        if s == nil {
            return nil
        }
        var i = 0
        while i < this.cp_syms.length {
            if this.cp_syms[i] == s {
                return this.cp_vals[i]
            }
            i += 1
        }
        return nil
    }

    /* ------------------------------------------------------------ pass 3：死代码消除
     * 依赖 statScan 统计的"符号读取次数"：
     *   - 从未被读取的局部变量声明（初值无副作用）→ 删除
     *   - 纯表达式语句（如 `x * 2` 这样的孤立表达式）→ 删除
     *   - 两个分支都空的 if（条件无副作用）→ 删除 */

    passDead(): void {
        for f in this.sema.funcs {
            if f.decl != nil && f.decl.a != nil {
                this.deadFn(f.decl.a)
            }
        }
        for kc in this.sema.classes {
            for m in kc.methods {
                if m.decl != nil && m.decl.a != nil {
                    this.deadFn(m.decl.a)
                }
            }
        }
        for d in this.sema.prog.kids {
            if d.kind == "test" && d.a != nil {
                this.deadFn(d.a)
            }
        }
    }

    deadFn(body: Node): void {
        this.statScan(body)
        this.deadBlock(body)
    }

    deadBlock(b: Node): void {
        var i = 0
        while i < b.kids.length {
            this.deadSub(b.kids[i])
            i += 1
        }
        var out: Vector<Node> = []
        for s in b.kids {
            if s.kind == "var" && s.sym != nil && s.sym.kind == "var" &&
               this.stGet(this.st_r, s.sym) == 0 && this.pure(s.a) {
                this.n_dead += 1
                continue
            }
            if s.kind == "exprstmt" && s.a != nil && this.pure(s.a) {
                this.n_dead += 1
                continue
            }
            if s.kind == "if" && this.pure(s.a) && this.isEmptyBlock(s.b) &&
               (s.c == nil || this.isEmptyBlock(s.c)) {
                this.n_dead += 1
                continue
            }
            out.add(s)
        }
        b.kids = out
    }

    /* 递归处理子块（switch 的 case 体不是 block 节点，这里只递归不求删） */
    deadSub(s: Node): void {
        if s == nil {
            return
        }
        var k = s.kind
        if k == "block" {
            this.deadBlock(s)
            return
        }
        if k == "if" {
            if s.b != nil {
                this.deadBlock(s.b)
            }
            if s.c != nil {
                if s.c.kind == "if" {
                    this.deadSub(s.c)
                } else {
                    this.deadBlock(s.c)
                }
            }
            return
        }
        if k == "while" && s.b != nil {
            this.deadBlock(s.b)
            return
        }
        if k == "for" && s.d != nil {
            this.deadBlock(s.d)
            return
        }
        if k == "foreach" && s.b != nil {
            this.deadBlock(s.b)
            return
        }
        if k == "using" && s.b != nil {
            this.deadBlock(s.b)
        }
    }

    isEmptyBlock(n: Node): bool {
        if n == nil {
            return true
        }
        return n.kind == "block" && n.kids.length == 0
    }

    /* ------------------------------------------------------------ 符号读写统计 */

    statScan(body: Node): void {
        this.st_syms = []
        this.st_w = []
        this.st_r = []
        this.statWalk(body)
    }

    statWalk(n: Node): void {
        if n == nil {
            return
        }
        var k = n.kind
        if k == "ident" {
            if n.sym != nil {
                this.stAddRead(n.sym)
            }
            return
        }
        if k == "assign" {
            if n.a != nil && n.a.kind == "ident" && n.a.sym != nil {
                this.stAddWrite(n.a.sym)
            } else {
                this.statWalk(n.a)
            }
            this.statWalk(n.b)
            return
        }
        if k == "preinc" || k == "postinc" {
            if n.a != nil && n.a.kind == "ident" && n.a.sym != nil {
                this.stAddWrite(n.a.sym)
            } else {
                this.statWalk(n.a)
            }
            return
        }
        /* 取地址：变量可能通过指针被改写，既算读也算写（阻止常量传播与死代码删除） */
        if k == "addrof" {
            if n.a != nil && n.a.kind == "ident" && n.a.sym != nil {
                this.stAddRead(n.a.sym)
                this.stAddWrite(n.a.sym)
                return
            }
            this.statWalk(n.a)
            return
        }
        if k == "foreach" {
            if n.sym != nil {
                /* 循环变量每轮都要赋值，视为多次写入 */
                this.stAddWrite(n.sym)
                this.stAddWrite(n.sym)
            }
            this.statWalk(n.a)
            this.statWalk(n.b)
            return
        }
        this.statWalk(n.a)
        this.statWalk(n.b)
        this.statWalk(n.c)
        this.statWalk(n.d)
        for kk in n.kids {
            this.statWalk(kk)
        }
        for pp in n.params {
            this.statWalk(pp)
        }
    }

    stIndex(s: Sym): int {
        var i = 0
        while i < this.st_syms.length {
            if this.st_syms[i] == s {
                return i
            }
            i += 1
        }
        return -1
    }

    stAddRead(s: Sym): void {
        var i = this.stIndex(s)
        if i < 0 {
            this.st_syms.add(s)
            this.st_w.add(0)
            this.st_r.add(1)
            return
        }
        this.st_r[i] = this.st_r[i] + 1
    }

    stAddWrite(s: Sym): void {
        var i = this.stIndex(s)
        if i < 0 {
            this.st_syms.add(s)
            this.st_w.add(1)
            this.st_r.add(0)
            return
        }
        this.st_w[i] = this.st_w[i] + 1
    }

    stGet(arr: Vector<int>, s: Sym): int {
        var i = this.stIndex(s)
        if i < 0 {
            return 0
        }
        return arr[i]
    }

    /* ------------------------------------------------------------ 语句 */

    block(b: Node): void {
        var i = 0
        while i < b.kids.length {
            b.kids[i] = this.stmt(b.kids[i])
            i += 1
        }
    }

    stmt(n: Node): Node {
        if n == nil {
            return n
        }
        var k = n.kind
        if k == "var" {
            if n.a != nil {
                n.a = this.expr(n.a)
            }
            return n
        }
        if k == "block" {
            this.block(n)
            return n
        }
        if k == "exprstmt" {
            if n.a != nil {
                if n.a.kind == "assign" {
                    this.expr(n.a)
                } else {
                    n.a = this.expr(n.a)
                }
            }
            return n
        }
        if k == "if" {
            return this.stmtIf(n)
        }
        if k == "while" {
            n.a = this.expr(n.a)
            if n.b != nil {
                this.block(n.b)
            }
            if n.a != nil && n.a.kind == "bool" && !n.a.flag {
                this.n_branch += 1
                return this.emptyBlock()
            }
            return n
        }
        if k == "for" {
            if n.a != nil {
                if n.a.kind == "var" || n.a.kind == "exprstmt" {
                    this.stmt(n.a)
                } else {
                    n.a = this.expr(n.a)
                }
            }
            if n.b != nil {
                n.b = this.expr(n.b)
            }
            if n.c != nil {
                if n.c.kind == "assign" {
                    this.expr(n.c)
                } else {
                    n.c = this.expr(n.c)
                }
            }
            if n.d != nil {
                this.block(n.d)
            }
            return n
        }
        if k == "foreach" {
            if n.a != nil {
                n.a = this.expr(n.a)
            }
            if n.b != nil {
                this.block(n.b)
            }
            return n
        }
        if k == "switch" {
            if n.a != nil {
                n.a = this.expr(n.a)
            }
            for c in n.kids {
                var ci = 0
                while ci < c.kids.length {
                    c.kids[ci] = this.expr(c.kids[ci])
                    ci += 1
                }
                var si = 0
                while si < c.params.length {
                    c.params[si] = this.stmt(c.params[si])
                    si += 1
                }
            }
            return n
        }
        if k == "using" {
            if n.a != nil {
                n.a = this.expr(n.a)
            }
            if n.b != nil {
                this.block(n.b)
            }
            return n
        }
        if k == "return" || k == "throw" {
            if n.a != nil {
                n.a = this.expr(n.a)
            }
            return n
        }
        if k == "defer" {
            if n.a != nil {
                n.a = this.stmt(n.a)
            }
            return n
        }
        return n
    }

    stmtIf(n: Node): Node {
        n.a = this.expr(n.a)
        if n.a != nil && n.a.kind == "bool" && n.a.ty != nil && n.a.ty.kind == "bool" {
            this.n_branch += 1
            if n.a.flag {
                if n.b != nil {
                    this.block(n.b)
                }
                return this.asBlock(n.b)
            }
            if n.c == nil {
                return this.emptyBlock()
            }
            if n.c.kind == "if" {
                return this.stmtIf(n.c)
            }
            this.block(n.c)
            return this.asBlock(n.c)
        }
        if n.b != nil {
            this.block(n.b)
        }
        if n.c != nil {
            if n.c.kind == "if" {
                n.c = this.stmtIf(n.c)
            } else {
                this.block(n.c)
            }
        }
        return n
    }

    /* 分支体统一成 block 语句（if 的 then/else 在语法树里本来就是 block） */
    asBlock(b: Node): Node {
        if b == nil {
            return this.emptyBlock()
        }
        if b.kind == "block" {
            return b
        }
        var nb = this.emptyBlock()
        nb.kids.add(b)
        return nb
    }

    emptyBlock(): Node {
        return new Node("block", 0, 0)
    }

    /* ------------------------------------------------------------ 表达式 */

    expr(n: Node): Node {
        if n == nil {
            return n
        }
        var k = n.kind
        if k == "binary" {
            n.a = this.expr(n.a)
            n.b = this.expr(n.b)
            return this.foldBinary(n)
        }
        if k == "unary" {
            n.a = this.expr(n.a)
            return this.foldUnary(n)
        }
        if k == "ternary" {
            n.a = this.expr(n.a)
            n.b = this.expr(n.b)
            n.c = this.expr(n.c)
            if n.a != nil && n.a.kind == "bool" && n.ty != nil && n.b != nil &&
               n.c != nil && n.b.ty != nil && n.c.ty != nil &&
               n.b.ty.kind == n.c.ty.kind {
                this.n_branch += 1
                if n.a.flag {
                    return n.b
                }
                return n.c
            }
            return n
        }
        if k == "assign" || k == "preinc" || k == "postinc" {
            n.a = this.expr(n.a)
            if k == "assign" {
                n.b = this.expr(n.b)
            }
            return n
        }
        if k == "call" {
            n.a = this.expr(n.a)
            var ci = 0
            while ci < n.params.length {
                n.params[ci] = this.expr(n.params[ci])
                ci += 1
            }
            var inl = this.tryInline(n)
            if inl != nil {
                return this.expr(inl)
            }
            return n
        }
        if k == "new" {
            var ni = 0
            while ni < n.params.length {
                n.params[ni] = this.expr(n.params[ni])
                ni += 1
            }
            return n
        }
        if k == "arraylit" || k == "maplit" {
            var ki = 0
            while ki < n.kids.length {
                n.kids[ki] = this.expr(n.kids[ki])
                ki += 1
            }
            return n
        }
        if k == "index" {
            n.a = this.expr(n.a)
            n.b = this.expr(n.b)
            return n
        }
        if k == "addrof" || k == "deref" {
            return n
        }
        if k == "member" || k == "cast" || k == "is" || k == "as" {
            n.a = this.expr(n.a)
            return n
        }
        return n
    }

    foldUnary(n: Node): Node {
        var a = n.a
        if a == nil {
            return n
        }
        var rt = n.ty
        if n.op == "!" {
            if a.kind == "bool" && rt != nil && rt.kind == "bool" {
                this.n_fold += 1
                return this.litBool(!a.flag, rt)
            }
            if a.kind == "int" {
                this.n_fold += 1
                return this.litBool(a.ival == 0, rt)
            }
            if a.kind == "unary" && a.op == "!" && a.a != nil && a.a.ty != nil &&
               a.a.ty.kind == "bool" {
                this.n_alg += 1
                return a.a
            }
        }
        if n.op == "-" {
            if a.kind == "int" && rt != nil && rt.kind == "int" && this.small(a.ival) {
                this.n_fold += 1
                return this.litInt(0 - a.ival, rt)
            }
            if a.kind == "unary" && a.op == "-" && a.a != nil {
                this.n_alg += 1
                return a.a
            }
        }
        if n.op == "~" && a.kind == "int" && rt != nil && rt.kind == "int" {
            this.n_fold += 1
            return this.litInt(0 - a.ival - 1, rt)
        }
        return n
    }

    foldBinary(n: Node): Node {
        var a = n.a
        var b = n.b
        if a == nil || b == nil {
            return n
        }
        var op = n.op
        var rt = n.ty
        if rt != nil && rt.kind == "int" && a.kind == "int" && b.kind == "int" {
            var x = a.ival
            var y = b.ival
            if op == "+" && this.small(x) && this.small(y) {
                this.n_fold += 1
                return this.litInt(x + y, rt)
            }
            if op == "-" && this.small(x) && this.small(y) {
                this.n_fold += 1
                return this.litInt(x - y, rt)
            }
            if op == "*" && this.small(x) && this.small(y) {
                this.n_fold += 1
                return this.litInt(x * y, rt)
            }
            if op == "/" && y != 0 && y != 0 - 1 && this.small(x) && this.small(y) {
                this.n_fold += 1
                return this.litInt(x / y, rt)
            }
            if op == "%" && y != 0 && y != 0 - 1 && this.small(x) && this.small(y) {
                this.n_fold += 1
                return this.litInt(x - (x / y) * y, rt)
            }
            if op == "&" {
                this.n_fold += 1
                return this.litInt(x & y, rt)
            }
            if op == "|" {
                this.n_fold += 1
                return this.litInt(x | y, rt)
            }
            if op == "^" {
                this.n_fold += 1
                return this.litInt(x ^ y, rt)
            }
            if op == "<<" && y >= 0 && y < 64 {
                this.n_fold += 1
                return this.litInt(x << y, rt)
            }
            if op == ">>" && y >= 0 && y < 64 {
                this.n_fold += 1
                return this.litInt(x >> y, rt)
            }
        }
        if rt != nil && rt.kind == "bool" && a.kind == "int" && b.kind == "int" {
            var x2 = a.ival
            var y2 = b.ival
            if op == "==" {
                this.n_fold += 1
                return this.litBool(x2 == y2, rt)
            }
            if op == "!=" {
                this.n_fold += 1
                return this.litBool(x2 != y2, rt)
            }
            if op == "<" {
                this.n_fold += 1
                return this.litBool(x2 < y2, rt)
            }
            if op == "<=" {
                this.n_fold += 1
                return this.litBool(x2 <= y2, rt)
            }
            if op == ">" {
                this.n_fold += 1
                return this.litBool(x2 > y2, rt)
            }
            if op == ">=" {
                this.n_fold += 1
                return this.litBool(x2 >= y2, rt)
            }
        }
        if rt != nil && rt.kind == "bool" && a.kind == "bool" && b.kind == "bool" {
            var p = a.flag
            var q = b.flag
            if op == "&&" {
                this.n_fold += 1
                return this.litBool(p && q, rt)
            }
            if op == "||" {
                this.n_fold += 1
                return this.litBool(p || q, rt)
            }
            if op == "==" {
                this.n_fold += 1
                return this.litBool(p == q, rt)
            }
            if op == "!=" {
                this.n_fold += 1
                return this.litBool(p != q, rt)
            }
        }
        /* 字符串字面量拼接：内容在编译期就确定，没必要运行期再分配 */
        if op == "+" && a.kind == "string" && b.kind == "string" && rt != nil &&
           rt.kind == "string" {
            this.n_cat += 1
            var s = new Node("string", n.line, n.col)
            s.text = a.text + b.text
            s.ty = rt
            return s
        }
        /* 强度削弱：x * 2^k → x << k（求值次数不变，安全） */
        if this.do_strength && rt != nil && rt.kind == "int" && op == "*" &&
           a.ty != nil && a.ty.kind == "int" &&
           b.kind == "int" && b.ival > 1 && this.isPow2(b.ival) {
            this.n_strength += 1
            return this.mkBin("<<", a, this.litInt(this.log2(b.ival), rt), rt)
        }
        /* x / 2^k、x % 2^k → 移位 + 符号修正（要求 x 可以安全重复求值）：
         *   q = (x + ((x >> 63) & (d-1))) >> k
         *   r = x - (q << k)                                        */
        if this.do_strength && rt != nil && rt.kind == "int" &&
           a.ty != nil && a.ty.kind == "int" &&
           (op == "/" || op == "%") && b.kind == "int" && b.ival > 1 &&
           this.isPow2(b.ival) && this.simpleArg(a) {
            var dv = b.ival
            var kk = this.log2(dv)
            var sh = this.mkBin(">>", this.cloneExpr(a), this.litInt(63, rt), rt)
            var adj = this.mkBin("&", sh, this.litInt(dv - 1, rt), rt)
            var sum = this.mkBin("+", this.cloneExpr(a), adj, rt)
            var q = this.mkBin(">>", sum, this.litInt(kk, rt), rt)
            this.n_strength += 1
            if op == "/" {
                return q
            }
            return this.mkBin("-", a, this.mkBin("<<", q, this.litInt(kk, rt), rt), rt)
        }
        /* 代数化简：只动「另一侧是常量」的形状，保持求值顺序与副作用 */
        if op == "+" {
            if this.isZeroInt(b) {
                this.n_alg += 1
                return a
            }
            if this.isZeroInt(a) {
                this.n_alg += 1
                return b
            }
        }
        if op == "-" && this.isZeroInt(b) {
            this.n_alg += 1
            return a
        }
        if op == "*" {
            if this.isOneInt(a) {
                this.n_alg += 1
                return b
            }
            if this.isOneInt(b) {
                this.n_alg += 1
                return a
            }
            if this.isZeroInt(a) && this.pure(b) {
                this.n_alg += 1
                return a
            }
            if this.isZeroInt(b) && this.pure(a) {
                this.n_alg += 1
                return b
            }
        }
        if op == "/" && this.isOneInt(b) {
            this.n_alg += 1
            return a
        }
        if op == "&" && this.isZeroInt(b) && this.pure(a) {
            this.n_alg += 1
            return b
        }
        if op == "|" || op == "^" {
            if this.isZeroInt(b) {
                this.n_alg += 1
                return a
            }
            if this.isZeroInt(a) {
                this.n_alg += 1
                return b
            }
        }
        if (op == "<<" || op == ">>") && this.isZeroInt(b) {
            this.n_alg += 1
            return a
        }
        return n
    }

    /* ------------------------------------------------------------ 内联
     * 只展开「标了 inline + 函数体恰好一条 return <表达式>」的顶层函数：
     * 形参在表达式里的引用被实参表达式替换，因此不需要新的栈槽，
     * 也不需要处理 return/break（体内没有语句级结构）。
     * 形参出现多次时要求实参无副作用，否则放弃内联，保持"只求值一次"。 */

    tryInline(n: Node): Node {
        if this.no_inline || this.inl_depth >= this.max_inl {
            return nil
        }
        var s = n.sym
        if s == nil || s.kind != "func" || n.a == nil || n.a.kind != "ident" {
            return nil
        }
        if s.decl == nil || !s.decl.inline_hint {
            return nil
        }
        if s.decl.tparams.length > 0 {
            return nil
        }
        var body = s.decl.a
        if body == nil || body.kids.length != 1 {
            return nil
        }
        var ret = body.kids[0]
        if ret.kind != "return" || ret.a == nil {
            return nil
        }
        if n.params.length != s.decl.params.length {
            return nil
        }
        if this.hasThis(ret.a) {
            return nil
        }
        /* 先全部检查，确认可替换再动手 */
        var pi = 0
        while pi < n.params.length {
            var ps = s.decl.params[pi].sym
            if ps == nil {
                return nil
            }
            var cnt = this.countIdent(ret.a, ps)
            if cnt > 0 {
                if ps.ty == nil || n.params[pi].ty == nil ||
                   ps.ty.kind != n.params[pi].ty.kind {
                    return nil
                }
                var kd = ps.ty.kind
                if kd == "gen" || kd == "tparam" || kd == "void" {
                    return nil
                }
                if cnt > 1 && !this.simpleArg(n.params[pi]) {
                    return nil
                }
            }
            pi += 1
        }
        this.inl_depth += 1
        var e = this.cloneExpr(ret.a)
        var qi = 0
        while qi < n.params.length {
            var ps2 = s.decl.params[qi].sym
            var cnt2 = this.countIdent(e, ps2)
            var direct = cnt2 == 1
            var kj = 0
            while kj < cnt2 {
                e = this.bindOnce(e, ps2, n.params[qi], direct)
                kj += 1
            }
            qi += 1
        }
        this.inl_depth -= 1
        this.n_inline += 1
        e.ty = n.ty
        return e
    }

    /* 把首个引用 ps 的 ident 换成实参（只有一次出现时直接复用实参节点） */
    bindOnce(n: Node, ps: Sym, arg: Node, direct: bool): Node {
        if n == nil {
            return nil
        }
        if n.kind == "ident" && n.sym == ps {
            if direct {
                return arg
            }
            return this.cloneExpr(arg)
        }
        n.a = this.bindOnce(n.a, ps, arg, direct)
        n.b = this.bindOnce(n.b, ps, arg, direct)
        n.c = this.bindOnce(n.c, ps, arg, direct)
        n.d = this.bindOnce(n.d, ps, arg, direct)
        var i = 0
        while i < n.kids.length {
            n.kids[i] = this.bindOnce(n.kids[i], ps, arg, direct)
            i += 1
        }
        var j = 0
        while j < n.params.length {
            n.params[j] = this.bindOnce(n.params[j], ps, arg, direct)
            j += 1
        }
        return n
    }

    /* 表达式树深拷贝（保留 sym/ty，内联后仍指向同一批符号） */
    cloneExpr(n: Node): Node {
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
        c.pkg = n.pkg
        c.ty = n.ty
        c.sym = n.sym
        c.slot = n.slot
        c.extra = n.extra
        c.tref = n.tref
        c.tparams = n.tparams
        c.ptys = n.ptys
        c.a = this.cloneExpr(n.a)
        c.b = this.cloneExpr(n.b)
        c.c = this.cloneExpr(n.c)
        c.d = this.cloneExpr(n.d)
        var i = 0
        while i < n.kids.length {
            c.kids.add(this.cloneExpr(n.kids[i]))
            i += 1
        }
        var j = 0
        while j < n.params.length {
            c.params.add(this.cloneExpr(n.params[j]))
            j += 1
        }
        return c
    }

    hasThis(n: Node): bool {
        if n == nil {
            return false
        }
        if n.kind == "this" || n.kind == "super" {
            return true
        }
        if this.hasThis(n.a) || this.hasThis(n.b) || this.hasThis(n.c) || this.hasThis(n.d) {
            return true
        }
        for k in n.kids {
            if this.hasThis(k) {
                return true
            }
        }
        for p in n.params {
            if this.hasThis(p) {
                return true
            }
        }
        return false
    }

    countIdent(n: Node, ps: Sym): int {
        if n == nil {
            return 0
        }
        var c = 0
        if n.kind == "ident" && n.sym == ps {
            c = 1
        }
        c += this.countIdent(n.a, ps)
        c += this.countIdent(n.b, ps)
        c += this.countIdent(n.c, ps)
        c += this.countIdent(n.d, ps)
        for k in n.kids {
            c += this.countIdent(k, ps)
        }
        for p in n.params {
            c += this.countIdent(p, ps)
        }
        return c
    }

    /* ------------------------------------------------------------ 辅助 */

    /* 构造二元运算节点（强度削弱用） */
    mkBin(op: string, l: Node, r: Node, ty: T): Node {
        var n = new Node("binary", 0, 0)
        n.op = op
        n.a = l
        n.b = r
        n.ty = ty
        return n
    }

    isPow2(v: int): bool {
        if v <= 0 {
            return false
        }
        return (v & (v - 1)) == 0
    }

    log2(v: int): int {
        var k = 0
        var x = v
        while x > 1 {
            x = x >> 1
            k += 1
        }
        return k
    }

    litInt(v: int, ty: T): Node {
        var n = new Node("int", 0, 0)
        n.ival = v
        n.ty = ty
        return n
    }

    litBool(v: bool, ty: T): Node {
        var n = new Node("bool", 0, 0)
        n.flag = v
        n.ty = ty
        return n
    }

    /* 折叠安全区：|v| < 2^30，保证 + - * 不会越过 64 位整数范围 */
    small(v: int): bool {
        return v > 0 - 1073741824 && v < 1073741824
    }

    isZeroInt(n: Node): bool {
        return n != nil && n.kind == "int" && n.ival == 0
    }

    isOneInt(n: Node): bool {
        return n != nil && n.kind == "int" && n.ival == 1
    }

    /* 可以被重复求值的实参：字面量与简单变量（成员读取可能有别名问题，不算） */
    simpleArg(n: Node): bool {
        if n == nil {
            return true
        }
        var k = n.kind
        return k == "int" || k == "float" || k == "bool" || k == "string" ||
               k == "nil" || k == "ident" || k == "this" || k == "enumref"
    }

    /* 无副作用的表达式：删除它的求值不改变程序行为 */
    pure(n: Node): bool {
        if n == nil {
            return true
        }
        var k = n.kind
        if k == "int" || k == "float" || k == "bool" || k == "string" || k == "nil" {
            return true
        }
        if k == "ident" || k == "this" || k == "enumref" {
            return true
        }
        if k == "unary" {
            return this.pure(n.a)
        }
        if k == "binary" {
            return this.pure(n.a) && this.pure(n.b)
        }
        if k == "cast" {
            return this.pure(n.a)
        }
        if k == "member" {
            return this.pure(n.a)
        }
        return false
    }
}
