// ============================================================================
// YI 正式编译器 yi —— 命令行入口（自包含实现，不依赖初代编译器）
//
// 管线：源文件收集（平台后缀）→ 词法 → 语法 → 语义 → 指令编码（COFF 目标文件）
//       → 自研链接器（PE 映像）。Windows x86-64 目标全程不调用外部工具链；
//       其它目标输出汇编文本，交由目标平台的交叉工具链处理。
//
// 用法：yi [选项] <入口.y> [更多.y ...]
//   -o <文件>          输出可执行文件
//   --target <目标>    目标三元组或 arch-os 简写
//   --list-targets     打印目标矩阵
//   --emit=tokens      输出词法单元
//   --emit=ast         输出语法树（声明结构）
//   --emit=asm         只生成汇编文本
//   --emit=obj         只生成 COFF 目标文件
//   --emit=check       仅做前端 + 语义检查
//   --lib              库方式编译（不要求 main，产出 .yo 目标文件）
//   --test             启用 <base>_test.y 与 test 块
//   -v, --verbose      详细过程
// ============================================================================

/* 编译器自身用到的标准库（整包导入，符号写「包名.名字」）：
 * fs 的文件读写、os 的命令行/环境/退出、strconv 的数值文本互转 */
import "fs"
import "os"
import "strconv"

/* 编译状态（供 main 结束后收尾用）：语义分析器与 AST 根。
 * 退出前由 releaseCompileState 显式断引用环，让 --memleak 能看到"零泄漏"。 */
var g_sema: Sema = nil
var g_prog: Node = nil

/* ---------------------------------------------------------------- 文件工具
 * 内建 File 命名空间已删除：编译器内部直接调用 fs 包的文件接口
 * （modules/fs/fs.y），这里只做调用点的统一收口。 */
function fileExists(p: string): bool {
    return fs.exists(p)
}

function fileReadText(p: string): string {
    return fs.read_text(p)
}

function fileReadBytes(p: string): Buffer {
    return fs.read_bytes(p)
}

function fileWriteBytes(p: string, data: Buffer): void {
    fs.write_bytes(p, data)
}

function fileAppendBytes(p: string, data: Buffer): void {
    fs.append_bytes(p, data)
}

function fileWriteText(p: string, text: string): void {
    fs.write_text(p, text)
}

function fileAppendText(p: string, text: string): void {
    fs.append_text(p, text)
}

function fileRemove(p: string): bool {
    return fs.remove(p)
}

function fileSize(p: string): int {
    return fs.size(p)
}

function fileListDir(p: string): string {
    return fs.list(p)
}

class Options {
    var inputs: Vector<string>
    var targetName: string = ""
    var archName: string = ""
    var platformName: string = ""
    var output: string = ""
    var emit: string = ""
    var lib: bool = false
    var testMode: bool = false
    var verbose: bool = false
    var keep: bool = false
    var wantHelp: bool = false
    var wantVersion: bool = false
    var wantTargets: bool = false
    var wantInfo: bool = false
    var noCache: bool = false
    var noOpt: bool = false
    /* 不依赖 ABI/CRT（裸机）：等价 --platform none */
    var noAbi: bool = false
    /* 优化等级：0=关闭 1=基础 2=默认 3=激进 4=体积优先（-Os/-Oz） */
    var optLevel: int = 2
    /* 库缓存目录：空 = 按仓库根自动定位到 compiler/build/cache */
    var cacheDir: string = ""
    /* 内存检查：--leak-check 在目标程序退出前打印内存分配统计 */
    var leakCheck: bool = false
    /* 泄漏检测：--memleak 让运行时跟踪存活块，退出时打印泄漏报告 */
    var memLeak: bool = false
    /* -- 之后的参数：传给 y run 启动的目标程序的命令行 */
    var progArgs: Vector<string>
    /* 子命令："build"（按当前目录 y.mod 构建）/ "clean"（清理缓存与输出）
     *         "run"（编译后立即运行）/ "" */
    var cmd: string = ""

    init() {
        this.inputs = []
        this.progArgs = []
    }
}

function usage(): void {
    print("YI 语言正式编译器 yi 1.0（YI 实现，自带 x86-64 后端）")
    print("用法: y [选项] <入口.y> [更多.y ...]")
    print("      y build [选项]     按当前目录的 y.mod 编译工程")
    print("      y clean [选项]     清理库缓存（.yar）、输出文件与中间产物")
    print("      y run <文件.y> [选项] [-- 程序参数]")
    print("                         编译并立即运行（产物在 compiler/build/tmp）")
    print("")
    print("选项:")
    print("  -o <文件>          指定输出文件")
    print("  --arch <架构>      目标架构：x64 / x86 / arm64 / arm / riscv（默认 x64）")
    print("  --platform <平台>  目标平台：windows / linux / darwin / none（none=裸机）")
    print("  --noabi            不依赖任何 ABI/CRT（等价 --platform none，产出裸机 ELF）")
    print("  --target <目标>    目标三元组或 arch-os 简写（等价于 --arch + --platform）")
    print("  --list-targets     打印目标矩阵")
    print("  --info             打印当前工程信息（yi.mod）")
    print("  --cache-dir <目录> 库缓存目录（默认 compiler/build/cache）")
    print("  --no-cache         关闭库缓存（每次都重新编译 runtime 与 modules）")
    print("  --no-opt           关闭优化器（等价 -O0）")
    print("  -O0/-O1/-O2/-O3    优化等级（默认 -O2：折叠+传播+死代码+强度削弱+内联）")
    print("  -Os / -Oz          体积优先（只做折叠/死代码/浅内联，不做强度削弱）")
    print("  --emit=tokens      输出词法单元")
    print("  --emit=ast         输出语法树")
    print("  --emit=asm         只生成汇编文本")
    print("  --emit=obj         只生成 COFF 目标文件")
    print("  --emit=check       仅做词法/语法/语义检查")
    print("  --lib              库方式编译（不要求 main，产出 .yo）")
    print("  --test             启用 <base>_test.y 与 test 块")
    print("  --leak-check       目标程序退出前打印内存分配统计")
    print("  --memleak          检测内存泄漏：跟踪存活块，退出时打印泄漏报告")
    print("  --keep             保留 .s/.o 中间文件")
    print("  -v, --verbose      显示过程")
    print("  --version          显示版本")
    print("  -h, --help         显示帮助")
}

function parseArgs(o: Options, bag: DiagBag): void {
    var narg = os.argc()
    var i = 1
    /* 子命令：y build（按 y.mod 构建）/ y clean（清理）/ y run（编译后立即运行） */
    if narg > 1 {
        var sub = os.argv(1)
        if sub == "build" || sub == "clean" || sub == "run" {
            o.cmd = sub
            i = 2
        }
    }
    while i < narg {
        var a = os.argv(i)
        if a == "-h" || a == "--help" {
            o.wantHelp = true
        } else if a == "--version" {
            o.wantVersion = true
        } else if a == "--list-targets" {
            o.wantTargets = true
        } else if a == "--lib" {
            o.lib = true
        } else if a == "--test" {
            o.testMode = true
        } else if a == "--keep" {
            o.keep = true
        } else if a == "--leak-check" {
            o.leakCheck = true
        } else if a == "--memleak" {
            /* 泄漏检测：既打开退出统计，也让运行时跟踪每一个存活块 */
            o.leakCheck = true
            o.memLeak = true
        } else if a == "--" {
            /* -- 之后全部是目标程序自己的参数（y run） */
            i += 1
            while i < narg {
                o.progArgs.add(os.argv(i))
                i += 1
            }
            break
        } else if a == "-v" || a == "--verbose" {
            o.verbose = true
        } else if a == "-o" {
            i += 1
            if i < narg {
                o.output = os.argv(i)
            } else {
                bag.error("yi", 0, 0, "C0001", "选项 -o 需要文件名")
            }
        } else if a == "--target" {
            i += 1
            if i < narg {
                o.targetName = os.argv(i)
            } else {
                bag.error("yi", 0, 0, "C0001", "选项 --target 需要目标名")
            }
        } else if a.startsWith("--target=") {
            o.targetName = a.substring(9, a.length - 9)
        } else if a == "--arch" {
            i += 1
            if i < narg {
                o.archName = os.argv(i)
            } else {
                bag.error("yi", 0, 0, "C0001", "选项 --arch 需要架构名")
            }
        } else if a.startsWith("--arch=") {
            o.archName = a.substring(7, a.length - 7)
        } else if a == "--platform" {
            i += 1
            if i < narg {
                o.platformName = os.argv(i)
            } else {
                bag.error("yi", 0, 0, "C0001", "选项 --platform 需要平台名")
            }
        } else if a.startsWith("--platform=") {
            o.platformName = a.substring(11, a.length - 11)
        } else if a == "--info" {
            o.wantInfo = true
        } else if a == "--no-cache" {
            o.noCache = true
        } else if a == "--no-opt" {
            o.noOpt = true
            o.optLevel = 0
        } else if a == "-O0" || a == "-O1" || a == "-O2" || a == "-O3" {
            o.optLevel = strconv.atoi(a.substring(2, 1))
        } else if a == "-Os" || a == "-Oz" {
            o.optLevel = 4
        } else if a == "--noabi" {
            o.noAbi = true
        } else if a == "--cache-dir" {
            i += 1
            if i < narg {
                o.cacheDir = os.argv(i)
            } else {
                bag.error("yi", 0, 0, "C0001", "选项 --cache-dir 需要目录名")
            }
        } else if a.startsWith("--cache-dir=") {
            o.cacheDir = a.substring(12, a.length - 12)
        } else if a.startsWith("--emit=") {
            o.emit = a.substring(7, a.length - 7)
        } else if a.startsWith("-") {
            bag.error("yi", 0, 0, "C0001", "未知选项 '" + a + "'")
        } else {
            o.inputs.add(a)
        }
        i += 1
    }
}

