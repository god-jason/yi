// ============================================================================
// YI 正式编译器 —— 抽象语法树与递归下降解析器
//
// 语法覆盖（与 examples/、modules/、compiler/ 自身使用的子集一致）：
//   声明：function / class / interface / struct / enum / alias / test "..." { }
//   成员：var / const / static var / init / 方法 / override / get / set / private
//   泛型：class Box<T> / function f<T>(...) / where T: I / @meta 注解
//   语句：var / if / while / for(C 风格) / for in / switch / return / break /
//         continue / defer / using / try-catch-finally / throw / unsafe / 块
//   表达式：算术/比较/逻辑/位运算、三元、成员、下标、调用、new、
//          数组字面量、映射字面量、(T) 强转、as / is、lambda、await、this、nil
//   类型：基本类型、泛型、function(A): R、Ptr<T>/&T、T[] / T[N] 原生数组
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

class TypeRef {
    var name: string = ""
    var args: Vector<TypeRef>
    /* 固定长度数组 T[N] 的 N */
    var count: int = 0
    /* 是否写了 [N] 后缀（区分 T[0] 与没有后缀） */
    var hasLen: bool = false
    /* 泛型单态化：直接绑定的已解析类型（非 nil 时 resolveType 直接用） */
    var rt: T

    init(name: string) {
        this.name = name
        this.args = []
        this.count = 0
        this.hasLen = false
        this.rt = nil
    }

    isArray(): bool {
        return this.name == "Vector" || this.name == "List"
    }
}

class Node {
    var kind: string = ""
    var name: string = ""
    var op: string = ""
    var text: string = ""
    var ival: int = 0
    var fval: float = 0.0
    var flag: bool = false
    /* 声明带 export：可被其它包（modules/<包> 之间、用户程序）使用 */
    var exported: bool = false
    /* inline 标记：函数调用点由优化器展开（见 compiler/opt.y） */
    var inline_hint: bool = false
    var line: int = 0
    var col: int = 0
    /* 声明所属包（modules/<目录名>，runtime 与普通工程文件为空） */
    var pkg: string = ""

    var a: Node
    var b: Node
    var c: Node
    var d: Node
    var kids: Vector<Node>
    var params: Vector<Node>
    var tref: TypeRef
    // 语义分析结果
    var ty: T
    var sym: Sym
    var slot: int = 0
    var extra: int = 0
    /* 泛型：类型参数名（class 声明）与调用点实参类型（方法调用） */
    var tparams: Vector<string>
    var ptys: Vector<T>
    /* 泛型约束 where T: I（与 tparams 按下标对齐；无约束为空串） */
    var where_tps: Vector<string>
    var where_ifs: Vector<string>
    /* 固定长度数组的长度（T[N] 表达式级使用） */
    var count: int = 0
    /* 成员是否带 override 修饰符 */
    var ovr: bool = false
    /* async function：调用点创建任务（线程）运行 */
    var is_async: bool = false
    /* weak 引用：非拥有引用（不参与 deinit 归属） */
    var is_weak: bool = false
    /* 声明所在的源文件（调试信息用） */
    var src: string = ""
    /* private：仅当前文件（顶层声明）或当前类（成员）可见 */
    var priv: bool = false
    /* 注解：@meta 等（挂在声明上，语义阶段读取） */
    var annotations: Vector<string>

    init(kind: string, line: int, col: int) {
        this.kind = kind
        this.line = line
        this.col = col
        this.a = nil
        this.b = nil
        this.c = nil
        this.d = nil
        this.kids = []
        this.params = []
        this.tref = nil
        this.ty = nil
        this.sym = nil
        this.tparams = []
        this.ptys = []
        this.where_tps = nil
        this.where_ifs = nil
        this.count = 0
        this.inline_hint = false
        this.is_async = false
        this.is_weak = false
        this.priv = false
        this.annotations = []
    }
}

class Parser {
    var path: string = ""
    var toks: Vector<Token>
    var i: int = 0
    var bag: DiagBag
    var eof: Token
    var errors: int = 0
    /* 已读到 private，等下一个顶层声明挂上 */
    var pendingPriv: bool = false
    /* 已读到的注解，等下一个顶层声明挂上 */
    var pendingAnnots: Vector<string>

    init(path: string, toks: Vector<Token>, bag: DiagBag) {
        this.path = path
        this.toks = toks
        this.bag = bag
        this.i = 0
        this.eof = new Token(TokenKind.EOF, "", 0, 0)
        this.errors = 0
        this.pendingAnnots = []
    }

    atEnd(): bool {
        return this.i >= this.toks.length
    }

    tokAt(idx: int): Token {
        if idx < 0 || idx >= this.toks.length {
            return this.eof
        }
        return this.toks[idx]
    }

    cur(): Token {
        return this.tokAt(this.i)
    }

    nxt(): Token {
        return this.tokAt(this.i + 1)
    }

    peekTok(off: int): Token {
        return this.tokAt(this.i + off)
    }

    advance(): Token {
        var t = this.cur()
        this.i += 1
        return t
    }

    isEof(): bool {
        return this.cur().kind == TokenKind.EOF
    }

    isOp(s: string): bool {
        return this.cur().isOp(s)
    }

    isWord(s: string): bool {
        return this.cur().isWord(s)
    }

    isName(): bool {
        return this.cur().isName()
    }

    acceptOp(s: string): bool {
        if this.isOp(s) {
            this.i += 1
            return true
        }
        return false
    }

    acceptWord(s: string): bool {
        if this.isWord(s) {
            this.i += 1
            return true
        }
        return false
    }

    err(line: int, col: int, code: string, msg: string): void {
        this.bag.error(this.path, line, col, code, msg)
        this.errors += 1
    }

