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
    var n_fold: int = 0
    var n_alg: int = 0
    var n_branch: int = 0
    var n_cat: int = 0

    init(s: Sema) {
        this.sema = s
    }

    stats(): string {
        return "折叠 " + (string)this.n_fold + " 处，化简 " + (string)this.n_alg +
               " 处，常量分支 " + (string)this.n_branch + " 处，字面量拼接 " +
               (string)this.n_cat + " 处"
    }

    /* 遍历全部函数/方法/测试块体与全局初始化表达式 */
    optimize(): void {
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

    /* ------------------------------------------------------------ 辅助 */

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