/* ------------------------------------------------------------ 路径工具 */

function lastSlash(path: string): int {
    var last = -1
    var i = 0
    while i < path.length {
        var c = path.charCodeAt(i)
        if c == '/' || c == '\\' {
            last = i
        }
        i += 1
    }
    return last
}

function dirOf(path: string): string {
    var last = lastSlash(path)
    if last < 0 {
        return ""
    }
    return path.substring(0, last + 1)
}

function fileOf(path: string): string {
    var last = lastSlash(path)
    return path.substring(last + 1, path.length - last - 1)
}

function stemOf(name: string): string {
    if name.endsWith(".y") {
        return name.substring(0, name.length - 2)
    }
    return name
}

function replaceExt(path: string, ext: string): string {
    var last = lastSlash(path)
    var dot = -1
    var i = path.length - 1
    while i > last {
        if path.charCodeAt(i) == '.' {
            dot = i
            break
        }
        i -= 1
    }
    if dot < 0 {
        return path + ext
    }
    return path.substring(0, dot) + ext
}

function hostPath(p: string): string {
    if os.getenv("OS") == "Windows_NT" {
        var out = ""
        var i = 0
        while i < p.length {
            if p.charCodeAt(i) == '/' {
                out = out + "\\"
            } else {
                out = out + p.substring(i, 1)
            }
            i += 1
        }
        return out
    }
    return p
}

/* 宿主系统名（y run 用来校验目标与本机是否一致） */
function hostOsName(): string {
    if os.getenv("OS") == "Windows_NT" {
        return "windows"
    }
    return "linux"
}

/* y run：执行刚生成的本机可执行文件，并把它的退出码作为 y 的退出码。
 * Windows 的 system() 走 cmd /c，命令串以引号开头时要把整串再包一层引号
 * （cmd 会剥掉首尾引号，否则路径与参数会粘在一起）。 */
function runBuilt(o: Options): void {
    var exe = hostPath(o.output)
    var cmd = exe
    if hasSpace(exe) {
        cmd = "\"" + exe + "\""
    }
    for a in o.progArgs {
        if hasSpace(a) {
            cmd = cmd + " \"" + a + "\""
        } else {
            cmd = cmd + " " + a
        }
    }
    if cmd.startsWith("\"") {
        cmd = "\"" + cmd + "\""
    }
    if o.verbose {
        print("yi: 运行 " + cmd)
    }
    var code = os.exec(cmd)
    if code < 0 {
        print("yi: 无法启动程序（退出码 " + (string)code + "）")
        os.exit(1)
    }
    os.exit(code)
}

function hasSpace(s: string): bool {
    var i = 0
    while i < s.length {
        if s.charCodeAt(i) == ' ' {
            return true
        }
        i += 1
    }
    return false
}

function quoteArg(s: string): string {
    var p = hostPath(s)
    if hasSpace(p) {
        return "\"" + p + "\""
    }
    return p
}

/* 文件所属包：
 *   modules/<目录名>/... → <目录名>（标准库；runtime 也在这里，符号不加包名前缀）
 *   其它（工程自身与 compiler/）→ "" */
/* 包名推导：modules/<包>/...（runtime 是基础库：符号不加包前缀、自动并入） */
function pkgOfPath(path: string): string {
    var i = 0
    var segStart = 0
    while i <= path.length {
        var c = 0
        if i < path.length {
            c = path.charCodeAt(i)
        }
        var isSep = i == path.length || c == '/' || c == '\\'
        if isSep {
            var seg = path.substring(segStart, i - segStart)
            if seg == "modules" && i < path.length {
                /* 下一个分隔符之间就是包名 */
                var start = i + 1
                var k = start
                while k < path.length {
                    var c2 = path.charCodeAt(k)
                    if c2 == '/' || c2 == '\\' {
                        break
                    }
                    k += 1
                }
                var pkg = path.substring(start, k - start)
                return pkg
            }
            segStart = i + 1
        }
        i += 1
    }
    return ""
}

function containsStr(xs: Vector<string>, s: string): bool {
    for x in xs {
        if x == s {
            return true
        }
    }
    return false
}

/* ------------------------------------------------------- 源文件收集 */

function suffixMatches(path: string, t: Target, testMode: bool): bool {
    var stem = stemOf(fileOf(path))
    if stem.endsWith("_windows") {
        return t.os == "windows"
    }
    if stem.endsWith("_linux") {
        return t.os == "linux"
    }
    if stem.endsWith("_darwin") {
        return t.os == "darwin"
    }
    if stem.endsWith("_unix") {
        return t.isUnix()
    }
    if stem.endsWith("_none") || stem.endsWith("_bare") {
        return t.isBare()
    }
    if stem.endsWith("_test") {
        return testMode
    }
    return true
}

function addCompanions(files: Vector<string>, path: string, t: Target, testMode: bool): void {
    var dir = dirOf(path)
    var stem = stemOf(fileOf(path))
    var sfx: Vector<string> = []
    if t.os == "windows" {
        sfx.add("_windows")
    }
    if t.os == "linux" {
        sfx.add("_linux")
    }
    if t.os == "darwin" {
        sfx.add("_darwin")
    }
    if t.isUnix() {
        sfx.add("_unix")
    }
    if t.isBare() {
        sfx.add("_none")
    }
    if testMode {
        sfx.add("_test")
    }
    for s in sfx {
        var cand = dir + stem + s + ".y"
        if fileExists(cand) && !containsStr(files, cand) {
            files.add(cand)
        }
    }
}

/* 把 dir 下的 .y（不含子目录）加入编译单元 */
function addSiblingSources(files: Vector<string>, dir: string, t: Target, testMode: bool): void {
    var names = fileListDir(dir)
    if names.length == 0 {
        return
    }
    var ls = names.split("\n")
    var i = 0
    while i < ls.length {
        var nm = ls[i]
        i += 1
        if nm.length > 0 && nm.endsWith(".y") {
            var p = dir + nm
            if suffixMatches(p, t, testMode) && !containsStr(files, p) {
                files.add(p)
            }
        }
    }
}

function gatherInputs(o: Options, t: Target, bag: DiagBag): Vector<string> {
    var files: Vector<string> = []
    if o.inputs.length == 0 {
        return files
    }
    var entry = o.inputs[0]
    if !fileExists(entry) {
        if fileExists(entry + ".y") {
            entry = entry + ".y"
        } else {
            bag.error("yi", 0, 0, "F0001", "无法打开源文件 '" + entry + "'")
            return files
        }
    }
    if !suffixMatches(entry, t, o.testMode) {
        bag.error("yi", 0, 0, "C0005", "入口文件 '" + entry + "' 的平台后缀与目标 " + t.triple +
                  " 不匹配")
        return files
    }
    files.add(entry)
    addCompanions(files, entry, t, o.testMode)
    var k = 1
    while k < o.inputs.length {
        var p = o.inputs[k]
        if !fileExists(p) {
            if fileExists(p + ".y") {
                p = p + ".y"
            }
        }
        if !fileExists(p) {
            bag.error("yi", 0, 0, "F0001", "无法打开源文件 '" + o.inputs[k] + "'")
        } else if !suffixMatches(p, t, o.testMode) {
            if o.verbose {
                print("[skip] " + p + "（平台后缀与 " + t.os + " 不匹配）")
            }
        } else if !containsStr(files, p) {
            files.add(p)
            addCompanions(files, p, t, o.testMode)
        }
        k += 1
    }
    /* 工程目录（含 y.mod）：同目录下的 .y 属于同一个工程单元，
     * 文件之间不需要互相 import 就能用对方的非 private 定义。 */
    var edir = dirOf(entry)
    if fileExists(edir + "y.mod") || fileExists(edir + "yi.mod") {
        addSiblingSources(files, edir, t, o.testMode)
    }
    return files
}

function finish(bag: DiagBag): void {
    var n = bag.emitAll()
    if n > 0 {
        print("yi: " + bag.summary())
        os.exit(1)
    }
}

/* ------------------------------------------------------------ 前端 */

function dumpTokens(path: string, bag: DiagBag): void {
    var src = new SourceText(path)
    if !src.present {
        bag.error(path, 0, 0, "F0001", "无法读取源文件")
        return
    }
    var lx = new Lexer(path, src.text, bag)
    lx.scanAll()
    for t in lx.toks {
        print("  " + t.describe())
    }
    print("yi: 共 " + (string)lx.toks.length + " 个词法单元")
}