    errHere(msg: string): void {
        var t = this.cur()
        this.err(t.line, t.col, "P0001", msg)
    }

    unsupported(what: string): void {
        this.errHere(what + " 尚未在正式编译器中实现")
    }

    /* -------------------------------------------------------------- 工具 */

    skipToLineEnd(): void {
        if this.atEnd() {
            return
        }
        var ln = this.cur().line
        while !this.atEnd() {
            var t = this.cur()
            if t.line != ln || t.kind == TokenKind.EOF {
                return
            }
            this.i += 1
            if t.isOp(";") {
                return
            }
        }
    }

    /* 跳过一个平衡的 {...} 或 (...) */
    skipBalanced(open: string, close: string): void {
        var depth = 0
        while !this.atEnd() {
            var t = this.cur()
            if t.isOp(open) {
                depth += 1
            }
            if t.isOp(close) {
                depth -= 1
            }
            this.i += 1
            if depth <= 0 {
                return
            }
        }
    }

    expectName(what: string): string {
        if this.isName() {
            var t = this.advance()
            return t.text
        }
        this.errHere("期望" + what + "，实际是 '" + this.cur().text + "'")
        return ""
    }

    /* import ... from "路径" 的 from（不是关键字，按标识符文本匹配） */
    expectFrom(): void {
        if this.cur().isName() && this.cur().text == "from" {
            this.i += 1
            return
        }
        this.errHere("期望 'from'（import 语句）")
    }

    expectString(what: string): string {
        if this.cur().kind == TokenKind.STRING {
            return this.advance().text
        }
        this.errHere("期望字符串（" + what + "）")
        return ""
    }

    expectOp(s: string, what: string): void {
        if this.acceptOp(s) {
            return
        }
        this.errHere("期望 '" + s + "'（" + what + "），实际是 '" + this.cur().text + "'")
    }

    /* -------------------------------------------------------------- 类型 */

    parseType(): TypeRef {
        var text = ""
        /* 函数类型 function(A, B): R */
        if this.isWord("function") {
            this.i += 1
            var ftr = new TypeRef("function")
            if this.acceptOp("(") {
                while !this.atEnd() && !this.isOp(")") {
                    ftr.args.add(this.parseType())
                    if !this.acceptOp(",") {
                        break
                    }
                }
                this.acceptOp(")")
            }
            if this.acceptOp(":") {
                ftr.args.add(this.parseType())
            } else {
                ftr.args.add(new TypeRef("void"))
            }
            return ftr
        }
        /* 引用/指针类型 &T 等价于 Ptr<T> */
        if this.isOp("&") {
            this.i += 1
            var pt = new TypeRef("Ptr")
            pt.args.add(this.parseType())
            return pt
        }
        if this.isName() || this.isWord("void") {
            text = this.advance().text
            /* 模块限定的类型名：fs.File / crypto.Hash（包名只是定位用） */
            while this.isOp(".") && this.peekTok(1).isName() {
                this.i += 1
                text = text + "." + this.advance().text
            }
        } else {
            this.errHere("期望类型名")
            return new TypeRef("void")
        }
        var tr = new TypeRef(text)
        if this.isOp("<") {
            this.i += 1
            while !this.atEnd() && !this.isOp(">") {
                tr.args.add(this.parseType())
                if !this.acceptOp(",") {
                    break
                }
            }
            this.acceptOp(">")
        }
        /* 指针/固定长度数组后缀：T[] 为动态数组，T[N] 为定长数组 */
        while this.isOp("[") {
            this.i += 1
            if this.isOp("]") {
                this.i += 1
                tr.name = tr.name + "[]"
            } else if this.cur().kind == TokenKind.INT {
                var cnt = this.parseIntLiteral(this.advance().text)
                this.acceptOp("]")
                tr.count = cnt
                tr.hasLen = true
            } else {
                this.errHere("数组长度必须是编译期整型常量（运行期长度请写 new T[](n)）")
                while !this.atEnd() && !this.isOp("]") {
                    this.i += 1
                }
                this.acceptOp("]")
            }
        }
        return tr
    }

    /* ------------------------------------------------------------ 声明层 */

    parseProgram(): Node {
        var prog = new Node("program", 1, 1)
        while !this.atEnd() && !this.isEof() {
            if this.isOp(";") {
                this.i += 1
                continue
            }
            var d = this.parseTopDecl()
            if d != nil {
                d.src = this.path
                if this.pendingPriv {
                    d.priv = true
                    this.pendingPriv = false
                }
                for an in this.pendingAnnots {
                    d.annotations.add(an)
                }
                this.pendingAnnots = []
                prog.kids.add(d)
            } else {
                this.pendingPriv = false
                this.pendingAnnots = []
                this.skipToLineEnd()
            }
        }
        return prog
    }