function dumpDecls(prog: Node): void {
    for d in prog.kids {
        if d.kind == "function" {
            print("  第 " + (string)d.line + " 行  function " + d.name + "（参数 " +
                  (string)d.params.length + " 个）")
        } else if d.kind == "class" || d.kind == "interface" {
            var methods = 0
            var fields = 0
            for m in d.params {
                if m.kind == "field" {
                    fields += 1
                } else {
                    methods += 1
                }
            }
            for m in d.kids {
                if m.kind == "imethod" {
                    methods += 1
                }
            }
            print("  第 " + (string)d.line + " 行  " + d.kind + " " + d.name + "（字段 " +
                  (string)fields + "，方法 " + (string)methods + "）")
        } else if d.kind == "enum" {
            print("  第 " + (string)d.line + " 行  enum " + d.name + "（枚举项 " +
                  (string)d.kids.length + "）")
        } else if d.kind == "test" {
            print("  第 " + (string)d.line + " 行  test \"" + d.name + "\"")
        } else if d.kind == "global" {
            print("  第 " + (string)d.line + " 行  global " + d.name)
        }
    }
}

/* 运行时库查找 */
function findRuntime(): string {
    var cands: Vector<string> = ["bootstrap/libyirt.a", "libyirt.a", "../bootstrap/libyirt.a"]
    for c in cands {
        if fileExists(c) {
            return c
        }
    }
    return ""
}

/* 运行时源码根前缀：编译器可能在仓库根目录、compiler/ 或 examples/ 下运行。
 * 运行时位于 modules/runtime/（与其它标准库模块同级）。 */
function findRtRoot(): string {
    var cands: Vector<string> = ["", "../", "../../"]
    for c in cands {
        if fileExists(c + "modules/runtime/core.y") {
            return c
        }
    }
    return ""
}

function runCmd(cmd: string, verbose: bool): int {
    if verbose {
        print("[cmd] " + cmd)
    }
    return os.exec(cmd)
}

/* ------------------------------------------------------------ 入口 */

/* 本机平台（未显式指定 --platform / --target 时的默认值） */
function hostOs(): string {
    if os.getenv("OS") == "Windows_NT" {
        return "windows"
    }
    return "linux"
}

/* 目标解析优先级：--target > --arch/--platform > yi.mod > 本机默认 */
function resolveTarget(o: Options, mod: ModFile, table: TargetTable, bag: DiagBag): Target {
    if o.targetName.length > 0 {
        var exact = table.resolve(o.targetName)
        if exact == nil {
            bag.error("yi", 0, 0, "C0003",
                      "未知目标 '" + o.targetName + "'，可用 --list-targets 查看")
        }
        return exact
    }
    var arch = "x64"
    var archSrc = o.archName
    if archSrc.length == 0 {
        archSrc = mod.arch
    }
    if archSrc.length > 0 {
        arch = table.normArch(archSrc)
        if arch.length == 0 {
            bag.error("yi", 0, 0, "C0003", "未知架构 '" + archSrc +
                      "'（可选 x64 / x86 / arm64 / arm / riscv）")
            return nil
        }
    }
    var osName = hostOs()
    var osSrc = o.platformName
    if osSrc.length == 0 {
        osSrc = mod.platform
    }
    if osSrc.length > 0 {
        osName = table.normOs(osSrc)
        if osName.length == 0 {
            bag.error("yi", 0, 0, "C0003", "未知平台 '" + osSrc +
                      "'（可选 windows / linux / darwin）")
            return nil
        }
    }
    var t = table.findByArchOs(arch, osName)
    if t == nil {
        bag.error("yi", 0, 0, "C0003", "目标组合不受支持：arch=" + arch + " platform=" + osName)
    }
    return t
}

/* ------------------------------------------------------- 分单元编译与缓存 */

/* ------------------------------------------------------------ import 展开 */

/* 取目录（含结尾分隔符） */
function dirOfPath(p: string): string {
    var i = p.length - 1
    while i >= 0 {
        var c = p.charCodeAt(i)
        if c == '/' || c == '\\' {
            return p.substring(0, i + 1)
        }
        i -= 1
    }
    return ""
}

/* 相对路径拼接：绝对路径（含盘符）原样返回 */
function joinPathOf(base: string, rel: string): string {
    if rel.length == 0 {
        return base
    }
    var c0 = rel.charCodeAt(0)
    if c0 == '/' || c0 == '\\' {
        return rel
    }
    if rel.length > 1 && rel.charCodeAt(1) == ':' {
        return rel
    }
    if base.length == 0 {
        return rel
    }
    return base + rel
}

/* 从 from 开始在 s 里查找子串（String.indexOf 只有单参版本） */
function indexOfFrom(s: string, sub: string, from: int): int {
    if from < 0 || from >= s.length {
        return -1
    }
    var r = s.substring(from, s.length - from).indexOf(sub)
    if r < 0 {
        return -1
    }
    return from + r
}

/* 相对文件导入：'./'、'../' 开头（兼容 .\\ ..\\）或以 .y 结尾 */
function isRelImportPath(p: string): bool {
    if p.endsWith(".y") {
        return true
    }
    if p.startsWith("./") || p.startsWith("../") {
        return true
    }
    if p.startsWith(".\\") || p.startsWith("..\\") {
        return true
    }
    return false
}

/* 包路径的包名：首段（"crypto/crc" → "crypto"） */
function importPkgOf(p: string): string {
    var i = 0
    while i < p.length {
        var c = p.charCodeAt(i)
        if c == '/' || c == '\\' {
            return p.substring(0, i)
        }
        i += 1
    }
    return p
}

/* 把包路径（"a/b/c"）解析成源文件。**路径指的是一级包或子包目录，不是单个文件**：
 *   <root>/modules/a/b/c/   目录里的所有 .y（整包/整子包）一起并入
 * 只认目录：`import "reflect/type"` 这类指向包内某个文件的写法会被拒绝
 * （包内的文件同属一个包，引入包即可，用 `import "reflect"`）。
 * root 先试当前工程的 modules/，再试编译器目录的 modules/（相对 cwd）。
 * 平台后缀按目标过滤（fs_windows.y / fs_linux.y / *_test.y ...）。 */
function resolvePackageImport(rel: string, t: Target, testMode: bool,
                              files: Vector<string>): bool {
    var roots: Vector<string> = ["modules", findRtRoot() + "modules"]
    for root in roots {
        var base = root + "/" + rel
        var names = fileListDir(base)
        if names.length == 0 {
            continue
        }
        var got: Vector<string> = []
        var ls = names.split("\n")
        var li = 0
        while li < ls.length {
            var nm = ls[li]
            li += 1
            if nm.length > 0 && nm.endsWith(".y") {
                var p = base + "/" + nm
                if suffixMatches(p, t, testMode) {
                    got.add(p)
                }
            }
        }
        if got.length > 0 {
            for g in got {
                if !containsStr(files, g) {
                    files.add(g)
                }
            }
            return true
        }
    }
    return false
}

/* 扫描源文件里的 import 行并解析依赖（两种形式，传递导入逐轮展开）：
 *   import "路径"                  相对文件或包路径（整包/子包目录）
 *   import "路径" as 别名          同上，只是模块别名不同 */
function expandImports(files: Vector<string>, bag: DiagBag, t: Target, testMode: bool): void {
    var i = 0
    while i < files.length && i < 4000 {
        var f = files[i]
        i += 1
        if !fileExists(f) {
            continue
        }
        var lines = fileReadText(f).split("\n")
        for ln in lines {
            var k = 0
            while k < ln.length {
                var c = ln.charCodeAt(k)
                if c != ' ' && c != '\t' {
                    break
                }
                k += 1
            }
            if k + 8 > ln.length {
                continue
            }
            if ln.substring(k, 7) != "import " {
                continue
            }
            var rest = ln.substring(k + 7, ln.length - k - 7)
            var path = ""
            /* import "路径" [as 别名]：只取引号里的路径（别名不影响依赖收集） */
            if rest.charCodeAt(0) == '"' {
                var e0 = indexOfFrom(rest, "\"", 1)
                if e0 > 0 {
                    path = rest.substring(1, e0 - 1)
                }
            }
            if path.length == 0 {
                continue
            }
            if isRelImportPath(path) {
                var p = joinPathOf(dirOfPath(f), path)
                if !fileExists(p) {
                    p = path
                }
                if !fileExists(p) {
                    bag.error(f, 0, 0, "F0004", "无法找到被导入的源文件 '" + path + "'")
                    continue
                }
                if !containsStr(files, p) {
                    files.add(p)
                }
            } else if !resolvePackageImport(path, t, testMode, files) {
                bag.error(f, 0, 0, "F0005",
                          "无法找到模块 '" + path + "'（包路径指向 modules/ 下的目录，" +
                          "先查工程 modules/ 再查编译器 modules/）")
            }
        }
    }
}

/* 编译器自身映像的内容指纹（FNV-1a 32 位）：作为 .yar 缓存的兼容版本号。
 * 只取文件大小不足以区分不同构建（大小相同 → 旧缓存误命中，接口表/布局过期
 * 会造成运行期崩溃），这里对整个可执行文件做一次内容哈希。 */
function compilerFingerprint(): int {
    var path = os.argv(0)
    if path.length == 0 || !fileExists(path) {
        return fileSize(path) & 4294967295
    }
    var bytes = fileReadBytes(path)
    if bytes == nil {
        return fileSize(path) & 4294967295
    }
    var h = 2166136261
    var n = bytes.length()
    var i = 0
    while i < n {
        h = ((h ^ bytes.getUint8(i)) * 16777619) & 4294967295
        i += 1
    }
    return h
}

/* 符号命名规则（与 codegen.Cg 的 pkgPrefix 一致）：runtime 与用户单元无前缀 */function pkgPrefixOf(pkg: string): string {
    if pkg.length == 0 || pkg == "runtime" {
        return ""
    }
    return pkg + "_"
}

/* export function 的导出条目："导出名 内部符号名" */
function exportPairs(sema: Sema): Vector<string> {
    var out: Vector<string> = []
    for s in sema.exports {
        var nm = s.cname
        if nm.length == 0 {
            nm = s.name
        }
        out.add(s.name + " " + "_YI_F_" + pkgPrefixOf(s.pkg) + nm)
    }
    return out
}

function baseNameOf(p: string): string {
    var i = p.length - 1
    while i >= 0 {
        var c = p.charCodeAt(i)
        if c == '/' || c == '\\' {
            return p.substring(i + 1, p.length - i - 1)
        }
        i -= 1
    }
    return p
}

/* 编译一个单元（用户单元 unit=""，库单元 unit="runtime"/"fs"…），产出 .o */
function buildOneUnit(sema: Sema, pf: Platform, bag: DiagBag, target: Target,
                      selfHosted: bool, unit: string, emitMain: bool,
                      outBase: string, tag: string, verbose: bool, leakCheck: bool,
                      memLeak: bool, keepAsm: bool): string {
    var out: Vector<string> = []
    var be = new BackendTable().create(target.arch, target.os, out)
    var cg = new Cg(sema, emitMain, be, pf, out)
    cg.selfHosted = selfHosted
    cg.targetOs = target.os
    cg.targetArch = target.arch
    cg.unitPkg = unit
    cg.leakCheck = leakCheck
    cg.memLeak = memLeak
    cg.generate()
    if cg.errors > 0 {
        print("yi: 代码生成失败（" + tag + " 单元，" + (string)cg.errors + " 处）")
        return ""
    }
    var asmPath = outBase + "." + tag + ".s"
    /* 汇编文本默认不落盘（自举规模下 38 万行，写盘还要多占一份内存/IO）：
     * 汇编器直接吃内存里的行数组，只有 --keep / -v 需要保留 .s 供人看。 */
    if keepAsm {
        cg.writeTo(asmPath)
    }
    var asm = new X64Asm(asmPath, out, bag)
    if !asm.assemble() {
        print("[asm] 单元 " + tag + " 汇编失败，错误 " + (string)asm.errors + " 处")
        return ""
    }
    var objPath = outBase + "." + tag + ".o"
    fileWriteBytes(objPath, asm.objBytes())
    /* 调试信息旁文件：符号表 + 行号表（偏移相对本单元 .text） */
    asm.writeDbg(objPath + ".dbg")
    if verbose {
        print("[单元] " + tag + "：" + (string)out.length + " 行汇编 → " + objPath)
    }
    return objPath
}

/* ------------------------------------------------------------ 调试信息合并 */

function dbgFields(ln: string): Vector<string> {
    var out: Vector<string> = []
    var cur = ""
    var i = 0
    while i < ln.length {
        if ln.charCodeAt(i) == ' ' {
            out.add(cur)
            cur = ""
        } else {
            cur = cur + ln.substring(i, 1)
        }
        i += 1
    }
    out.add(cur)
    return out
}

function dbgInt(s: string): int {
    var v = 0
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c < '0' || c > '9' {
            return v
        }
        v = v * 10 + (c - 48)
        i += 1
    }
    return v
}

function dbgHex(v: int): string {
    var digits = "0123456789abcdef"
    var n = v
    if n <= 0 {
        return "0x0"
    }
    var out = ""
    while n > 0 {
        out = digits.substring(n % 16, 1) + out
        n = n / 16
    }
    return "0x" + out
}

/* 把各单元的 .dbg（相对偏移）叠加 .text 最终基址，合并成最终 .dbg 与 .map */
function writeDbgFiles(exePath: string, objs: Vector<string>, ld: PeLinker): void {
    var imageBase = 0x140000000
    if ld != nil {
        imageBase = ld.imageBase
    }
    var fileTab: Vector<string> = []
    var fmap = new Map<string, int>()
    var symLines: Vector<string> = []
    var lineLines: Vector<string> = []
    var mapLines: Vector<string> = []
    var i = 0
    while i < objs.length {
        var baseRva = 0
        if ld != nil {
            baseRva = ld.textRvaAt(i)
        }
        var dp = objs[i] + ".dbg"
        if baseRva > 0 && fileExists(dp) {
            var textLen = 0
            var src = fileReadText(dp).split("\n")
            var k = 0
            while k < src.length {
                var ln = src[k]
                if ln.startsWith("TEXTLEN ") {
                    textLen = dbgInt(ln.substring(8, ln.length - 8))
                } else if ln.startsWith("FILE ") {
                    var f = dbgFields(ln)
                    if f.length >= 3 {
                        fmap[(string)i + ":" + f[1]] = fileTab.length
                        fileTab.add(f[2])
                    }
                } else if ln.startsWith("SYM ") {
                    var s1 = dbgFields(ln)
                    if s1.length >= 3 {
                        symLines.add(s1[1] + " " + (string)(imageBase + baseRva + dbgInt(s1[2])))
                    }
                } else if ln.startsWith("LINE ") {
                    var s2 = dbgFields(ln)
                    if s2.length >= 4 {
                        var key = (string)i + ":" + s2[2]
                        var ni = 0
                        if fmap.has(key) {
                            ni = fmap[key]
                        }
                        lineLines.add((string)(imageBase + baseRva + dbgInt(s2[1])) + " " +
                                      (string)ni + " " + s2[3])
                    }
                }
                k += 1
            }
        }
        i += 1
    }

    /* 分批写盘：行号表在大工程下可达几十万行，逐行字符串累加是 O(n^2) */
    var dbgPath = replaceExt(exePath, ".dbg")
    var dbgOut: Vector<string> = []
    dbgOut.add("# YI DEBUG 1")
    dbgOut.add("IMAGEBASE " + dbgHex(imageBase))
    var fi = 0
    while fi < fileTab.length {
        dbgOut.add("FILE " + (string)fi + " " + fileTab[fi])
        fi += 1
    }
    for e in symLines {
        var p = dbgFields(e)
        if p.length >= 2 {
            dbgOut.add("SYM " + dbgHex(dbgInt(p[1])) + " " + p[0])
        }
    }
    for e2 in lineLines {
        var q = dbgFields(e2)
        if q.length >= 3 {
            dbgOut.add("LINE " + dbgHex(dbgInt(q[0])) + " " + q[1] + " " + q[2])
        }
    }
    writeLinesBatched(dbgPath, dbgOut)

    var mapPath = replaceExt(exePath, ".map")
    var mapOut: Vector<string> = []
    mapOut.add("# YI 链接映射（函数符号，按单元顺序）")
    mapOut.add("IMAGEBASE " + dbgHex(imageBase))
    for e3 in mapLines {
        mapOut.add(e3)
    }
    for e4 in symLines {
        var r = dbgFields(e4)
        if r.length >= 2 {
            mapOut.add(dbgHex(dbgInt(r[1])) + "  " + r[0])
        }
    }
    writeLinesBatched(mapPath, mapOut)
}

/* 按包分单元编译并链接：runtime 与每个 modules/<包> 各自一个目标文件，
 * 命中的 .yar 缓存直接复用（跳过代码生成与汇编）。 */