    parseTopDecl(): Node {
        var t = this.cur()
        if t.kind == TokenKind.EOF {
            return nil
        }
        /* 注解：@meta / @deprecated ...（挂在紧随其后的声明上） */
        while this.isOp("@") {
            this.i += 1
            this.pendingAnnots.add(this.expectName("注解名"))
            if this.acceptOp("(") {
                /* 注解参数暂未使用：跳过到 ')' */
                var depth = 1
                while !this.atEnd() && depth > 0 {
                    if this.isOp(")") {
                        depth -= 1
                    }
                    this.i += 1
                }
            }
        }
        var exported = false
        if this.acceptWord("export") {
            exported = true
        }
        /* private：仅当前文件可见 */
        if this.acceptWord("private") {
            this.pendingPriv = true
        }
        /* async function f(...)：调用点起任务（线程）执行 */
        if this.isWord("async") && this.peekTok(1).isWord("function") {
            this.i += 1
            var af = this.parseFunction()
            af.is_async = true
            af.flag = exported
            af.exported = exported
            return af
        }
        if this.isWord("function") {
            var fn = this.parseFunction()
            fn.flag = exported
            fn.exported = exported
            return fn
        }
        /* inline function f(...)：调用点由优化器展开 */
        if this.isWord("inline") {
            this.i += 1
            if this.isWord("function") {
                var fn2 = this.parseFunction()
                fn2.flag = exported
                fn2.exported = exported
                fn2.inline_hint = true
                return fn2
            }
            var bad = new Node("function", t.line, t.col)
            this.errHere("inline 只能用于 function 声明")
            return bad
        }
        if this.isWord("class") {
            var cd = this.parseClass("class")
            cd.exported = exported
            return cd
        }
        if this.isWord("interface") {
            var idf = this.parseClass("interface")
            idf.exported = exported
            return idf
        }
        if this.isWord("struct") {
            /* struct 作为"字段公开的类"处理（与 class 同一套布局与语义） */
            var st = this.parseClass("class")
            st.flag = true
            st.exported = exported
            return st
        }
        if this.isWord("enum") {
            var ed = this.parseEnum()
            ed.exported = exported
            return ed
        }
        if this.isWord("alias") {
            var ad = this.parseAlias()
            ad.exported = exported
            return ad
        }
        if this.isWord("test") {
            return this.parseTest()
        }
        if this.isWord("var") || this.isWord("const") || this.isWord("let") {
            var g = this.parseVarDecl()
            g.kind = "global"
            g.exported = exported
            return g
        }
        if this.isWord("extern") {
            this.i += 1
            /* extern "C" function f(...)：显式写出 C ABI（导入名即函数名） */
            if this.cur().kind == TokenKind.STRING {
                this.i += 1
            }
            if this.isWord("function") {
                var ef = this.parseExternFunction()
                ef.flag = false
                return ef
            }
            this.unsupported("extern 声明")
            this.skipToLineEnd()
            return nil
        }
        if this.isWord("import") {
            var kw = this.advance()
            var im = new Node("import", kw.line, kw.col)
            if this.cur().kind == TokenKind.STRING {
                /* import "路径"：'./'、'../' 或 .y 结尾按相对文件，否则按包路径 */
                im.text = this.advance().text
            } else if this.isOp("*") {
                /* import * as 别名 from "包路径" */
                this.i += 1
                if !this.acceptWord("as") {
                    this.errHere("期望 'as'（import * as 别名 from \"包路径\"）")
                }
                im.flag = true
                im.name = this.expectName("模块别名")
                this.expectFrom()
                im.text = this.expectString("模块路径")
            } else if this.isOp("{") {
                /* import { a, b as c } from "包路径" */
                this.i += 1
                while !this.atEnd() && !this.isOp("}") {
                    var nmn = new Node("ident", this.cur().line, this.cur().col)
                    nmn.text = this.expectName("导入名")
                    nmn.name = nmn.text
                    if this.acceptWord("as") {
                        nmn.name = this.expectName("导入别名")
                    }
                    im.kids.add(nmn)
                    if !this.acceptOp(",") {
                        break
                    }
                }
                this.expectOp("}", "具名导入结束")
                this.expectFrom()
                im.text = this.expectString("模块路径")
            } else {
                this.errHere("import 后需要字符串路径、'*' 或 '{'")
            }
            this.acceptOp(";")
            return im
        }
        this.err(t.line, t.col, "P0002", "顶层只允许声明，实际是 '" + t.text + "'")
        return nil
    }

    parseParams(): Vector<Node> {
        var ps: Vector<Node> = []
        this.expectOp("(", "参数列表")
        while !this.atEnd() && !this.isOp(")") {
            var p = new Node("param", this.cur().line, this.cur().col)
            /* 可变参数：...rest: T（必须是最后一个形参，调用点收集为 Vector<T>） */
            if this.acceptOp("...") {
                p.op = "..."
            }
            p.name = this.expectName("参数名")
            if this.acceptOp(":") {
                p.tref = this.parseType()
            }
            if this.acceptOp("=") {
                p.a = this.parseExpr()
                p.flag = true   /* 有默认值 */
            }
            ps.add(p)
            if !this.acceptOp(",") {
                break
            }
        }
        this.expectOp(")", "参数列表结束")
        return ps
    }

    /* 泛型约束：where T: I, U: J */
    parseWhere(n: Node): void {
        if !this.isWord("where") {
            return
        }
        this.i += 1
        n.where_tps = []
        n.where_ifs = []
        while this.isName() {
            n.where_tps.add(this.advance().text)
            this.expectOp(":", "泛型约束")
            n.where_ifs.add(this.expectName("约束接口名"))
            if !this.acceptOp(",") {
                break
            }
        }
    }

    parseFunction(): Node {
        var kw = this.advance()   /* function */
        var isAsync = this.acceptWord("async")
        var fn = new Node("function", kw.line, kw.col)
        fn.is_async = isAsync
        fn.name = this.expectName("函数名")
        /* 类型参数：function first<T>(a: Vector<T>): T */
        if this.acceptOp("<") {
            while !this.atEnd() && !this.isOp(">") {
                fn.tparams.add(this.expectName("类型参数名"))
                if !this.acceptOp(",") {
                    break
                }
            }
            this.expectOp(">", "类型参数列表结束")
        }
        fn.params = this.parseParams()
        if this.acceptOp(":") {
            fn.tref = this.parseType()
        }
        this.parseWhere(fn)
        fn.a = this.parseBlock()
        return fn
    }

    /* 外部函数声明：extern function puts(s: int): int；无函数体，直接引用 C 符号 */
    parseExternFunction(): Node {
        var kw = this.advance()   /* function */
        var fn = new Node("extern", kw.line, kw.col)
        fn.name = this.expectName("函数名")
        fn.params = this.parseParams()
        if this.acceptOp(":") {
            fn.tref = this.parseType()
        }
        this.parseWhere(fn)
        this.acceptOp(";")
        return fn
    }