function buildUnits(sema: Sema, bag: DiagBag, o: Options, target: Target, selfHosted: bool,
                    files: Vector<string>, wantMain: bool, outBase: string): void {
    var pf = new PlatformTable().create(target.arch, target.os)

    /* 分组："" 用户单元；"runtime" 运行时；其它为 modules 下的包名 */
    var units: Vector<string> = []
    var groups: Map<string, Vector<string>> = new Map<string, Vector<string>>()
    for f in files {
        var pkg = pkgOfPath(f)
        if !groups.has(pkg) {
            groups[pkg] = []
            units.add(pkg)
        }
        groups[pkg].add(f)
    }

    var cache = new YarCache(o.cacheDir)
    if !o.noCache {
        cache.prepare()
    }
    /* 缓存指纹：编译器自身映像的 FNV-1a 内容哈希。
     * 以前只用文件大小，编译器改动后大小恰好相同时会误命中旧缓存
     * （典型症状：模块单元里过期的接口表/布局被复用 → 接口调用崩溃）。
     * 再异或「全局接口签名」：库单元内嵌 itab 与接口 id 这些全局事实，
     * 同一份库源在不同程序里被分到不同接口集合时也必须失效。 */
    var buildId = compilerFingerprint() ^ sema.ifaceSignature()

    /* 中间产物统一放 <仓库根>/compiler/build/tmp，避免污染源码目录 */
    var rtRoot = findRtRoot()
    var bdir = rtRoot + "compiler/build"
    if !fileExists(bdir) {
        fs.mkdir(bdir)
    }
    var tdir = bdir + "/tmp"
    if !fileExists(tdir) {
        fs.mkdir(tdir)
    }
    var tagBase = tdir + "/" + fileOf(replaceExt(outBase, ""))

    var objs: Vector<string> = []
    var locks: Vector<string> = []

    /* 用户单元（永不缓存） */
    var userObj = buildOneUnit(sema, pf, bag, target, selfHosted, "", wantMain, tagBase, "user",
                               o.verbose, o.leakCheck, o.memLeak, o.keep)
    if userObj.length == 0 {
        os.exit(1)
    }
    objs.add(userObj)
    locks.add(userObj)
    locks.add(tagBase + ".user.s")

    /* 库单元顺序固定：runtime 先行，其余按首次出现顺序 */
    var order: Vector<string> = []
    if groups.has("runtime") {
        order.add("runtime")
    }
    for u in units {
        if u != "" && u != "runtime" {
            order.add(u)
        }
    }
    for unit in order {
        var srcs = groups[unit]
        var hashes = yar_hashes(srcs)
        var objPath = tagBase + "." + unit + ".o"
        var hit = false
        if !o.noCache {
            var cached = cache.load(unit, target.triple, buildId, hashes)
            if cached != nil {
                fileWriteBytes(objPath, cached)
                hit = true
                if o.verbose {
                    print("[缓存] " + unit + " 命中（" + (string)cached.length() + " 字节，跳过编译）")
                }
            }
        }
        if !hit {
            objPath = buildOneUnit(sema, pf, bag, target, selfHosted, unit, false, tagBase, unit,
                                   o.verbose, false, false, o.keep)
            if objPath.length == 0 {
                os.exit(1)
            }
            if !o.noCache {
                cache.save(unit, target.triple, buildId, hashes, fileReadBytes(objPath))
                if o.verbose {
                    print("[缓存] " + unit + " 已写入 " + cache.pathOf(unit, target.triple))
                }
            }
        }
        objs.add(objPath)
        locks.add(objPath)
        locks.add(tagBase + "." + unit + ".s")
    }

    var exePath = o.output
    if exePath.length == 0 {
        exePath = replaceExt(files[0], target.exeSuffix())
    }
    var okLink = false
    var ld: PeLinker = nil
    if target.os == "windows" {
        ld = new PeLinker("")
        ld.objs = objs
        ld.verbose = o.verbose
        ld.exports = exportPairs(sema)
        ld.dllName = baseNameOf(exePath)
        okLink = ld.link(exePath)
    } else {
        var eld = new ElfLinker("")
        eld.objs = objs
        eld.verbose = o.verbose
        eld.bare = target.isBare()
        okLink = eld.link(exePath)
    }
    if !okLink {
        print("yi: 链接失败")
        os.exit(1)
    }
    /* 生成调试信息：<exe>.dbg（符号表 + 行号表）与 <exe>.map（链接映射） */
    writeDbgFiles(exePath, objs, ld)
    if !o.keep {
        for p in locks {
            if fileExists(p) {
                fileRemove(p)
            }
        }
    }
    if o.verbose || o.cmd != "run" {
        print("yi: 生成 " + exePath)
    }
}

/* ------------------------------------------------------------ 清理 */

/* 递归收集 dir 下的 .y 源文件（子目录如 net/http、net/mqtt 也要收进来） */
function collectYFiles(dir: string, out: Vector<string>): void {
    var names = fileListDir(dir)
    if names.length == 0 {
        return
    }
    var ls = names.split("\n")
    var i = 0
    while i < ls.length {
        var nm = ls[i]
        if nm.length > 0 {
            var p = dir + "/" + nm
            if nm.endsWith(".y") {
                if !containsStr(out, p) {
                    out.add(p)
                }
            } else {
                collectYFiles(p, out)
            }
        }
        i += 1
    }
}

/* ------------------------------------------------------- y.mod 通配符 */

/* 通配符匹配：'*' 匹配任意串，'?' 匹配单个字符（大小写敏感） */
function globMatch(pat: string, name: string): bool {
    var p = 0
    var n = 0
    var star = -1
    var mark = 0
    while n < name.length {
        if p < pat.length && pat.charCodeAt(p) == '*' {
            star = p
            mark = n
            p += 1
        } else if p < pat.length && (pat.charCodeAt(p) == '?' || pat.charCodeAt(p) == name.charCodeAt(n)) {
            p += 1
            n += 1
        } else if star >= 0 {
            p = star + 1
            mark += 1
            n = mark
        } else {
            return false
        }
    }
    while p < pat.length && pat.charCodeAt(p) == '*' {
        p += 1
    }
    return p == pat.length
}

/* 目录 + 名字；dir 为空时直接用名字（y.mod 内相对路径） */
function joinDirName(dir: string, name: string): string {
    if dir.length == 0 {
        return name
    }
    var c = dir.charCodeAt(dir.length - 1)
    if c == '/' || c == '\\' {
        return dir + name
    }
    return dir + "/" + name
}

/* 非递归：收集 dir 下与 pat 匹配的普通文件 */
function globFilesFlat(dir: string, pat: string, out: Vector<string>): void {
    /* dir 为空表示 y.mod 所在目录（相对路径），列目录要用 "." */
    var names = fileListDir(dir.length == 0 ? "." : dir)
    if names.length == 0 {
        return
    }
    var ls = names.split("\n")
    var i = 0
    while i < ls.length {
        var nm = ls[i]
        if nm.length > 0 {
            var p = joinDirName(dir, nm)
            if fileExists(p) && globMatch(pat, nm) && !containsStr(out, p) {
                out.add(p)
            }
        }
        i += 1
    }
}

/* 递归（**）：收集 dir 及其子目录下与 pat 匹配的普通文件 */
function globFilesDeep(dir: string, pat: string, out: Vector<string>): void {
    var names = fileListDir(dir.length == 0 ? "." : dir)
    if names.length == 0 {
        return
    }
    var ls = names.split("\n")
    var i = 0
    while i < ls.length {
        var nm = ls[i]
        if nm.length > 0 {
            var p = joinDirName(dir, nm)
            if fileExists(p) {
                if globMatch(pat, nm) && !containsStr(out, p) {
                    out.add(p)
                }
            } else {
                globFilesDeep(p, pat, out)
            }
        }
        i += 1
    }
}

/* 字典序比较（按字节码），a < b 返回 true */
function pathLess(a: string, b: string): bool {
    var n = a.length
    if b.length < n {
        n = b.length
    }
    var i = 0
    while i < n {
        var ca = a.charCodeAt(i)
        var cb = b.charCodeAt(i)
        if ca != cb {
            return ca < cb
        }
        i += 1
    }
    return a.length < b.length
}

/* 排序（插入排序），让通配符展开结果不依赖文件系统的目录顺序 */
function sortPaths(xs: Vector<string>): void {
    var i = 1
    while i < xs.length {
        var v = xs[i]
        var j = i - 1
        while j >= 0 && pathLess(v, xs[j]) {
            xs.set(j + 1, xs[j])
            j -= 1
        }
        xs.set(j + 1, v)
        i += 1
    }
}

/* 把 y.mod 的 sources 项并入 out：普通路径原样加入，
 * 含 '*' 的项按通配符展开（'**' 表示连子目录一起收集）。
 * 返回匹配到的文件数（普通路径为 1，通配符没匹配到为 0）。 */
function addSourceItem(mod: ModFile, item: string, out: Vector<string>): int {
    if item.indexOf("*") < 0 {
        var p = mod_join(mod.dir, item)
        if !containsStr(out, p) {
            out.add(p)
        }
        return 1
    }
    /* 拆出目录部分（最后一个分隔符及之前）与文件名模式 */
    var cut = -1
    var i = 0
    while i < item.length {
        var c = item.charCodeAt(i)
        if c == '/' || c == '\\' {
            cut = i
        }
        i += 1
    }
    var dirPart = ""
    var namePat = item
    if cut >= 0 {
        dirPart = item.substring(0, cut + 1)
        namePat = item.substring(cut + 1, item.length - cut - 1)
    }
    /* '**' 表示递归；去掉 '*' 后剩下的就是基础目录（顺带合并重复的分隔符） */
    var deep = dirPart.indexOf("**") >= 0
    var base = ""
    var k = 0
    while k < dirPart.length {
        var c2 = dirPart.charCodeAt(k)
        if c2 != '*' {
            var last = base.length - 1
            var dup = (c2 == '/' || c2 == '\\') &&
                      (last < 0 || base.charCodeAt(last) == '/' || base.charCodeAt(last) == '\\')
            if !dup {
                base = base + dirPart.substring(k, 1)
            }
        }
        k += 1
    }
    var got: Vector<string> = []
    if deep {
        globFilesDeep(mod_join(mod.dir, base), namePat, got)
    } else {
        globFilesFlat(mod_join(mod.dir, base), namePat, got)
    }
    sortPaths(got)
    for g in got {
        if !containsStr(out, g) {
            out.add(g)
        }
    }
    return got.length
}

/* 删除 dir 下文件名以 suffix 结尾的条目（suffix 为空表示全部），返回删除个数 */
function cleanDirFiles(dir: string, suffix: string): int {
    var names = fileListDir(dir)
    if names.length == 0 {
        return 0
    }
    var ls = names.split("\n")
    var n = 0
    var i = 0
    while i < ls.length {
        var nm = ls[i]
        if nm.length > 0 {
            var drop = suffix.length == 0 || nm.endsWith(suffix)
            if drop {
                if fileRemove(dir + "/" + nm) {
                    n += 1
                }
            }
        }
        i += 1
    }
    return n
}