    parseClass(kind: string): Node {
        var kw = this.advance()
        var c = new Node(kind, kw.line, kw.col)
        c.name = this.expectName(kind + " 名")
        /* 类型参数：class Vector<T> / class Map<K, V> */
        if this.acceptOp("<") {
            while !this.atEnd() && !this.isOp(">") {
                c.tparams.add(this.expectName("类型参数名"))
                if !this.acceptOp(",") {
                    break
                }
            }
            this.expectOp(">", "类型参数列表结束")
        }
        if this.acceptWord("extends") {
            var base = new Node("base", this.cur().line, this.cur().col)
            base.name = this.expectName("父类型名")
            c.a = base
            /* 接口聚合：interface A extends B, C —— 额外的父接口记在 kids 里 */
            while this.acceptOp(",") {
                var ex = new Node("extends", this.cur().line, this.cur().col)
                ex.name = this.expectName("父接口名")
                c.kids.add(ex)
            }
        }
        this.parseWhere(c)
        while this.isName() && this.cur().text != "where" {
            if this.cur().text == "implements" {
                this.i += 1
                continue
            }
            var iface = new Node("implements", this.cur().line, this.cur().col)
            iface.name = this.expectName("接口名")
            c.kids.add(iface)
            if !this.acceptOp(",") {
                break
            }
        }
        this.parseWhere(c)
        this.expectOp("{", kind + "体")
        if kind == "interface" {
            while !this.atEnd() && !this.isOp("}") {
                if this.isName() || this.isWord("function") {
                    if this.isWord("function") {
                        this.i += 1
                    }
                    var sig = new Node("imethod", this.cur().line, this.cur().col)
                    sig.name = this.expectName("接口方法名")
                    sig.params = this.parseParams()
                    if this.acceptOp(":") {
                        sig.tref = this.parseType()
                    }
                    c.kids.add(sig)
                } else if this.isOp(";") {
                    this.i += 1
                } else {
                    this.errHere("接口体中只允许方法签名")
                    this.skipToLineEnd()
                }
            }
            this.expectOp("}", kind + "体结束")
            return c
        }
        while !this.atEnd() && !this.isOp("}") {
            var m = this.parseMember()
            if m != nil {
                c.params.add(m)
            }
        }
        this.expectOp("}", kind + "体结束")
        return c
    }

    parseMember(): Node {
        var modified = true
        var isStatic = false
        var isOverride = false
        var isWeak = false
        var isAsync = false
        var isPrivate = false
        while modified {
            modified = false
            if this.isWord("private") {
                this.i += 1
                isPrivate = true
                modified = true
            }
            if this.isWord("protected") || this.isWord("public") {
                this.i += 1
                modified = true
            }
            if this.isWord("static") {
                this.i += 1
                isStatic = true
                modified = true
            }
            if this.isWord("weak") {
                this.i += 1
                isWeak = true
                modified = true
            }
            if this.isWord("override") {
                this.i += 1
                isOverride = true
                modified = true
            }
            /* async 方法：调用点起任务（与顶层 async function 同一语义） */
            if this.isWord("async") {
                this.i += 1
                isAsync = true
                modified = true
            }
        }
        var t = this.cur()
        if t.isOp(";") {
            this.i += 1
            return nil
        }
        if this.isWord("var") || this.isWord("const") || this.isWord("let") {
            var f = this.parseVarDecl()
            f.kind = "field"
            f.flag = isStatic
            f.is_weak = isWeak
            f.priv = isPrivate
            return f
        }
        if this.isName() && this.cur().text == "init" {
            var init = new Node("init", t.line, t.col)
            init.name = "init"
            this.i += 1
            init.params = this.parseParams()
            init.a = this.parseBlock()
            return init
        }
        if this.isName() && this.cur().text == "deinit" {
            var deinit = new Node("deinit", t.line, t.col)
            this.i += 1
            this.expectOp("(", "deinit")
            this.expectOp(")", "deinit")
            deinit.a = this.parseBlock()
            return deinit
        }
        if this.isName() && this.cur().text == "get" && this.peekTok(1).isName() {
            var g = new Node("getter", t.line, t.col)
            this.i += 1
            g.name = "get_" + this.expectName("属性名")
            this.expectOp("(", "属性")
            this.expectOp(")", "属性")
            if this.acceptOp(":") {
                g.tref = this.parseType()
            }
            g.a = this.parseBlock()
            return g
        }
        if this.isName() && this.cur().text == "set" && this.peekTok(1).isName() {
            var s = new Node("setter", t.line, t.col)
            this.i += 1
            s.name = "set_" + this.expectName("属性名")
            s.params = this.parseParams()
            s.a = this.parseBlock()
            return s
        }
        if this.isWord("function") {
            this.i += 1
            /* function async f() 也接受（与顶层一致） */
            if this.isWord("async") {
                this.i += 1
                isAsync = true
            }
        }
        if this.isName() {
            var m = new Node("method", t.line, t.col)
            m.name = this.expectName("方法名")
            m.params = this.parseParams()
            if this.acceptOp(":") {
                m.tref = this.parseType()
            }
            m.flag = isStatic
            m.ovr = isOverride
            m.is_async = isAsync
            m.priv = isPrivate
            if this.isOp("{") {
                m.a = this.parseBlock()
            } else {
                this.errHere("方法 '" + m.name + "' 缺少方法体")
            }
            return m
        }
        this.errHere("类体中无法识别的成员，实际是 '" + t.text + "'")
        this.skipToLineEnd()
        return nil
    }