/* y clean：删除工程输出（含 .dbg）、库缓存 .yar、中间产物 */
function doClean(o: Options, mod: ModFile): void {
    var total = 0
    var outs: Vector<string> = []
    if o.output.length > 0 {
        outs.add(o.output)
    } else if mod.present && mod.output.length > 0 {
        outs.add(mod_join(mod.dir, mod.output))
    }
    for p in outs {
        if fileExists(p) {
            if fileRemove(p) {
                total += 1
                print("yi: 已删除 " + p)
            }
        }
        var dbg = replaceExt(p, ".dbg")
        if fileExists(dbg) {
            if fileRemove(dbg) {
                total += 1
                print("yi: 已删除 " + dbg)
            }
        }
        var mapf = replaceExt(p, ".map")
        if fileExists(mapf) {
            if fileRemove(mapf) {
                total += 1
                print("yi: 已删除 " + mapf)
            }
        }
    }
    var cached = cleanDirFiles(o.cacheDir, ".yar")
    if cached > 0 {
        total += cached
        print("yi: 已清理 " + (string)cached + " 个库缓存（" + o.cacheDir + "）")
    }
    var tmpDir = findRtRoot() + "compiler/build/tmp"
    var mids = cleanDirFiles(tmpDir, "")
    if mids > 0 {
        total += mids
        print("yi: 已清理 " + (string)mids + " 个中间文件（" + tmpDir + "）")
    }
    if total == 0 {
        print("yi: 没有需要清理的内容")
    } else {
        print("yi: 清理完成，共 " + (string)total + " 项")
    }
}

/* 递归断开一个 AST 节点的全部引用边。
 * 引用计数无法回收环（Node.ty → T.cls → KClass.node → Node、Node.sym → Sym.owner →
 * KClass.node），所以这里自顶向下把 a/b/c/d、kids、params、tref、ty、sym、ptys 全置空。 */
function releaseNode(n: Node): void {
    if n == nil {
        return
    }
    /* 先把所有子引用取到局部，再断字段 —— 否则循环体一断就不再可达。
     * 节点可能被多处引用（共享子树），第二次进入时这些容器已经是 nil。 */
    var kids = n.kids
    var params = n.params
    if kids == nil {
        kids = []
    }
    if params == nil {
        params = []
    }
    var ca = n.a
    var cb = n.b
    var cc = n.c
    var cd = n.d
    n.kids = nil
    n.params = nil
    n.a = nil
    n.b = nil
    n.c = nil
    n.d = nil
    n.tref = nil
    n.ty = nil
    n.sym = nil
    n.ptys = nil
    n.tparams = nil
    n.where_tps = nil
    n.where_ifs = nil
    n.annotations = nil
    var i = 0
    while i < kids.length {
        releaseNode(kids[i])
        i += 1
    }
    i = 0
    while i < params.length {
        releaseNode(params[i])
        i += 1
    }
    releaseNode(ca)
    releaseNode(cb)
    releaseNode(cc)
    releaseNode(cd)
}

/* 编译完成后释放整棵 AST 与符号表：AST 走一遍断开引用，类表清空成员表并断开
 * KClass ↔ Node / KClass ↔ T 的反向边，最后清空语义分析器的所有容器。 */
/* 断开一个符号（Sym）的全部引用：声明节点、所属类、类型、重载表、thunk。
 * Sym.decl / Sym.defNode 指向 AST，Sym.ty → T → cls → KClass → Sym 又是环，
 * 两边都得断，否则清完 AST 也回收不了。 */
function releaseSym(s: Sym): void {
    if s == nil {
        return
    }
    s.decl = nil
    s.defNode = nil
    s.owner = nil
    s.ty = nil
    s.ret = nil
    s.ovs = nil
    s.ptypes = []
    s.params = []
}

function releaseCompileState(): void {
    var sema = g_sema
    if sema == nil {
        return
    }
    /* 从这里开始整个编译期状态都要拆掉了，不会再有"借用"：把编译期状态逐层释放，
     * 让对象块、data 缓冲与容器元素真正归还内存。 */
    var prog = g_prog
    if prog != nil {
        var top = prog.kids
        prog.kids = nil
        var i = 0
        while i < top.length {
            releaseNode(top[i])
            i += 1
        }
        prog.ty = nil
        prog.sym = nil
        prog.tref = nil
    }
    /* 先按类/函数/全局断开符号，再清容器；顺序反了符号就成了不可达环 */
    var cs = sema.classes
    var j = 0
    while j < cs.length {
        var kc = cs[j]
        if kc != nil {
            var fi = 0
            var fs = kc.fields
            while fi < fs.length {
                releaseSym(fs[fi])
                fi += 1
            }
            fi = 0
            var ms = kc.methods
            while fi < ms.length {
                releaseSym(ms[fi])
                fi += 1
            }
            fi = 0
            var ims = kc.imethods
            while fi < ims.length {
                releaseSym(ims[fi])
                fi += 1
            }
            kc.node = nil
            kc.parent = nil
            kc.fields = []
            kc.methods = []
            kc.imethods = []
            kc.ifaces = []
            kc.tparams = []
            kc.member_map = new Map<string, Sym>()
        }
        j += 1
    }
    var fnl = sema.funcs
    var k = 0
    while k < fnl.length {
        releaseSym(fnl[k])
        k += 1
    }
    fnl = sema.exports
    k = 0
    while k < fnl.length {
        releaseSym(fnl[k])
        k += 1
    }
    for gk in sema.globals {
        releaseSym(sema.globals[gk])
    }
    for ik in sema.insts {
        releaseSym(sema.insts[ik])
    }
    sema.classes = []
    sema.funcs = []
    sema.exports = []
    sema.class_map = new Map<string, KClass>()
    sema.globals = new Map<string, Sym>()
    sema.alias_trefs = new Map<string, TypeRef>()
    sema.alias_map = new Map<string, T>()
    sema.imports = new Map<string, string>()
    sema.scopes = []
    sema.outer_scopes = []
    sema.insts = new Map<string, Sym>()
    sema.pending = []
    sema.lam_stack = []
    sema.cur_wheres = new Map<string, KClass>()
    sema.cur_tparams = []
    sema.cur_class = nil
    sema.cur_fn = nil
    sema.cur_ret = nil
    sema.cur_lambda = nil
    sema.t_void = nil
    sema.t_int = nil
    sema.t_uint = nil
    sema.t_bool = nil
    sema.t_float = nil
    sema.t_string = nil
    sema.t_any = nil
    sema.t_nil = nil
    sema.t_err = nil
    sema.prog = nil
    sema.bag = nil
    g_sema = nil
    g_prog = nil
}

function main(): void {
    runMain()
    /* 编译产物已写完：先释放编译期结构，再让 --memleak 的退出报告统计。
     * YI_KEEP_STATE=1 可跳过（排查"释放后仍然崩溃/行为变化"时用）。 */
    if os.getenv("YI_KEEP_STATE") == "" {
        releaseCompileState()
    }
}