    /* 类型别名：alias DeviceId uint32 / alias cb function(int): void
     * 别名不创建新的运行时类型，语义阶段直接解析为被别名类型。 */
    parseAlias(): Node {
        var kw = this.advance()
        var a = new Node("alias", kw.line, kw.col)
        a.name = this.expectName("别名")
        this.acceptOp("=")
        if this.isWord("function") {
            this.i += 1
            var ft = new TypeRef("function")
            this.expectOp("(", "回调参数列表")
            while !this.atEnd() && !this.isOp(")") {
                ft.args.add(this.parseType())
                if !this.acceptOp(",") {
                    break
                }
            }
            this.expectOp(")", "回调参数列表结束")
            if this.acceptOp(":") {
                ft.args.add(this.parseType())
            }
            a.tref = ft
        } else {
            a.tref = this.parseType()
        }
        this.acceptOp(";")
        return a
    }

    /* switch value { case 1, 2: ... break; default: ... } */
    parseSwitch(): Node {
        var kw = this.advance()
        var n = new Node("switch", kw.line, kw.col)
        n.a = this.parseExpr()
        this.expectOp("{", "switch 体")
        while !this.atEnd() && !this.isOp("}") && !this.isEof() {
            if this.isWord("case") {
                var c = new Node("case", this.cur().line, this.cur().col)
                this.i += 1
                c.kids.add(this.parseExpr())
                while this.acceptOp(",") {
                    c.kids.add(this.parseExpr())
                }
                this.expectOp(":", "case 分隔")
                while !this.atEnd() && !this.isOp("}") && !this.isWord("case") &&
                      !this.isWord("default") {
                    var s = this.parseStmt()
                    if s != nil {
                        c.params.add(s)
                    }
                }
                n.kids.add(c)
            } else if this.isWord("default") {
                var d = new Node("default", this.cur().line, this.cur().col)
                this.i += 1
                this.acceptOp(":")
                while !this.atEnd() && !this.isOp("}") && !this.isWord("case") &&
                      !this.isWord("default") {
                    var s2 = this.parseStmt()
                    if s2 != nil {
                        d.params.add(s2)
                    }
                }
                n.kids.add(d)
            } else if this.isOp(";") {
                this.i += 1
            } else {
                this.errHere("switch 体中只允许 case / default")
                this.skipToLineEnd()
            }
        }
        this.expectOp("}", "switch 体结束")
        return n
    }

    parseEnum(): Node {        var kw = this.advance()
        var e = new Node("enum", kw.line, kw.col)
        e.name = this.expectName("枚举名")
        if this.acceptOp(":") {
            e.tref = this.parseType()
        }
        this.expectOp("{", "枚举体")
        var next = 0
        while !this.atEnd() && !this.isOp("}") {
            var item = new Node("enumitem", this.cur().line, this.cur().col)
            item.name = this.expectName("枚举项")
            item.ival = next
            if this.acceptOp("=") {
                if this.cur().kind == TokenKind.INT {
                    item.ival = this.parseIntLiteral(this.advance().text)
                } else {
                    this.errHere("枚举值必须是整数字面量")
                }
            }
            next = item.ival + 1
            e.kids.add(item)
            this.acceptOp(",")
            this.acceptOp(";")
        }
        this.expectOp("}", "枚举体结束")
        return e
    }

    parseTest(): Node {
        var kw = this.advance()
        var t = new Node("test", kw.line, kw.col)
        if this.cur().kind == TokenKind.STRING {
            t.name = this.advance().text
        } else {
            this.errHere("test 声明缺少测试名字符串")
        }
        t.a = this.parseBlock()
        return t
    }

    parseIntLiteral(text: string): int {
        var s = text
        var base = 10
        if s.startsWith("0x") || s.startsWith("0X") {
            s = s.substring(2, s.length - 2)
            base = 16
        } else if s.startsWith("0b") || s.startsWith("0B") {
            s = s.substring(2, s.length - 2)
            base = 2
        }
        var v = 0
        var i = 0
        while i < s.length {
            var c = s.charCodeAt(i)
            var d = 0
            if c >= '0' && c <= '9' {
                d = c - 48
            } else if c >= 'a' && c <= 'f' {
                d = c - 87
            } else if c >= 'A' && c <= 'F' {
                d = c - 55
            } else {
                i += 1
                continue
            }
            if d >= base {
                i += 1
                continue
            }
            v = v * base + d
            i += 1
        }
        return v
    }

    /* ------------------------------------------------------------ 语句层 */

    parseBlock(): Node {
        var b = new Node("block", this.cur().line, this.cur().col)
        this.expectOp("{", "语句块")
        while !this.atEnd() && !this.isOp("}") && !this.isEof() {
            var s = this.parseStmt()
            if s != nil {
                b.kids.add(s)
            }
        }
        this.expectOp("}", "语句块结束")
        return b
    }

    parseVarDecl(): Node {
        var kw = this.advance()   /* var / const / let */
        var v = new Node("var", kw.line, kw.col)
        v.op = kw.text
        v.flag = kw.text == "const"
        if this.isOp("(") {
            /* 解构声明：var (a, b) = 表达式 */
            this.i += 1
            var names: Vector<Node> = []
            while !this.atEnd() && !this.isOp(")") {
                var dv = new Node("var", this.cur().line, this.cur().col)
                dv.op = kw.text
                dv.name = this.expectName("变量名")
                if this.acceptOp(":") {
                    dv.tref = this.parseType()
                }
                names.add(dv)
                if !this.acceptOp(",") {
                    break
                }
            }
            this.expectOp(")", "解构变量列表结束")
            v.op = "destructure"
            v.kids = names
            if this.acceptOp("=") {
                v.a = this.parseExpr()
            }
            return v
        }
        v.name = this.expectName("变量名")
        if this.acceptOp(":") {
            v.tref = this.parseType()
        }
        if this.acceptOp("=") {
            v.a = this.parseExpr()
        }
        return v
    }

    parseStmt(): Node {
        var t = this.cur()
        if t.kind == TokenKind.EOF {
            return nil
        }
        if this.isOp(";") {
            this.i += 1
            return nil
        }
        if this.isOp("{") {
            return this.parseBlock()
        }
        if this.isWord("var") || this.isWord("const") || this.isWord("let") {
            return this.parseVarDecl()
        }
        /* weak var r: T = obj：非拥有引用（离开作用域不触发 deinit） */
        if this.isWord("weak") && (this.peekTok(1).isWord("var") ||
                                   this.peekTok(1).isWord("const") ||
                                   this.peekTok(1).isWord("let")) {
            this.i += 1
            var wv = this.parseVarDecl()
            wv.is_weak = true
            return wv
        }
        if this.isWord("if") {
            return this.parseIf()
        }
        if this.isWord("while") {
            var w = new Node("while", t.line, t.col)
            this.i += 1
            w.a = this.parseExpr()
            w.b = this.parseBlock()
            return w
        }
        if this.isWord("for") {
            return this.parseFor()
        }
        if this.isWord("return") {
            var r = new Node("return", t.line, t.col)
            this.i += 1
            if !this.isOp("}") && !this.isEof() {
                var stmt_line = t.line
                if this.cur().line == stmt_line {
                    r.a = this.parseExpr()
                }
            }
            return r
        }
        if this.isWord("break") {
            var br = new Node("break", t.line, t.col)
            this.i += 1
            return br
        }
        if this.isWord("continue") {
            var co = new Node("continue", t.line, t.col)
            this.i += 1
            return co
        }
        if this.isWord("switch") {
            return this.parseSwitch()
        }
        if this.isWord("try") {
            var tr = new Node("try", t.line, t.col)
            this.i += 1
            tr.a = this.parseBlock()
            while this.isWord("catch") {
                this.i += 1
                var ce = new Node("catch", this.cur().line, this.cur().col)
                if this.acceptOp("(") {
                    ce.name = this.expectName("异常变量名")
                    if this.acceptOp(":") {
                        ce.tref = this.parseType()
                    }
                    this.expectOp(")", "catch 参数")
                }
                ce.a = this.parseBlock()
                tr.kids.add(ce)
            }
            if this.isWord("finally") {
                this.i += 1
                tr.b = this.parseBlock()
            }
            return tr
        }
        if this.isWord("unsafe") {
            var uf = new Node("unsafe", t.line, t.col)
            this.i += 1
            uf.a = this.parseBlock()
            return uf
        }
        if this.isWord("throw") {
            var th = new Node("throw", t.line, t.col)
            this.i += 1
            th.a = this.parseExpr()
            return th
        }
        if this.isWord("defer") {
            var df = new Node("defer", t.line, t.col)
            this.i += 1
            if this.isOp("{") {
                df.a = this.parseBlock()
            } else {
                df.a = this.parseExpr()
            }
            return df
        }
        if this.isWord("using") {
            /* using name = 表达式 { 语句块 }：块结束时调用 name.dispose()（若有） */
            var us = new Node("using", t.line, t.col)
            this.i += 1
            us.name = this.expectName("资源名")
            if this.acceptOp(":") {
                us.tref = this.parseType()
            }
            this.expectOp("=", "using 初始化")
            us.a = this.parseExpr()
            us.b = this.parseBlock()
            return us
        }
        if this.isWord("test") {
            var td = this.parseTest()
            return td
        }
        /* 表达式语句（含赋值） */
        var e = this.parseExpr()
        var es = new Node("exprstmt", t.line, t.col)
        es.a = e
        if this.isAssignOp() {
            var op = this.advance().text
            var an = new Node("assign", t.line, t.col)
            an.op = op
            an.a = e
            an.b = this.parseExpr()
            es.a = an
        }
        return es
    }

    isAssignOp(): bool {
        var s = this.cur().text
        if this.cur().kind != TokenKind.OP {
            return false
        }
        return s == "=" || s == "+=" || s == "-=" || s == "*=" || s == "/=" || s == "%=" ||
               s == "&=" || s == "|=" || s == "^="
    }

    parseIf(): Node {
        var t = this.advance()
        var n = new Node("if", t.line, t.col)
        n.a = this.parseExpr()
        n.b = this.parseBlock()
        if this.isWord("else") {
            this.i += 1
            if this.isWord("if") {
                n.c = this.parseIf()
            } else {
                n.c = this.parseBlock()
            }
        }
        return n
    }

    parseFor(): Node {
        var t = this.advance()
        /* for x in ... / for k, v in ... */
        if this.isName() && this.peekTok(1).isWord("in") {
            var n = new Node("foreach", t.line, t.col)
            n.name = this.expectName("迭代变量")
            this.i += 1   /* in */
            n.a = this.parseExpr()
            n.b = this.parseBlock()
            return n
        }
        if this.isName() && this.peekTok(1).isOp(",") && this.peekTok(3).isWord("in") {
            var n2 = new Node("foreach", t.line, t.col)
            n2.name = this.expectName("键变量")
            this.i += 1
            n2.text = this.expectName("值变量")
            this.i += 1   /* in */
            n2.a = this.parseExpr()
            n2.b = this.parseBlock()
            return n2
        }
        var f = new Node("for", t.line, t.col)
        if this.isWord("var") || this.isWord("let") || this.isWord("const") {
            /* for var x in expr 也算 foreach */
            if this.peekTok(1).isName() && this.peekTok(2).isWord("in") {
                var n3 = new Node("foreach", t.line, t.col)
                this.i += 1
                n3.name = this.expectName("迭代变量")
                this.i += 1
                n3.a = this.parseExpr()
                n3.b = this.parseBlock()
                return n3
            }
            f.a = this.parseVarDecl()
        } else if !this.isOp(";") {
            var e0 = this.parseExpr()
            if this.isAssignOp() {
                var op0 = this.advance().text
                var an0 = new Node("assign", t.line, t.col)
                an0.op = op0
                an0.a = e0
                an0.b = this.parseExpr()
                e0 = an0
            }
            var es = new Node("exprstmt", t.line, t.col)
            es.a = e0
            f.a = es
        }
        this.expectOp(";", "for 头部")
        if !this.isOp(";") {
            f.b = this.parseExpr()
        }
        this.expectOp(";", "for 头部")
        if !this.isOp("{") {
            f.c = this.parseExpr()
            if this.isAssignOp() {
                var op2 = this.advance().text
                var an2 = new Node("assign", t.line, t.col)
                an2.op = op2
                an2.a = f.c
                an2.b = this.parseExpr()
                f.c = an2
            }
        }
        f.d = this.parseBlock()
        return f
    }