function runMain(): void {
    var bag = new DiagBag()
    var o = new Options()
    parseArgs(o, bag)
    if o.wantHelp {
        usage()
        return
    }
    if o.wantVersion {
        print("yi 1.0.0：YI 语言正式编译器（YI 实现，内置 x86-64 后端）")
        return
    }
    var table = new TargetTable()
    if o.wantTargets {
        table.printAll()
        return
    }
    if bag.hasErrors() {
        finish(bag)
        return
    }

    /* 工程说明：yi.mod（YAML 子集）提供默认目标、入口与源文件列表 */
    if o.cacheDir.length == 0 {
        o.cacheDir = findRtRoot() + "compiler/build/cache"
    }
    var mod = ModFile.find()
    /* y clean：清理库缓存、输出文件与中间产物 */
    if o.cmd == "clean" {
        doClean(o, mod)
        return
    }
    if o.wantInfo {
        mod.describe()
        return
    }
    /* y build：必须按当前目录的 y.mod 构建 */
    if o.cmd == "build" {
        if !mod.present {
            bag.error("yi", 0, 0, "C0007", "当前目录没有 y.mod：y build 需要在工程目录执行")
            finish(bag)
            return
        }
        if o.inputs.length > 0 {
            bag.error("yi", 0, 0, "C0008", "y build 不接受源文件参数（源文件请写进 y.mod 的 sources）")
            finish(bag)
            return
        }
    }
    if o.inputs.length == 0 && mod.present && mod.entry.length > 0 {
        o.inputs.add(mod_join(mod.dir, mod.entry))
        for s in mod.sources {
            if addSourceItem(mod, s, o.inputs) == 0 {
                bag.error("yi", 0, 0, "C0012", "y.mod 的 sources 项 '" + s + "' 没有匹配到源文件")
            }
        }
        if o.output.length == 0 {
            o.output = mod_join(mod.dir, mod.output)
        }
        if o.verbose {
            print("yi: 使用工程说明 " + mod.path + "（入口 " + mod.entry + "，" +
                  (string)o.inputs.length + " 个源文件）")
        }
    }
    /* 依赖模块：deps / modules 里的每个名字都自动收集
     * modules/<包>/ 下的全部 .y（含子目录，如 net/http、net/mqtt），
     * 也接受直接写的目录路径；平台后缀不匹配的文件由 gatherInputs 过滤。 */
    if mod.present {
        var root = findRtRoot()
        var deps: Vector<string> = []
        for d in mod.deps {
            deps.add(d)
        }
        for d2 in mod.modules {
            deps.add(d2)
        }
        for d3 in deps {
            /* 目录不能用 rt_file_exists 判定（只认普通文件），
             * 直接按 listDir 收集：空目录/不存在都会安静返回。
             * 依次尝试 modules/<名>、<根>/<名>、y.mod 同级目录。 */
            var before = o.inputs.length
            collectYFiles(root + "modules/" + d3, o.inputs)
            if o.inputs.length == before {
                collectYFiles(root + d3, o.inputs)
            }
            if o.inputs.length == before {
                collectYFiles(mod_join(mod.dir, d3), o.inputs)
            }
            if o.inputs.length == before {
                bag.error("yi", 0, 0, "C0009", "找不到依赖模块 '" + d3 + "'（查找 " +
                          root + "modules/" + d3 + "、" + root + d3 + " 与 " +
                          mod_join(mod.dir, d3) + "）")
            }
        }
        if o.verbose && deps.length > 0 {
            print("yi: 依赖模块 " + (string)deps.length + " 个，累计 " +
                  (string)o.inputs.length + " 个源文件")
        }
    }
    if o.inputs.length == 0 {
        usage()
        os.exit(2)
    }

    /* y run：编译后立即运行。产物写到 compiler/build/tmp，参数原样透传 */
    if o.cmd == "run" {
        if o.emit.length > 0 || o.lib {
            bag.error("yi", 0, 0, "C0010", "y run 不能与 --emit=* / --lib 同时使用")
            finish(bag)
            return
        }
    }

    /* --noabi：不依赖任何 ABI/CRT，等价于 --platform none（裸机目标） */
    if o.noAbi {
        o.platformName = "none"
    }

    var target = resolveTarget(o, mod, table, bag)
    if target == nil {
        finish(bag)
        return
    }
    if o.cmd == "run" {
        /* 只能运行本机可执行文件：放在 buildUnits 之前决定路径 */
        if target.arch != "x64" || target.os != hostOsName() {
            bag.error("yi", 0, 0, "C0011", "y run 只能运行本机目标（当前 " +
                      target.triple + "，本机 " + hostOsName() + "-x64）")
            finish(bag)
            return
        }
        var runDir = findRtRoot() + "compiler/build/tmp"
        if !fileExists(runDir) {
            fs.mkdir(runDir)
        }
        o.output = runDir + "/run_" + stemOf(fileOf(o.inputs[0])) + target.exeSuffix()
    }

    var files = gatherInputs(o, target, bag)
    if bag.hasErrors() {
        finish(bag)
        return
    }
    if files.length == 0 {
        bag.error("yi", 0, 0, "C0006", "没有可编译的源文件")
        finish(bag)
        return
    }
    /* 自研运行时：x86-64 目标把 modules/runtime/ 的 YI 实现并入编译单元，
     * 因此链接阶段不再需要 bootstrap/libyirt.a。
     * 平台相关部分按目标系统选择：plat_<os>.y 与 sys_<os>.y。 */
    var selfHosted = target.arch == "x64" &&
                     (target.os == "windows" || target.os == "linux" || target.os == "none")
    if selfHosted {
        var hasRt = false
        for f0 in files {
            if pkgOfPath(f0) == "runtime" {
                hasRt = true
            }
        }
        if !hasRt {
            var rtRoot = findRtRoot()
            var rtFiles: Vector<string> = [rtRoot + "modules/runtime/core.y",
                                          rtRoot + "modules/runtime/const.y",
                                          rtRoot + "modules/runtime/type.y",
                                          rtRoot + "modules/runtime/object.y",
                                          rtRoot + "modules/runtime/string.y",
                                          rtRoot + "modules/runtime/mem.y",
                                          rtRoot + "modules/runtime/buffer.y",
                                          rtRoot + "modules/runtime/memleak.y",
                                          rtRoot + "modules/runtime/gc.y",
                                          rtRoot + "modules/runtime/any.y",
                                          rtRoot + "modules/runtime/print.y",
                                          rtRoot + "modules/runtime/array.y",
                                          rtRoot + "modules/runtime/error.y",
                                          rtRoot + "modules/runtime/event.y",
                                          /* 容器（原 collection 包，已并入 runtime） */
                                          rtRoot + "modules/runtime/common.y",
                                          rtRoot + "modules/runtime/vector.y",
                                          rtRoot + "modules/runtime/set.y",
                                          rtRoot + "modules/runtime/map.y",
                                          rtRoot + "modules/runtime/list.y",
                                          /* 基础类型的类视图（编译期绑定，不装箱） */
                                          rtRoot + "modules/runtime/bool.y",
                                          rtRoot + "modules/runtime/int.y",
                                          rtRoot + "modules/runtime/float.y"]
            for rf in rtFiles {
                if fileExists(rf) && !containsStr(files, rf) {
                    files.add(rf)
                }
            }
        }
        /* 字节流（io）、文件系统（fs）、数学（math）、strconv、reflect/type、os 等
         * 不再自动并入：由源码里的 import 声明按需引入（runtime 自己会 import
         * os/strconv/reflect，因此这些依赖仍然会自动跟着运行时进来）。 */
    }
    /* import 解析放在基础库并入之后：runtime 自身的 import
     * （os、strconv、math、reflect/type …）也要按同样规则展开 */
    expandImports(files, bag, target, o.testMode)
    if bag.hasErrors() {
        finish(bag)
        return
    }
    if o.verbose {
        print("yi: 目标 " + target.describe())
        print("yi: 编译单元 " + (string)files.length + " 个文件")
        for f in files {
            print("  [unit] " + f)
        }
    }

    if o.emit == "tokens" {
        dumpTokens(files[0], bag)
        finish(bag)
        return
    }

    /* 语法分析：每个文件单独解析后合并为一个模块 */
    var prog = new Node("program", 1, 1)
    var total_tokens = 0
    var has_main = false
    for f in files {
        var src = new SourceText(f)
        if !src.present {
            bag.error(f, 0, 0, "F0001", "无法读取源文件")
            continue
        }
        if src.isEmpty() {
            bag.warn(f, 1, 1, "F0002", "空源文件")
        }
        var lx = new Lexer(f, src.text, bag)
        lx.scanAll()
        total_tokens += lx.toks.length
        var ps = new Parser(f, lx.toks, bag)
        var one = ps.parse()
        var pkg = pkgOfPath(f)
        for d in one.kids {
            d.pkg = pkg
            if d.kind == "function" && d.name == "main" {
                has_main = true
            }
            prog.kids.add(d)
        }
        if o.verbose {
            print("[语法] " + f + "：" + (string)one.kids.length + " 个顶层声明，" +
                  (string)src.lineCount() + " 行")
        }
    }
    if bag.hasErrors() {
        finish(bag)
        return
    }

    if o.emit == "ast" {
        print("yi: 语法树（" + (string)files.length + " 个文件，" + (string)total_tokens + " 个词法单元）")
        dumpDecls(prog)
        finish(bag)
        return
    }

    /* 语义分析：字长与对象头大小随目标变化（32 位目标指针 4 字节） */
    var word = 8
    if target.arch == "x86" || target.arch == "arm" {
        word = 4
    }
    var hdr = 24
    if word == 4 {
        hdr = 20
    }
    var sema = new Sema(files[0], prog, bag, word, hdr)
    /* 交给 main 收尾时释放（见 releaseCompileState） */
    g_sema = sema
    g_prog = prog
    var ok = sema.analyze()
    if !ok || bag.hasErrors() {
        finish(bag)
        return
    }
    if o.verbose {
        print("[语义] 类型 " + (string)sema.classes.length + " 个，函数 " +
              (string)sema.funcs.length + " 个")
    }
    if !has_main && !o.lib && !o.testMode {
        bag.error(files[0], 1, 1, "C0004", "未找到入口函数 'main'（库编译请加 --lib）")
        finish(bag)
        return
    }

    if o.verbose || o.cmd != "run" {
        print("yi: 前端通过 —— " + (string)files.length + " 个文件，" + (string)total_tokens +
              " 个词法单元，目标 " + target.triple)
    }

    if o.emit == "check" {
        return
    }

    /* 优化：多 pass 管线（-O 等级控制，--no-opt 等价 -O0） */
    if o.optLevel > 0 {
        var opt = new Opt(sema, o.optLevel)
        opt.optimize()
        if o.verbose {
            var lvName = "O" + (string)o.optLevel
            if o.optLevel == 4 {
                lvName = "Os"
            }
            print("[优化] -" + lvName + "：" + opt.stats())
        }
    }

    /* 代码生成 */
    var testCount = 0
    for d in prog.kids {
        if d.kind == "test" {
            testCount += 1
        }
    }
    if !has_main && !o.lib && testCount == 0 {
        bag.error(files[0], 1, 1, "C0004", "未找到入口函数 'main'（库编译请加 --lib）")
        finish(bag)
        return
    }
    var wantMain = !o.lib && o.emit != "asm" && (has_main || testCount > 0)
    /* 自研工具链：x86-64 由 YI 自己汇编成 COFF 并链接
     *   Windows → PE32+（pe.y）
     *   Linux   → ELF64 静态可执行（elf.y） */
    var nativeX64 = target.arch == "x64" &&
                    (target.os == "windows" || target.os == "linux" || target.os == "none")
    var outBase = o.output
    if outBase.length == 0 {
        outBase = files[0]
    }
    /* 正常可执行文件构建：modules/runtime/ 与 modules/<包>/ 分单元编译并走 .yar 缓存；
     * --emit=* / --lib 保持"单单元"行为（便于查看完整汇编/目标文件）。 */
    if nativeX64 && o.emit == "" && !o.lib {
        buildUnits(sema, bag, o, target, selfHosted, files, wantMain, outBase)
        if o.cmd == "run" {
            runBuilt(o)
        }
        return
    }

    /* 选择平台与指令后端：同一份 AST 走不同实现 */
    var pf = new PlatformTable().create(target.arch, target.os)
    var out: Vector<string> = []
    var be = new BackendTable().create(target.arch, target.os, out)
    var cg = new Cg(sema, wantMain, be, pf, out)
    cg.selfHosted = selfHosted
    cg.targetOs = target.os
    cg.targetArch = target.arch
    cg.leakCheck = o.leakCheck
    cg.memLeak = o.memLeak
    cg.generate()
    if cg.errors > 0 {
        print("yi: 代码生成失败（" + (string)cg.errors + " 处）")
        os.exit(1)
    }

    var asmPath = replaceExt(outBase, ".s")
    cg.writeTo(asmPath)
    if o.verbose {
        print("[代码生成] " + target.arch + " 后端 / " + pf.osName() + " 平台，" +
              (string)out.length + " 行汇编")
    }
    if o.emit == "asm" {
        print(asmPath)
        return
    }

    if nativeX64 {
        var asm = new X64Asm(files[0], out, bag)
        if !asm.assemble() {
            finish(bag)
            return
        }
        var objPath = replaceExt(outBase, ".o")
        if o.lib {
            objPath = o.output
            if objPath.length == 0 {
                objPath = replaceExt(files[0], ".yo")
            }
        }
        fileWriteBytes(objPath, asm.objBytes())
        asm.writeDbg(objPath + ".dbg")
        if o.verbose {
            print("[汇编] COFF 目标文件 " + objPath)
        }
        if o.emit == "obj" {
            print(objPath)
            if !o.keep {
                fileRemove(asmPath)
            }
            return
        }
        if o.lib {
            print(objPath)
            if !o.keep {
                fileRemove(asmPath)
            }
            return
        }
        var exePath = o.output
        if exePath.length == 0 {
            exePath = replaceExt(files[0], target.exeSuffix())
        }
        var okLink = false
        var ld: PeLinker = nil
        if target.os == "windows" {
            ld = new PeLinker(objPath)
            ld.verbose = o.verbose
            ld.exports = exportPairs(sema)
            ld.dllName = baseNameOf(exePath)
            okLink = ld.link(exePath)
        } else {
            var eld = new ElfLinker(objPath)
            eld.verbose = o.verbose
            eld.bare = target.isBare()
            okLink = eld.link(exePath)
        }
        if !okLink {
            print("yi: 链接失败")
            os.exit(1)
        }
        var oneProps: Vector<string> = []
        oneProps.add(objPath)
        writeDbgFiles(exePath, oneProps, ld)
        if !o.keep {
            fileRemove(asmPath)
            fileRemove(objPath)
            if fileExists(objPath + ".dbg") {
                fileRemove(objPath + ".dbg")
            }
        }
        print("yi: 生成 " + exePath)
        return
    }

    /* x86-32：自带汇编器产出 COFF i386 目标文件（链接需 32 位运行时） */
    if target.arch == "x86" && target.os != "darwin" {
        var a32 = new X86Asm(files[0], out, bag)
        if !a32.assemble() {
            finish(bag)
            return
        }
        var o32 = replaceExt(outBase, ".o")
        if o.lib {
            o32 = o.output
            if o32.length == 0 {
                o32 = replaceExt(files[0], ".yo")
            }
        }
        fileWriteBytes(o32, a32.objBytes())
        if o.verbose {
            print("[汇编] COFF i386 目标文件 " + o32)
        }
        if o.emit == "obj" || o.lib {
            print(o32)
            if !o.keep {
                fileRemove(asmPath)
            }
            return
        }
        print("yi: 已生成 " + o32 + "（x86-32 目标文件；本机没有 32 位运行时，未链接）")
        if !o.keep {
            fileRemove(asmPath)
        }
        return
    }

    /* arm64：自带汇编器产出 COFF ARM64 目标文件 */
    if target.arch == "arm64" && target.os != "darwin" {
        var a64 = new Arm64Asm(files[0], out, bag)
        if !a64.assemble() {
            finish(bag)
            return
        }
        var o64 = replaceExt(outBase, ".o")
        if o.lib {
            o64 = o.output
            if o64.length == 0 {
                o64 = replaceExt(files[0], ".yo")
            }
        }
        fileWriteBytes(o64, a64.objBytes())
        if o.verbose {
            print("[汇编] COFF ARM64 目标文件 " + o64)
        }
        if o.emit == "obj" || o.lib {
            print(o64)
            if !o.keep {
                fileRemove(asmPath)
            }
            return
        }
        print("yi: 已生成 " + o64 + "（arm64 目标文件；该架构的链接器尚未实现）")
        if !o.keep {
            fileRemove(asmPath)
        }
        return
    }

    /* armv7：自带汇编器产出 COFF ARM 目标文件 */
    if target.arch == "arm" && target.os != "darwin" {
        var aarm = new ArmAsm(files[0], out, bag)
        if !aarm.assemble() {
            finish(bag)
            return
        }
        var oarm = replaceExt(outBase, ".o")
        if o.lib {
            oarm = o.output
            if oarm.length == 0 {
                oarm = replaceExt(files[0], ".yo")
            }
        }
        fileWriteBytes(oarm, aarm.objBytes())
        if o.verbose {
            print("[汇编] COFF ARM 目标文件 " + oarm)
        }
        if o.emit == "obj" || o.lib {
            print(oarm)
            if !o.keep {
                fileRemove(asmPath)
            }
            return
        }
        print("yi: 已生成 " + oarm + "（armv7 目标文件；该架构的链接器尚未实现）")
        if !o.keep {
            fileRemove(asmPath)
        }
        return
    }

    /* riscv64：自带汇编器产出 COFF RV64 目标文件 */
    if target.arch == "riscv" && target.os != "darwin" {
        var arv = new RiscvAsm(files[0], out, bag)
        if !arv.assemble() {
            finish(bag)
            return
        }
        var orv = replaceExt(outBase, ".o")
        if o.lib {
            orv = o.output
            if orv.length == 0 {
                orv = replaceExt(files[0], ".yo")
            }
        }
        fileWriteBytes(orv, arv.objBytes())
        if o.verbose {
            print("[汇编] COFF RV64 目标文件 " + orv)
        }
        if o.emit == "obj" || o.lib {
            print(orv)
            if !o.keep {
                fileRemove(asmPath)
            }
            return
        }
        print("yi: 已生成 " + orv + "（riscv64 目标文件；该架构的链接器尚未实现）")
        if !o.keep {
            fileRemove(asmPath)
        }
        return
    }

    /* 汇编：库编译直接产出 .yo，可执行文件产出 .o */
    var objPath = replaceExt(outBase, ".o")
    if o.lib {
        objPath = o.output
        if objPath.length == 0 {
            objPath = replaceExt(files[0], ".yo")
        }
    }
    /* 工具链：Windows x64 用本机 MinGW，其余目标需要交叉工具链 */
    if !pf.localToolchain() {
        print("yi: 已生成 " + target.arch + "-" + pf.osName() + " 汇编：" + asmPath)
        print("    本机缺少该目标的工具链，未汇编/链接。")
        print("    " + pf.hint())
        return
    }
    var rc = runCmd(pf.assembleCmd(asmPath, objPath, target.triple), o.verbose)
    if rc != 0 {
        print("yi: 汇编失败")
        os.exit(1)
    }

    if o.lib {
        print(objPath)
        if !o.keep {
            fileRemove(asmPath)
        }
        return
    }

    var exePath = o.output
    if exePath.length == 0 {
        exePath = replaceExt(files[0], target.exeSuffix())
    }
    var rt = ""
    for cand in pf.runtimeLibs() {
        if fileExists(cand) {
            rt = cand
        }
    }
    if rt.length == 0 {
        print("yi: 未找到运行时库（" + pf.osName() + " 目标；请按 README 交叉构建 libyirt）")
        os.exit(1)
    }
    var rc2 = runCmd(pf.linkCmd(objPath, rt, exePath, target.triple), o.verbose)
    if rc2 != 0 {
        print("yi: 链接失败")
        os.exit(1)
    }
    if !o.keep {
        fileRemove(asmPath)
        fileRemove(objPath)
    }
    print("yi: 生成 " + exePath)
}