    /* ------------------------------------------------------------ 表达式 */

    parseExpr(): Node {
        return this.parseTernary()
    }

    parseTernary(): Node {
        var cond = this.parseBinary(1)
        if this.isOp("..") || this.isOp("..=") {
            var rt = this.advance()
            var rn = new Node("binary", rt.line, rt.col)
            rn.op = rt.text
            rn.a = cond
            rn.b = this.parseBinary(1)
            return rn
        }
        if this.isOp("?") {
            var t = this.advance()
            var n = new Node("ternary", t.line, t.col)
            n.a = cond
            n.b = this.parseExpr()
            this.expectOp(":", "三元表达式")
            n.c = this.parseExpr()
            return n
        }
        return cond
    }

    /* 优先级：|| 1, && 2, | 3, ^ 4, & 5, 相等 6, 关系 7, 移位 8, 加减 9, 乘除 10 */
    precOf(op: string): int {
        if op == "||" {
            return 1
        }
        if op == "&&" {
            return 2
        }
        if op == "|" {
            return 3
        }
        if op == "^" {
            return 4
        }
        if op == "&" {
            return 5
        }
        if op == "==" || op == "!=" {
            return 6
        }
        if op == "<" || op == "<=" || op == ">" || op == ">=" {
            return 7
        }
        if op == "<<" || op == ">>" {
            return 8
        }
        if op == "+" || op == "-" {
            return 9
        }
        if op == "*" || op == "/" || op == "%" {
            return 10
        }
        return 0
    }

    isBinaryOp(): bool {
        if this.cur().kind != TokenKind.OP {
            return false
        }
        return this.precOf(this.cur().text) > 0
    }

    /* 当前二元运算符；">" ">" 或 "<" "<" 相邻时按移位运算处理
     *（词法层不合并，避免破坏 Vector<Map<string,Sym>> 这种类型写法） */
    binOpAt(): string {
        if this.cur().kind != TokenKind.OP {
            return ""
        }
        var op = this.cur().text
        if op == ">" || op == "<" {
            if this.i + 1 < this.toks.length {
                var nt = this.toks[this.i + 1]
                if nt.kind == TokenKind.OP && nt.text == op {
                    return op + op
                }
            }
        }
        return op
    }

    parseBinary(minPrec: int): Node {
        var left = this.parseUnary()
        while true {
            /* 类型判定 / 受检转换：x is T / x as T（与相等运算同优先级） */
            if minPrec <= 6 && (this.isWord("is") || this.isWord("as")) {
                var kw = this.advance()
                var tn = new Node(kw.text, kw.line, kw.col)
                tn.a = left
                tn.tref = this.parseType()
                left = tn
                continue
            }
            var op = this.binOpAt()
            var prec = this.precOf(op)
            if prec == 0 || prec < minPrec {
                break
            }
            var t = this.advance()
            if op.length == 2 && (op == ">>" || op == "<<") {
                this.advance()
            }
            var right = this.parseBinary(prec + 1)
            var n = new Node("binary", t.line, t.col)
            n.op = op
            n.a = left
            n.b = right
            left = n
        }
        return left
    }

    parseUnary(): Node {
        var t = this.cur()
        /* await 表达式：等待 async 调用返回的任务完成并取结果 */
        if this.isWord("await") {
            this.i += 1
            var aw = new Node("await", t.line, t.col)
            aw.a = this.parseUnary()
            return aw
        }
        if this.isOp("-") || this.isOp("!") || this.isOp("~") || this.isOp("+") {
            this.i += 1
            var n = new Node("unary", t.line, t.col)
            n.op = t.text
            n.a = this.parseUnary()
            return n
        }
        /* 取地址 &x / 解引用 *p（unsafe 语义，语义阶段检查） */
        if this.isOp("&") {
            this.i += 1
            var ad = new Node("addrof", t.line, t.col)
            ad.a = this.parseUnary()
            return ad
        }
        if this.isOp("*") {
            this.i += 1
            var dr = new Node("deref", t.line, t.col)
            dr.a = this.parseUnary()
            return dr
        }
        if this.isOp("++") || this.isOp("--") {
            this.i += 1
            var inc = new Node("preinc", t.line, t.col)
            inc.op = t.text
            inc.a = this.parseUnary()
            return inc
        }
        return this.parsePostfix()
    }

    parseArgs(): Vector<Node> {
        var args: Vector<Node> = []
        this.expectOp("(", "实参列表")
        while !this.atEnd() && !this.isOp(")") {
            /* 命名实参 name: value（语义阶段按形参名重排） */
            if this.isName() && this.peekTok(1).isOp(":") {
                var na = new Node("namedarg", this.cur().line, this.cur().col)
                na.name = this.advance().text
                this.i += 1
                na.a = this.parseExpr()
                args.add(na)
            } else {
                args.add(this.parseExpr())
            }
            if !this.acceptOp(",") {
                break
            }
        }
        this.expectOp(")", "实参列表结束")
        return args
    }

    parsePostfix(): Node {
        var e = this.parsePrimary()
        while true {
            if this.isOp(".") {
                var t = this.advance()
                var n = new Node("member", t.line, t.col)
                n.a = e
                if this.isName() {
                    n.name = this.advance().text
                } else if this.isWord("run") {
                    n.name = this.advance().text
                } else {
                    this.errHere("期望成员名")
                }
                e = n
                continue
            }
            if this.isOp("(") {
                var t2 = this.cur()
                var call = new Node("call", t2.line, t2.col)
                call.a = e
                call.params = this.parseArgs()
                e = call
                continue
            }
            if this.isOp("[") {
                var t3 = this.advance()
                var idx = new Node("index", t3.line, t3.col)
                idx.a = e
                idx.b = this.parseExpr()
                this.expectOp("]", "下标")
                e = idx
                continue
            }
            if this.isOp("++") || this.isOp("--") {
                var t4 = this.advance()
                var post = new Node("postinc", t4.line, t4.col)
                post.op = t4.text
                post.a = e
                e = post
                continue
            }
            break
        }
        return e
    }

    isTypeWord(s: string): bool {
        if s == "int" || s == "int8" || s == "int16" || s == "int32" || s == "int64" {
            return true
        }
        if s == "uint" || s == "uint8" || s == "uint16" || s == "uint32" || s == "uint64" {
            return true
        }
        if s == "float" || s == "float32" || s == "float64" || s == "double" {
            return true
        }
        if s == "bool" || s == "string" || s == "bytes" || s == "any" || s == "void" {
            return true
        }
        return false
    }

    parsePrimary(): Node {
        var t = this.cur()
        if t.kind == TokenKind.INT {
            this.i += 1
            var n = new Node("int", t.line, t.col)
            n.ival = this.parseIntLiteral(t.text)
            return n
        }
        if t.kind == TokenKind.FLOAT {
            this.i += 1
            var f = new Node("float", t.line, t.col)
            f.fval = strconv.parse_float(t.text)
            f.text = t.text
            return f
        }
        if t.kind == TokenKind.STRING {
            this.i += 1
            var s = new Node("string", t.line, t.col)
            s.text = t.text
            return s
        }
        if this.isWord("true") || this.isWord("false") {
            this.i += 1
            var b = new Node("bool", t.line, t.col)
            b.flag = t.text == "true"
            return b
        }
        if this.isWord("nil") {
            this.i += 1
            return new Node("nil", t.line, t.col)
        }
        if this.isWord("this") {
            this.i += 1
            return new Node("this", t.line, t.col)
        }
        if this.isWord("super") {
            this.i += 1
            return new Node("super", t.line, t.col)
        }
        if this.isWord("new") {
            return this.parseNew()
        }
        if this.isWord("function") {
            /* 匿名函数 / 闭包：function (a: int): int { ... } 或 function (a: int): int => expr */
            var lkw = this.advance()
            var lam = new Node("lambda", lkw.line, lkw.col)
            lam.params = this.parseParams()
            if this.acceptOp(":") {
                lam.tref = this.parseType()
            }
            if this.isOp("=>") {
                this.i += 1
                var lb = new Node("block", lkw.line, lkw.col)
                var lr = new Node("return", lkw.line, lkw.col)
                lr.a = this.parseExpr()
                lb.kids.add(lr)
                lam.a = lb
            } else {
                lam.a = this.parseBlock()
            }
            return lam
        }
        if this.isOp("(") {
            /* 强转 (T)expr */
            if this.isTypeWord(this.peekTok(1).text) && this.peekTok(2).isOp(")") {
                this.i += 1
                var tr = this.parseType()
                this.expectOp(")", "强转")
                var cast = new Node("cast", t.line, t.col)
                cast.tref = tr
                cast.a = this.parseUnary()
                return cast
            }
            this.i += 1
            var e = this.parseExpr()
            this.expectOp(")", "括号表达式")
            return e
        }
        if this.isOp("[") {
            this.i += 1
            var arr = new Node("arraylit", t.line, t.col)
            while !this.atEnd() && !this.isOp("]") {
                arr.kids.add(this.parseExpr())
                if !this.acceptOp(",") {
                    break
                }
            }
            this.expectOp("]", "数组字面量")
            return arr
        }
        if this.isOp("{") {
            this.i += 1
            var map = new Node("maplit", t.line, t.col)
            while !this.atEnd() && !this.isOp("}") {
                var kv = new Node("kv", this.cur().line, this.cur().col)
                kv.a = this.parseExpr()
                this.expectOp(":", "映射键值")
                kv.b = this.parseExpr()
                map.kids.add(kv)
                if !this.acceptOp(",") {
                    break
                }
            }
            this.expectOp("}", "映射字面量")
            return map
        }
        if this.isName() {
            this.i += 1
            var id = new Node("ident", t.line, t.col)
            id.name = t.text
            return id
        }
        this.errHere("无法解析的表达式起始 '" + t.text + "'")
        if !this.atEnd() {
            this.i += 1
        }
        return new Node("nil", t.line, t.col)
    }

    parseNew(): Node {
        var t = this.advance()
        var n = new Node("new", t.line, t.col)
        var tr = this.parseType()
        /* 泛型实参在 parseType 中已解析到 args，保留以便语义阶段报未支持 */
        n.tref = tr
        if this.isOp("(") {
            n.params = this.parseArgs()
        }
        return n
    }

    parse(): Node {
        return this.parseProgram()
    }
}
