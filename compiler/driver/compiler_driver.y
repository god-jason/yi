// ============================================================================
// compiler / driver —— 编译驱动
//
// 模式：
//   build（默认）  解析 → 语义 → MIR → x64 机器码 → PE 可执行文件
//   check          只做前端与语义检查，打印统计
//   ast / tokens   仅解析、仅词法（调试用）
//
// 每个阶段结束都会释放上一阶段的中间结构（源码文本、类信息、MIR），
// 保证峰值内存只与"当前阶段"相关。
// ============================================================================

import "backend" { MirCodeGenerator, create_mir_code_generator }
import "backend/arm" { Arm64AsmAssembler, Arm64CodeGenerator, ArmAsmAssembler, ArmCodeGenerator, Thumb1AsmAssembler, ThumbAsmAssembler }
import "backend/loongarch" { La64AsmAssembler, La64CodeGenerator }
import "backend/mips" { MipsAsmAssembler, MipsCodeGenerator }
import "backend/riscv" { RiscvAsmAssembler, RiscvCodeGenerator }
import "backend/x86" { AssemblyAssembler, X64CodeGenerator, X86CodeGenerator }
import "common" { CountingDiagnosticSink, DiagnosticBag, MemoryTextSink, SourceFile, StdioTextSink, StringPool, TextSink }
import "frontend" { AstPrinter, BoolLiteralExpr, FunctionDeclNode, GlobalVarDeclNode, IntLiteralExpr, Lexer, ParameterNode, Parser, ProgramDeclNode }
import "linker" { CoffLinker, Elf64ExecWriter }
import "mir" { MirBuilder, MirDecl, MirFunction, MirInstr, MirOpcode, MirParsedModule, MirTextParser, mir_accessor_method_name, mir_function_symbol, mir_function_symbol_of, mir_init_symbol_of, mir_method_symbol, mir_quote_string }
import "optimize" { BranchSimplifyPass, ConstantFoldingPass, CopyPropagationPass, DeadCodePass, MirPassManager, StrengthReducePass }
import "semantic" { MethodInfo, ModuleLoader, SemanticAnalyzer, SemanticContext, Symbol, SymbolKind, TargetInfo, g_isolate_root, qualify_name }

import "fs"
import "os"
import "thread"

/* ===== 自举调试：CRT 堆完整性自检 =====
 * y2 生成的代码用 calloc 直接分配对象，踩坏 CRT 堆后 calloc 会随机返 NULL，
 * 表现为 y2p 自举时非确定性 SIGSEGV。在各阶段周期性调 _heapchk()，损坏时
 * 打印当前阶段并 abort，便于在 gdb 里缩小范围。正常构建可整段删除。 */
export extern function _heapchk(): int
export extern function abort()

export var g_dbg_hc_n: int = 0
export var g_dbg_last_label: string = ""
/* _heapchk() 返回 32 位 int，_HEAPOK = -2 = 0xFFFFFFFE。y2 的 int 是 64 位，
 * 返回值被零扩展成 4294967294，和字面量 -2（0xFFFFFFFFFFFFFFFE）不相等，
 * 所以必须用低 32 位掩码比较，否则会把健康堆误判成损坏。 */
export function heap_ok(r: int): bool {
    return (r & 4294967295) == 4294967294
}
/* 每次都查：用于需要精确定位的热点（如逐文件解析）。 */
export function dbg_hc_check(label: string) {
    /* 默认关闭：_heapchk() 要遍历整份 CRT 堆，在千万级分配下会把编译时间拖到
     * 分钟级（自举时看起来像"卡死"）。排查堆损坏时把下面两行注释还原即可。 */
    if true {
        return
    }
    g_dbg_last_label = label
    var r = _heapchk()
    print("HC " + label + "=" + (string)r)
    if heap_ok(r) {
        return
    }
    print("HC CORRUPT label=" + label)
    abort()
}
/* 节流查：每 10 次调一次 _heapchk，用于大循环（MIR / 代码生成）。 */
export function dbg_hc(label: string) {
    if true {
        return
    }
    g_dbg_last_label = label
    g_dbg_hc_n += 1
    if g_dbg_hc_n < 10 {
        return
    }
    g_dbg_hc_n = 0
    dbg_hc_check(label)
}

/* 探测仓库根前缀：编译器可能在仓库根目录、compiler/ 或 examples/ 下运行。 */
export function find_root_prefix(): string {
    var candidates: Vector<string> = ["", "../", "../../"]
    for candidate in candidates {
        if fs.exists(candidate + "modules/runtime/core.y") {
            return candidate
        }
    }
    return ""
}

/* 判断路径是否以给定后缀结尾（String 只保证有 startsWith，后缀自己比）。 */
export function path_ends_with(path: string, suffix: string): bool {
    if path == nil || suffix == nil {
        return false
    }
    if path.length < suffix.length {
        return false
    }
    var offset = path.length - suffix.length
    var index = 0
    while index < suffix.length {
        if path.charCodeAt(offset + index) != suffix.charCodeAt(index) {
            return false
        }
        index += 1
    }
    return true
}

/* 是否手写汇编输入（.s / .S / .asm）。 */
export function is_assembly_path(path: string): bool {
    if path == nil {
        return false
    }
    if path_ends_with(path, ".s") || path_ends_with(path, ".S") {
        return true
    }
    return path_ends_with(path, ".asm")
}

/* 快速判定：源文件里是否出现 throw / try 关键字。
 * 用词法分析而不是字符串查找，避免注释/字符串里的单词造成误判。
 * 语义阶段开始前跑一遍，MIR 才能决定每个函数是否要插入异常展开检查。 */
export function Driver_hasExceptionSyntax(files: Vector<string>): bool {
    for file_path in files {
        var source = SourceFile.load(file_path)
        if source == nil {
            continue
        }
        var silent = new CountingDiagnosticSink()
        var pool = new StringPool()
        var lexer = new Lexer(source, silent, pool)
        var tokens = lexer.scanAll()
        var found = false
        for token in tokens {
            if token.isKeyword("throw") || token.isKeyword("try") {
                found = true
                break
            }
        }
        tokens.releaseAll()
        pool.clear()
        source.releaseContent()
        if found {
            return true
        }
    }
    return false
}

/* 函数级并行代码生成的工作线程体：作为表达式体 lambda 的目标函数，
 * 由 thread.Thread.start(() => generate_parallel_unit(...)) 调用。 */
export function generate_parallel_unit(semantic_context: SemanticContext,
                                       current_mir: MirFunction,
                                       unit_registers: bool,
                                       units: Map<int, X64CodeGenerator>,
                                       capture_slot: int) {
    var unit = new X64CodeGenerator(semantic_context, unit_registers)
    unit.labelPrefix = "f" + (string)capture_slot + "_"
    unit.generateFunction(current_mir)
    os.heap_lock()
    units.set(capture_slot, unit)
    os.heap_unlock()
}

export class CompilerDriver {
    var bag: DiagnosticBag
    var pool: StringPool
    var emitMode: string = "build"
    var verbose: bool = false
    var outputPath: string = ""
    var optLevel: int = 1
    var enableRegisters: bool = true
    var archName: string = "x64"
    var platformName: string = "windows"
    /* 是否启用函数级并行代码生成（--no-parallel 可关闭，用于对比与排错） */
    var enableParallel: bool = true
    /* 程序里是否出现 throw / try（决定是否在每个调用点插入异常展开检查） */
    var programHasExceptions: bool = false
    /* y.mod 的 clibs：参与链接的 C 静态库/目标文件 */
    var clibs: Vector<string> = []
    /* 本次编译的入口源文件（用于 --lib 判断哪些函数属于库导出） */
    var entryPaths: Vector<string> = []
    /* --lib 模式：只产出 .yar（MIR ZIP），不要求 main */
    var libraryMode: bool = false
    var libraryPath: string = ""
    /* y.mod 的 ylibs：.yar（ZIP 内含 .mir）路径 */
    var ylibPaths: Vector<string> = []
    /* 从 ylibs 读入的接口声明与 MIR 函数 */
    var ylibDecls: Vector<MirDecl> = []
    var ylibFunctions: Vector<MirFunction> = []
    var ylibProvided: Map<string, bool> = new Map<string, bool>()
    var ylibStubPrograms: Vector<ProgramDeclNode> = []
    var ylibCounter: int = 0

    init(emit_mode: string, verbose: bool, output_path: string, opt_level: int) {
        this.bag = new DiagnosticBag()
        this.pool = new StringPool()
        this.emitMode = emit_mode
        this.verbose = verbose
        this.outputPath = output_path
        this.optLevel = opt_level
        this.enableRegisters = true
        this.archName = "x64"
        this.platformName = "windows"
        this.clibs = []
        this.entryPaths = []
        this.libraryMode = false
        this.libraryPath = ""
        this.ylibPaths = []
        this.ylibDecls = []
        this.ylibFunctions = []
        this.ylibProvided = new Map<string, bool>()
        this.ylibStubPrograms = []
        this.ylibCounter = 0
    }

    /* 多入口文件（工程级）：第一个文件作为"主文件"，其余一起参与编译。 */
    compileFiles(paths: Vector<string>): int {
        if paths.length == 0 {
            return 0
        }
        this.entryPaths = []
        for entry_item in paths {
            this.entryPaths.push(entry_item)
        }
        if paths.length == 1 {
            return this.compileFile(paths[0])
        }
        var path = paths[0]
        if this.emitMode == "tokens" || this.emitMode == "ast" {
            this.parseSingleFile(path)
            return this.bag.errorCount()
        }
        var target = new TargetInfo(this.archName, this.platformName)
        var loader = new ModuleLoader(target, this.bag, find_root_prefix(), false)
        var entry_files: Vector<string> = []
        for entry_path in paths {
            entry_files.push(entry_path)
        }
        var files = loader.collect(entry_files)
        return this.compileCollected(loader, files, path, target)
    }

    /* --lib：把库源码编译成 MIR 并打成 .yar（ZIP 内含 <库名>.mir）。 */
    buildLibrary(paths: Vector<string>, out_path: string): int {
        this.libraryMode = true
        this.libraryPath = out_path
        if paths.length == 0 {
            this.bag.error("<lib>", 1, 1, "C0009", "库工程没有 sources")
            return this.bag.errorCount()
        }
        return this.compileFiles(paths)
    }

    /* 返回错误数；0 表示成功。 */
    compileFile(path: string): int {
        if this.entryPaths.length == 0 {
            this.entryPaths.push(path)
        }
        /* 手写汇编输入：.s / .asm 走内置汇编器，直接产出目标文件 */
        if is_assembly_path(path) {
            return this.assembleFile(path)
        }
        if this.emitMode == "tokens" || this.emitMode == "ast" {
            this.parseSingleFile(path)
            return this.bag.errorCount()
        }
        var target = new TargetInfo(this.archName, this.platformName)
        var loader = new ModuleLoader(target, this.bag, find_root_prefix(), false)
        var entry_files: Vector<string> = []
        entry_files.push(path)
        var files = loader.collect(entry_files)
        return this.compileCollected(loader, files, path, target)
    }

    /* 读取 ylibs（.yar=ZIP 内含 .mir）：解析接口声明与 MIR 函数。
     * 接口声明会合成桩函数源码（空函数体），参与后续语义检查；
     * MIR 函数在代码生成前并入函数表，桩符号不会被重新降级。 */
    loadYlibs(target: TargetInfo) {
        if this.ylibPaths.length == 0 {
            return
        }
        var lib_index = 0
        while lib_index < this.ylibPaths.length {
            var lib_path = this.ylibPaths[lib_index]
            var archive = ylib_archive_read(lib_path)
            if !archive.ok {
                this.bag.error(lib_path, 1, 1, "C0009",
                               "无法读取 YI 静态库: " + archive.error)
                lib_index += 1
                continue
            }
            var found_mir = 0
            var entry_index = 0
            while entry_index < archive.names.length {
                var entry_name = archive.names[entry_index]
                if entry_name.endsWith(".mir") {
                    var parser = new MirTextParser()
                    var parsed = parser.parse(archive.texts[entry_index])
                    if !parsed.ok {
                        this.bag.error(lib_path, 1, 1, "C0012",
                                       "YI 静态库 MIR 格式不兼容: " + parsed.error)
                    } else if parsed.version != 1 {
                        this.bag.error(lib_path, 1, 1, "C0012",
                                       "YI 静态库 MIR 版本 " + (string)parsed.version + " 不受支持")
                    } else {
                        found_mir += 1
                        this.ingestMirModule(parsed, target)
                    }
                }
                entry_index += 1
            }
            if found_mir == 0 {
                this.bag.error(lib_path, 1, 1, "C0009",
                               "YI 静态库内没有可用的 .mir 编译单元")
            }
            lib_index += 1
        }
    }

    /* 接收一个 .mir 模块：登记接口声明对应的符号（合成空体函数）与 MIR 函数。 */
    ingestMirModule(parsed: MirParsedModule, target: TargetInfo) {
        var decl_index = 0
        var stub_packages: Vector<string> = []
        var stub_texts: Vector<string> = []
        while decl_index < parsed.declarations.length {
            var declaration = parsed.declarations[decl_index]
            this.ylibDecls.push(declaration)
            if declaration.kind == "function" && declaration.name != "init" {
                var slot = -1
                var check = 0
                while check < stub_packages.length {
                    if stub_packages[check] == declaration.packageName {
                        slot = check
                    }
                    check += 1
                }
                if slot < 0 {
                    slot = stub_packages.length
                    stub_packages.push(declaration.packageName)
                    stub_texts.push("")
                }
                var line = "export function " + declaration.name + "(" + declaration.params + ")"
                if declaration.returnType.length > 0 {
                    line = line + ": " + declaration.returnType
                }
                line = line + " {\n}\n"
                stub_texts[slot] = stub_texts[slot] + line
            }
            decl_index += 1
        }
        var group = 0
        while group < stub_packages.length {
            var package_name = stub_packages[group]
            this.ylibCounter += 1
            var stub_path = "__ylib_" + (string)this.ylibCounter + ".y"
            if package_name.length > 0 {
                stub_path = package_name + "/" + stub_path
                if g_isolate_root.length > 0 {
                    var isolate_prefix = g_isolate_root
                    if !isolate_prefix.endsWith("/") && !isolate_prefix.endsWith("\\") {
                        isolate_prefix = isolate_prefix + "/"
                    }
                    stub_path = isolate_prefix + stub_path
                }
            }
            var stub_source = SourceFile.fromText(stub_path, stub_texts[group])
            var stub_program = Parser.parseSource(stub_source, this.bag, this.pool)
            if stub_program != nil {
                this.ylibStubPrograms.push(stub_program)
            }
            group += 1
        }
        var fn_index = 0
        while fn_index < parsed.functions.length {
            var lib_function = parsed.functions[fn_index]
            this.ylibFunctions.push(lib_function)
            this.ylibProvided.set(lib_function.symbolName, true)
            fn_index += 1
        }
    }

    /* 解析 → 语义 → 后端：被单文件/多文件入口共用。 */
    compileCollected(loader: ModuleLoader, files: Vector<string>, path: string,
                     target: TargetInfo): int {
        dbg_hc_check("compile-start")
        /* 先判定整个程序是否用到 throw / try：只有在用到的程序里才在每个调用点
         * 插入"异常展开"检查（否则会给所有程序加上无谓的开销）。 */
        this.programHasExceptions = Driver_hasExceptionSyntax(files)
        this.loadYlibs(target)
        if this.verbose {
            os.write_stdout("[mem] 装载后 存活 " + (string)rt_mem_live_kb() + " KB / 块 " +
                            (string)rt_mem_chunk_mb() + " MB\n")
            rt_mem_hist()
        }
        var unit_count = files.length
        if this.verbose {
            for file_path in files {
                print("[unit] " + file_path)
            }
        }
        var programs: Vector<ProgramDeclNode> = []
        for file_path in files {
            var source = SourceFile.load(file_path)
            if source == nil {
                this.bag.error(file_path, 0, 0, "F0001", "无法读取源文件")
                continue
            }
            var program = Parser.parseSource(source, this.bag, this.pool)
            programs.push(program)
            dbg_hc_check("parse:" + file_path)
            source.releaseContent()
            if this.verbose {
                os.write_stdout("[mem] parse " + file_path + " 存活 " +
                                (string)rt_mem_live_kb() + " KB\n")
            }
        }
        loader.release()
        /* ylibs 合成出来的接口桩：并入程序一起做语义检查（不写盘、不占 sources） */
        var stub_index = 0
        while stub_index < this.ylibStubPrograms.length {
            programs.push(this.ylibStubPrograms[stub_index])
            stub_index += 1
        }
        this.pool.clear()
        if this.verbose {
            print("[mem] 解析完（源码已释放）存活 " + (string)rt_mem_live_kb() + " KB")
        }
        if this.bag.hasErrors() {
            return this.bag.errorCount()
        }
        var analyzer = new SemanticAnalyzer(target, this.bag)
        var success = analyzer.analyze(programs)
        dbg_hc("semantic")
        /* 语法树已经在语义阶段登记进上下文和符号（符号自己持有声明节点的引用），
         * 顶层引用立刻交出去：没有被符号引用的表达式/语句节点马上回收，
         * 不必等到整个编译结束。用 releaseAll() 才会真正减引用计数。 */
        programs.releaseAll()
        if !success {
            analyzer.release()
            return this.bag.errorCount()
        }
        if this.libraryMode {
            var library_errors = this.buildLibraryArtifact(analyzer, path)
            analyzer.release()
            return library_errors
        }
        if this.emitMode == "check" {
            print("check ok: " + path + " files=" + (string)unit_count +
                  " classes=" + (string)analyzer.context.allClasses.length +
                  " functions=" + (string)analyzer.context.allFunctions.length +
                  " globals=" + (string)analyzer.context.allGlobals.length)
            analyzer.release()
            return this.bag.errorCount()
        }
        var errors = this.buildExecutable(analyzer, path)
        analyzer.release()
        return errors
    }

    /* ---------------- 静态库（--lib）：源码 → MIR → .yar(ZIP) ---------------- */

    mirKeyFor(symbol: Symbol): string {
        if symbol.kind == SymbolKind.SkMethod && symbol.ownerClass != nil {
            return mir_method_symbol(symbol.ownerClass.packageName, symbol.ownerClass.name,
                                     mir_accessor_method_name(symbol))
        }
        if symbol.kind == SymbolKind.SkFunction {
            if symbol.name == "init" {
                return mir_init_symbol_of(symbol)
            }
            return mir_function_symbol_of(symbol)
        }
        return symbol.packageName + "." + symbol.name
    }

    isLibrarySource(source_path: string): bool {
        var index = 0
        while index < this.entryPaths.length {
            if normalize_library_path(source_path) == normalize_library_path(this.entryPaths[index]) {
                return true
            }
            index += 1
        }
        return false
    }

    libraryParamText(declaration: FunctionDeclNode): string {
        var out = ""
        var index = 0
        while index < declaration.parameters.length {
            var parameter = declaration.parameters[index]
            if index > 0 {
                out = out + ", "
            }
            if parameter.isVariadic {
                out = out + "..."
            }
            out = out + parameter.name
            if parameter.declaredType != nil {
                out = out + ": " + parameter.declaredType.text()
            }
            index += 1
        }
        return out
    }

    libraryReturnText(declaration: FunctionDeclNode): string {
        if declaration.returnType == nil {
            return ""
        }
        var out = declaration.returnType.text()
        if declaration.extraReturnTypes.length > 0 {
            out = "(" + out
            var index = 0
            while index < declaration.extraReturnTypes.length {
                out = out + ", " + declaration.extraReturnTypes[index].text()
                index += 1
            }
            out = out + ")"
        }
        return out
    }

    /* 编译库源码：导出非 private 顶层函数及其依赖闭包，写成 ZIP 内的 .mir */
    buildLibraryArtifact(analyzer: SemanticAnalyzer, path: string): int {
        var context = analyzer.context
        var builder = new MirBuilder(context)
        builder.usesExceptions = this.programHasExceptions
        var exported: Vector<Symbol> = []
        var queue: Vector<Symbol> = []
        var symbol_index = 0
        while symbol_index < context.allFunctions.length {
            var candidate = context.allFunctions[symbol_index]
            symbol_index += 1
            if candidate.kind != SymbolKind.SkFunction {
                continue
            }
            if candidate.isPrivate {
                continue
            }
            if !this.isLibrarySource(candidate.sourcePath) {
                continue
            }
            var declaration = candidate.declaration
            if declaration == nil || !(declaration is FunctionDeclNode) {
                continue
            }
            var function_decl = declaration as FunctionDeclNode
            if function_decl.isExtern || function_decl.typeParameters.length > 0 {
                continue
            }
            if candidate.name == "init" {
                continue
            }
            exported.push(candidate)
            queue.push(candidate)
        }
        if exported.length == 0 {
            this.bag.error(path, 1, 1, "C0009", "库工程里没有可导出的顶层函数")
            return this.bag.errorCount()
        }
        var functions: Vector<MirFunction> = []
        var built: Map<string, bool> = new Map<string, bool>()
        var guard = 0
        while queue.length > 0 && guard < 100000 {
            var symbol = queue[0]
            queue.remove(0)
            var key = this.mirKeyFor(symbol)
            guard += 1
            if built.has(key) {
                continue
            }
            built.set(key, true)
            /* 依赖的 ylib 已提供该函数：不重新降级，稍后并入 MIR */
            if symbol.kind == SymbolKind.SkFunction {
                var provided_name = mir_function_symbol_of(symbol)
                if this.ylibProvided.has(provided_name) {
                    guard += 1
                    continue
                }
            }
            var mir: MirFunction = nil
            var errors_before = builder.errors
            if symbol.kind == SymbolKind.SkMethod {
                var method_info = find_method_info(symbol)
                if method_info != nil {
                    context.currentSource = symbol.sourcePath
                    mir = builder.buildMethod(symbol.ownerClass, method_info)
                }
            } else {
                var declaration = symbol.declaration
                if declaration != nil && declaration is FunctionDeclNode &&
                   !(declaration as FunctionDeclNode).isExtern {
                    context.currentSource = symbol.sourcePath
                    mir = builder.buildFunction(symbol, declaration as FunctionDeclNode)
                }
            }
            if builder.errors > errors_before {
                builder.requestedSymbols = []
                guard += 1
                continue
            }
            if mir != nil && !mir.isExtern {
                functions.push(mir)
            }
            var requested_index = 0
            while requested_index < builder.requestedSymbols.length {
                queue.push(builder.requestedSymbols[requested_index])
                requested_index += 1
            }
            builder.requestedSymbols = []
        }
        if this.bag.hasErrors() {
            return this.bag.errorCount()
        }
        var lambda_index = 0
        while lambda_index < builder.lambdaFunctions.length {
            functions.push(builder.lambdaFunctions[lambda_index])
            lambda_index += 1
        }
        if builder.usesPrint {
            functions.push(make_runtime_print_function("__runtime_print_str", false))
        }
        if builder.usesPrintln {
            functions.push(make_runtime_print_function("__runtime_println_str", true))
        }
        if builder.usesMap {
            functions.push(make_runtime_str_hash_function())
        }
        /* 依赖 ylib 的 MIR 并入本库产物（自包含），避免使用方还要登记传递依赖 */
        if this.ylibFunctions.length > 0 {
            var present_names: Map<string, bool> = new Map<string, bool>()
            for existing_function in functions {
                present_names.set(existing_function.symbolName, true)
            }
            for library_function in this.ylibFunctions {
                if !present_names.has(library_function.symbolName) {
                    present_names.set(library_function.symbolName, true)
                    functions.push(library_function)
                }
            }
            present_names.releaseAll()
        }
        var sink = new MemoryTextSink()
        sink.writeLine("mir 1")
        sink.writeLine("target " + mir_quote_string(this.archName + "-" + this.platformName))
        sink.writeLine("package " + mir_quote_string(""))
        var export_index = 0
        while export_index < exported.length {
            var export_symbol = exported[export_index]
            var export_decl = export_symbol.declaration as FunctionDeclNode
            sink.writeLine("decl function " + mir_quote_string(export_symbol.name) + " " +
                           mir_quote_string(this.libraryParamText(export_decl)) + " " +
                           mir_quote_string(this.libraryReturnText(export_decl)) + " " +
                           mir_quote_string(export_symbol.packageName))
            export_index += 1
        }
        var fn_index = 0
        while fn_index < functions.length {
            functions[fn_index].writeText(sink)
            fn_index += 1
        }
        var mir_text = sink.text()
        var entry_name = mir_stem_of_path(this.libraryPath) + ".mir"
        if !ylib_archive_write(this.libraryPath, entry_name, mir_text) {
            this.bag.error(this.libraryPath, 1, 1, "C0009",
                           "无法写出 YI 静态库 " + this.libraryPath)
            return this.bag.errorCount()
        }
        if this.verbose {
            print("[lib] " + this.libraryPath + " entry=" + entry_name +
                  " exports=" + (string)exported.length +
                  " functions=" + (string)functions.length)
        }
        return this.bag.errorCount()
    }

    /* ---------------- 后端 */

    buildExecutable(analyzer: SemanticAnalyzer, path: string): int {
        var main_symbol = this.findMainSymbolObject(analyzer)
        if main_symbol == nil {
            this.bag.error(path, 1, 1, "C0004", "未找到入口函数 'main'")
            return this.bag.errorCount()
        }
        /* 入口符号名先算出来：符号表在语义阶段结束会被释放，之后再去读
         * main_symbol 的字段就可能是已回收（甚至被复用）的内存。 */
        var early_main_name = mir_function_symbol_of(main_symbol)
        var builder = new MirBuilder(analyzer.context)
        builder.usesExceptions = this.programHasExceptions
        var functions: Vector<MirFunction> = []
        /* 可达性分析：只编译 main 实际（间接）调用到的函数。
         * 第一版 MIR 只覆盖语言子集，这样不会被 runtime 里未实现的特性阻塞。 */
        var queue: Vector<Symbol> = []
        queue.push(main_symbol)
        /* 入口桩要先解析命令行（os.plat_args 会把 argc/argv 写进运行时全局），
         * 这里把它一起纳入可达集，main 里 os.args() 才有内容。 */
        var command_line_symbol: Symbol = nil
        for candidate_function in analyzer.context.allFunctions {
            if candidate_function.name == "plat_args" {
                command_line_symbol = candidate_function
            }
        }
        if command_line_symbol != nil && command_line_symbol != main_symbol {
            queue.push(command_line_symbol)
        }
        /* 代码生成器会直接按符号名调用运行时函数（分配器 / 入口桩关字段回收），
         * 这些调用不经过 MIR 降级，因此显式纳入可达集，否则链接时未定义。 */
        var alloc_helper_names: Vector<string> = ["rt_obj_alloc", "rt_alloc", "rt_realloc",
                                                  "rt_disable_field_release"]
        for helper_name in alloc_helper_names {
            var helper_symbol = analyzer.context.lookupRuntimeSymbol(helper_name)
            if helper_symbol != nil {
                queue.push(helper_symbol)
            }
        }
        /* 模块级初始化函数（function init()）：旧编译器自动收集并在 main 前
         * 调用；y2 在此显式纳入可达集，否则它们不会被编译进产物，编码器寄存器
         * 常量等全局会保持默认 0，生成的机器码会全部错编成 rax。
         * 按 allFunctions 顺序调用（各 init 互不依赖）。 */
        var init_names: Vector<string> = []
        /* 全局变量的运行期初值：非字面量初值（new / [] / "..." / 调用）没法写进
         * .data，统一放进隐式的 _YI_F_global_init，并在入口桩最前面调用，
         * 保证 main 与各模块 init() 看到的全局都已就绪。 */
        var runtime_initialized_globals: Vector<Symbol> = []
        for global_symbol in analyzer.context.allGlobals {
            var global_decl = global_symbol.declaration
            if global_decl == nil || !(global_decl is GlobalVarDeclNode) {
                continue
            }
            var global_init_expr = (global_decl as GlobalVarDeclNode).initializer
            if global_init_expr == nil {
                continue
            }
            if global_init_expr is IntLiteralExpr || global_init_expr is BoolLiteralExpr {
                continue
            }
            runtime_initialized_globals.push(global_symbol)
        }
        if runtime_initialized_globals.length > 0 {
            var errors_before_global = builder.errors
            var global_init_mir = builder.buildGlobalInitializers(runtime_initialized_globals)
            if builder.errors == errors_before_global && global_init_mir != nil {
                functions.push(global_init_mir)
                init_names.push("_YI_F_global_init")
                /* 全局初值里用到的运行时函数 / 构造函数同样纳入可达集 */
                for requested in builder.requestedSymbols {
                    queue.push(requested)
                }
            }
            builder.requestedSymbols = []
        }
        for candidate_function in analyzer.context.allFunctions {
            if candidate_function.name == "init" {
                init_names.push(mir_init_symbol_of(candidate_function))
                queue.push(candidate_function)
            }
        }
        var built: Map<string, bool> = new Map<string, bool>()
        var main_built = false
        var guard = 0
        while queue.length > 0 && guard < 100000 {
            var symbol = queue[0]
            queue.remove(0)
            dbg_hc("mir")
            var key = qualify_name(symbol.packageName, symbol.name)
            /* 模块级 init：同包多文件同名 init 必须用文件唯一符号作 key，否则
             * built 映射只保留第一个，其余 init 不被编译，全局常量保持 0。 */
            if symbol.name == "init" && symbol.kind != SymbolKind.SkMethod {
                key = mir_init_symbol_of(symbol)
            } else if symbol.kind == SymbolKind.SkMethod && symbol.ownerClass != nil {
                /* 方法必须带上所属类名：否则同一个包里不同类的同名方法（init 最典型）
                 * 会互相覆盖，构造函数只编译一个，链接时报未定义符号。 */
                key = qualify_name(symbol.packageName,
                                   symbol.ownerClass.name + "_" + mir_accessor_method_name(symbol))
            } else if symbol.kind == SymbolKind.SkFunction {
                /* 顶层函数可以重载：符号名带形参签名，去重键也要跟着带 */
                key = mir_function_symbol_of(symbol)
            }
            if built.has(key) {
                continue
            }
            built.set(key, true)
            /* ylib 提供的函数：MIR 已从 .yar 读入，桩声明不重新降级 */
            if symbol.kind == SymbolKind.SkFunction {
                var provided_name = mir_function_symbol_of(symbol)
                if this.ylibProvided.has(provided_name) {
                    guard += 1
                    continue
                }
            }
            if this.verbose {
                print("[lower] " + key)
            }
            var mir: MirFunction = nil
            var errors_before = builder.errors
            if symbol.kind == SymbolKind.SkMethod {
                var method_info = find_method_info(symbol)
                if method_info != nil {
                    analyzer.context.currentSource = symbol.sourcePath
                    mir = builder.buildMethod(symbol.ownerClass, method_info)
                }
            } else {
                var declaration = symbol.declaration
                if declaration != nil && declaration is FunctionDeclNode &&
                   !(declaration as FunctionDeclNode).isExtern {
                    analyzer.context.currentSource = symbol.sourcePath
                    mir = builder.buildFunction(symbol, declaration as FunctionDeclNode)
                }
            }
            /* 降级失败的函数（通常是 runtime 里尚未覆盖的特性）跳过：
             * 只要 main 链完整，产物就可用；真缺符号会在链接阶段报出来。 */
            if builder.errors > errors_before {
                builder.requestedSymbols = []
                guard += 1
                continue
            }
            if mir != nil && !mir.isExtern {
                functions.push(mir)
                if symbol == main_symbol {
                    main_built = true
                }
            }
            for requested in builder.requestedSymbols {
                queue.push(requested)
            }
            builder.requestedSymbols = []
            guard += 1
            if this.verbose && guard % 100 == 0 {
                os.write_stdout("[mir] " + (string)guard + " 存活 " +
                                (string)rt_mem_live_kb() + " KB / 块 " +
                                (string)rt_mem_chunk_mb() + " MB\n")
            }
        }
        if !main_built && builder.errors == 0 && !this.bag.hasErrors() {
            this.bag.error(path, 0, 0, "B0002", "找不到入口函数 main（或其签名不受支持）")
        }
        /* print / println 的实现由运行时函数提供（编译器注入 MIR，而不是在调用点内联） */
        /* 匿名函数体：由外层函数降级时收集，按顺序追加（它们不参与可达性分析，
         * 只被 MoClosure 引用） */
        for lambda_function in builder.lambdaFunctions {
            functions.push(lambda_function)
        }
        /* print / println 的实现由运行时函数提供（编译器注入 MIR，而不是在调用点内联） */
        if builder.usesPrint {
            functions.push(make_runtime_print_function("__runtime_print_str", false))
        }        if builder.usesPrintln {
            functions.push(make_runtime_print_function("__runtime_println_str", true))
        }
        /* Map 的字符串键哈希由运行时函数提供（同样以 MIR 注入） */
        if builder.usesMap {
            functions.push(make_runtime_str_hash_function())
        }
        /* 并入 ylibs 提供的 MIR 函数（符号已存在时保留本工程生成的那份） */
        if this.ylibFunctions.length > 0 {
            var present_names: Map<string, bool> = new Map<string, bool>()
            for existing_function in functions {
                present_names.set(existing_function.symbolName, true)
            }
            for library_function in this.ylibFunctions {
                if !present_names.has(library_function.symbolName) {
                    present_names.set(library_function.symbolName, true)
                    functions.push(library_function)
                }
            }
            present_names.releaseAll()
        }
        if this.verbose {
            print("[MIR] 函数 " + (string)functions.length + " 个")
        }
        /* ---------------- 语义阶段到此结束 ----------------
         * 后面只剩"优化 → 代码生成 → 写文件"，只需要 target / bag / currentSource。
         * 立刻释放 AST、类信息、符号表：否则这些结构和机器码、目标文件字节缓冲
         * 同时驻留，峰值内存会白白翻倍。释放后 semantic_context 只剩空容器，
         * 但后端报错仍在用它，所以继续把它传下去。 */
        var semantic_context = analyzer.context
        var target_arch = semantic_context.target.arch
        var function_count = functions.length
        var global_initials = this.collectGlobalInitials(analyzer)
        if this.verbose {
            print("[mem] 释放前存活 " + (string)rt_mem_live_kb() + " KB")
        }
        analyzer.release()
        if this.verbose {
            print("[mem] 语义表已释放，存活 " + (string)rt_mem_live_kb() + " KB")
        }
        /* MIR 优化：常量折叠 / 复制传播 / 强度削弱 / 死代码 / 分支化简 */
        var before_count = 0
        for mir_before in functions {
            before_count += mir_before.instructionCount()
        }
        var optimizer = new MirPassManager(this.optLevel, this.verbose)
        optimizer.push(new ConstantFoldingPass())
        optimizer.push(new CopyPropagationPass())
        optimizer.push(new StrengthReducePass())
        optimizer.push(new DeadCodePass())
        optimizer.push(new BranchSimplifyPass())
        optimizer.runAll(functions)
        dbg_hc("opt")
        if this.verbose {
            os.write_stdout("[mem] opt 存活 " + (string)rt_mem_live_kb() + " KB / 块 " +
                            (string)rt_mem_chunk_mb() + " MB\n")
            rt_mem_hist()
        }
        var after_count = 0
        for mir_after in functions {
            after_count += mir_after.instructionCount()
        }
        if this.verbose {
            print("[opt] instrs " + (string)before_count + " -> " + (string)after_count +
                  " (" + optimizer.lastReport + ")")
        }
        var codegen = create_mir_code_generator(target_arch, semantic_context,
                                                this.enableRegisters)
        if codegen == nil {
            this.bag.error(path, 1, 1, "B0020",
                           "暂不支持的架构 '" + target_arch + "'")
            return this.bag.errorCount()
        }
        if this.verbose {
            var mir_sink: TextSink = new StdioTextSink()
            for mir_dump in functions {
                mir_dump.writeText(mir_sink)
            }
            mir_sink.close()
        }
        /* 函数级并行代码生成：每个函数独立发射器（独立字节缓冲/数据缓冲），
         * 线程只写自己的结果，最后在主线程按顺序合并（fixup/符号/数据整体平移）。
         * 结果表用 Map + 堆锁串行化写入，避免容器并发扩容。 */
        if target_arch == "x64" && this.enableParallel {
            var units: Map<int, X64CodeGenerator> = new Map<int, X64CodeGenerator>()
            /* 分批限流：函数体较小时线程创建开销会超过收益，最多 4 个并发 */
            var batch_start = 0
            var batch_size = 4
            while batch_start < functions.length {
                var batch_end = batch_start + batch_size
                if batch_end > functions.length {
                    batch_end = functions.length
                }
                var handles: Vector<int> = []
                var slot = batch_start
                while slot < batch_end {
                    var capture_slot = slot
                    var current_mir = functions[slot]
                    var unit_registers = this.enableRegisters
                    handles.push(thread.Thread.start(() => generate_parallel_unit(
                        semantic_context, current_mir, unit_registers, units, capture_slot)))
                    slot += 1
                }
                for handle in handles {
                    thread.Thread.join(handle)
                }
                batch_start = batch_end
            }
            var unit_index = 0
            while unit_index < functions.length {
                if units.has(unit_index) {
                    var unit = units[unit_index]
                    if unit_index == 0 {
                        codegen = unit
                    } else {
                        var base_unit = codegen as X64CodeGenerator
                        base_unit.mergeFrom(unit)
                    }
                    /* 合并后不再单独摘除：阶段 0 的引导编译器把 Map.delete 的参数
                     * 按原始值传（与装箱约定不一致），这里只用 clear 统一释放。 */
                }
                unit_index += 1
            }
            units.clear()
            if function_count == 0 {
                codegen = create_mir_code_generator(target_arch, semantic_context,
                                                    this.enableRegisters)
            }
        } else {
            var cg_done = 0
            for mir in functions {
                codegen.generateFunction(mir)
                cg_done += 1
                if this.verbose && cg_done % 100 == 0 {
                    os.write_stdout("[cg] " + (string)cg_done + " 存活 " +
                                    (string)rt_mem_live_kb() + " KB / 块 " +
                                    (string)rt_mem_chunk_mb() + " MB / 分配 " +
                                    (string)rt_mem_calls() + " 次\n")
                    rt_mem_diag()
                }
                dbg_hc("codegen")
            }
        }
        /* 入口桩要先解析命令行：趁 functions 还没释放，确认命令行函数真的编译进了产物 */
        var command_line_name = ""
        if command_line_symbol != nil {
            var expected_name = mir_function_symbol(command_line_symbol.packageName,
                                                    command_line_symbol.name)
            for built_function in functions {
                if built_function.symbolName == expected_name {
                    command_line_name = expected_name
                }
            }
        }
        /* ---------------- 代码生成结束 ----------------
         * MIR 指令序列与优化器状态都没用了，立刻释放，别和目标文件字节缓冲叠加。
         * 注意用 releaseAll()：clear() 只把长度归零，元素引用仍被缓冲持有。 */
        for mir_done in functions {
            mir_done.instructions.releaseAll()
            mir_done.parameters.releaseAll()
            mir_done.forcedSpills.releaseAll()
        }
        functions.releaseAll()
        queue.releaseAll()
        built.releaseAll()
        builder.requestedSymbols.releaseAll()
        builder.loops.releaseAll()
        builder.forcedSpills.releaseAll()
        builder.lambdaFunctions.releaseAll()
        builder.lambdaFrames.releaseAll()
        if this.verbose {
            print("[mem] MIR 已释放，存活 " + (string)rt_mem_live_kb() + " KB")
            os.write_stdout("[mem] MIR 已释放 存活 " + (string)rt_mem_live_kb() +
                            " KB / 块 " + (string)rt_mem_chunk_mb() + " MB\n")
        }
        /* 登记全局变量（.data 节初值）：只支持整数字面量初值 */
        if codegen is X64CodeGenerator {
            var x64_codegen = codegen as X64CodeGenerator
            for global_name in global_initials.keys() {
                x64_codegen.declareGlobal(global_name, global_initials[global_name])
            }
        } else if codegen is X86CodeGenerator {
            var x86_codegen = codegen as X86CodeGenerator
            for global_name in global_initials.keys() {
                x86_codegen.declareGlobal(global_name, global_initials[global_name])
            }
        }
        /* 初值表的键是临时字符串，登记完就释放 */
        global_initials.releaseAll()
        var main_name = early_main_name
        /* ELF 可执行由 Elf64ExecWriter 自己生成 _start 桩，不需要 Windows 入口桩
         *（那会引入 ExitProcess 导入） */
        var entry_offset = 0
        if !(this.platformName == "linux" && target_arch == "x64") {
            entry_offset = codegen.emitEntryStub(main_name, command_line_name, init_names)
        }
        if this.verbose {
            os.write_stdout("[mem] 入口桩后 存活 " + (string)rt_mem_live_kb() + " KB / 块 " +
                            (string)rt_mem_chunk_mb() + " MB\n")
        }
        codegen.resolveLocalLabels()
        if this.verbose {
            os.write_stdout("[mem] 标签解析后 存活 " + (string)rt_mem_live_kb() + " KB / 块 " +
                            (string)rt_mem_chunk_mb() + " MB\n")
        }
        if codegen.errorCount() > 0 || this.bag.hasErrors() {
            return this.bag.errorCount() + codegen.errorCount()
        }
        var output = this.outputPath
        if this.emitMode == "obj" {
            if output.length == 0 {
                output = replace_extension(path, ".o")
            }
            /* 目标文件格式随平台走：Linux 必须是 ELF（readelf/ld 才能识别），
             * 其余平台沿用 COFF。 */
            var object_written = false
            if this.platformName == "linux" && target_arch == "x64" {
                var x64_for_object = codegen as X64CodeGenerator
                object_written = x64_for_object.writeObjectForPlatform(output, this.platformName)
            } else {
                object_written = codegen.writeObject(output)
            }
            if !object_written {
                return this.bag.errorCount() + 1
            }
            print("object: " + output + " functions=" + (string)function_count)
            return this.bag.errorCount()
        }
        if output.length == 0 {
            output = replace_extension(path, ".exe")
        }
        /* x64 Linux：直接产出 ELF64 可执行（单 PT_LOAD + _start 桩） */
        if this.platformName == "linux" && target_arch == "x64" {
            var x64_for_elf = codegen as X64CodeGenerator
            var elf_writer = new Elf64ExecWriter(x64_for_elf)
            if !elf_writer.write(output) {
                return this.bag.errorCount() + 1
            }
            print("linked: " + output + " (elf64) functions=" + (string)function_count)
            return this.bag.errorCount()
        }
        if this.clibs.length > 0 {
            return this.linkWithStaticLibraries(codegen, output, entry_offset, function_count)
        }
        if !codegen.writeExecutable(output) {
            return this.bag.errorCount() + 1
        }
        print("linked: " + output + " functions=" + (string)function_count)
        return this.bag.errorCount()
    }

    /* clibs 真实链接：先产出程序目标文件，再与 C 静态库/目标文件一起链接成 PE。
     * 只支持 x64（COFF 重定位按 AMD64 规则应用）。 */
    linkWithStaticLibraries(codegen: MirCodeGenerator, output: string, entry_offset: int,
                            function_count: int): int {
        if this.archName != "x64" || this.platformName != "windows" {
            this.bag.error("<link>", 1, 1, "C0009",
                           "clibs 静态库链接目前只支持 x64/windows 目标")
            return this.bag.errorCount() + 1
        }
        /* 目标文件放产物旁边：编译结束即删除，不污染工程目录 */
        var object_path = output + ".yobj"
        if !codegen.writeObject(object_path) {
            return this.bag.errorCount() + 1
        }
        var linker = new CoffLinker(this.bag)
        linker.verbose = this.verbose
        if !linker.addProgramObject(object_path, entry_offset) {
            fs.remove(object_path)
            return this.bag.errorCount() + 1
        }
        for library in this.clibs {
            if !linker.addLibrary(library) {
                fs.remove(object_path)
                return this.bag.errorCount() + 1
            }
        }
        var linked = linker.writeExecutable(output)
        fs.remove(object_path)
        if !linked {
            return this.bag.errorCount() + 1
        }
        print("linked: " + output + " functions=" + (string)function_count +
              " clibs=" + (string)this.clibs.length)
        return this.bag.errorCount()
    }

    /* 收集全局变量的初值（.data 节布局由各后端自己决定）。
     * 只支持能静态求出的字面量：整数与布尔。
     * 注意：布尔初值以前被漏掉（只认 IntLiteralExpr），导致 `var x: bool = true`
     * 的全局在产物里恒为 0 —— 自举时编译器自己的开关变量会全部变成 false。 */
    collectGlobalInitials(analyzer: SemanticAnalyzer): Map<string, int> {
        var initials: Map<string, int> = new Map<string, int>()
        for global_symbol in analyzer.context.allGlobals {
            var initial_value = 0
            var global_decl = global_symbol.declaration
            if global_decl != nil && global_decl is GlobalVarDeclNode {
                var init_expr = (global_decl as GlobalVarDeclNode).initializer
                if init_expr != nil && init_expr is IntLiteralExpr {
                    initial_value = (init_expr as IntLiteralExpr).value
                } else if init_expr != nil && init_expr is BoolLiteralExpr {
                    if (init_expr as BoolLiteralExpr).value {
                        initial_value = 1
                    }
                }
            }
            initials.set(global_symbol.qualifiedName, initial_value)
        }
        return initials
    }

    findMainSymbolObject(analyzer: SemanticAnalyzer): Symbol {        for symbol in analyzer.context.allFunctions {
            if symbol.name == "main" && symbol.packageName.length == 0 {
                var declaration = symbol.declaration
                if declaration != nil && declaration is FunctionDeclNode &&
                   !(declaration as FunctionDeclNode).isExtern {
                    return symbol
                }
            }
        }
        return nil
    }

    /* ---------------------------------------------------------------- 汇编输入 */

    /* .s / .asm → 目标文件。相当于 C 工具链里的 as：
     * 机器码交给对应架构的编码器，产物与编译器生成的 .o 完全同构，
     * 可以一起交给系统链接器。 */
    assembleFile(path: string): int {
        var arm_family = this.archName == "arm" || this.archName == "arm7" ||
                         this.archName == "arm9" || this.archName == "m3" ||
                         this.archName == "m4" || this.archName == "m0"
        var mips_family = this.archName == "mips" || this.archName == "mips64"
        if !arm_family && !mips_family && this.archName != "x64" && this.archName != "arm64" &&
           this.archName != "riscv" && this.archName != "loongarch" {
            this.bag.error(path, 0, 0, "A0002",
                           "汇编输入支持 --arch=x64 / arm / arm7 / arm9 / m3 / m4 / m0 / mips / mips64 / arm64 / loongarch / riscv")
            return this.bag.errorCount()
        }
        var text = fs.read_text(path)
        if text == nil || text.length == 0 {
            this.bag.error(path, 0, 0, "F0001", "无法读取汇编源文件")
            return this.bag.errorCount()
        }
        if this.emitMode == "check" {
            print("assemble ok: " + path + " bytes=" + (string)text.length)
            return this.bag.errorCount()
        }
        var target = new TargetInfo(this.archName, this.platformName)
        var context = new SemanticContext(target, this.bag)
        context.currentSource = path
        var assembled = false
        var output = this.outputPath
        if output.length == 0 {
            output = replace_extension(path, ".o")
        }
        if arm_family {
            var arm_image = new ArmCodeGenerator(context, false, this.archName)
            if this.archName == "m0" {
                /* ARMv6-M 只有 16 位 Thumb 指令，用专门的 Thumb-1 汇编器 */
                var thumb1_assembler = new Thumb1AsmAssembler(context, path, text, arm_image)
                assembled = thumb1_assembler.assemble()
            } else if this.archName == "m3" || this.archName == "m4" {
                var thumb_assembler = new ThumbAsmAssembler(context, path, text, arm_image)
                assembled = thumb_assembler.assemble()
            } else {
                var arm_assembler = new ArmAsmAssembler(context, path, text, arm_image)
                assembled = arm_assembler.assemble()
            }
            text = ""
            if !assembled {
                return this.bag.errorCount()
            }
            if !arm_image.writeObject(output) {
                return this.bag.errorCount() + 1
            }
            print("object: " + output + " (assembly, " + this.archName + ")")
            return this.bag.errorCount()
        }
        if this.archName == "arm64" {
            var arm64_image = new Arm64CodeGenerator(context, false)
            var arm64_assembler = new Arm64AsmAssembler(context, path, text, arm64_image)
            assembled = arm64_assembler.assemble()
            text = ""
            if !assembled {
                return this.bag.errorCount()
            }
            arm64_image.encoder.resolveLabels()
            if !arm64_image.writeObject(output) {
                return this.bag.errorCount() + 1
            }
            print("object: " + output + " (assembly, arm64)")
            return this.bag.errorCount()
        }
        if mips_family {
            var mips_image = new MipsCodeGenerator(context, this.archName)
            var mips_assembler = new MipsAsmAssembler(context, path, text, mips_image)
            assembled = mips_assembler.assemble()
            text = ""
            if !assembled {
                return this.bag.errorCount()
            }
            if !mips_image.writeObject(output) {
                return this.bag.errorCount() + 1
            }
            print("object: " + output + " (assembly, " + this.archName + ")")
            return this.bag.errorCount()
        }
        if this.archName == "riscv" {
            var riscv_image = new RiscvCodeGenerator(context, false)
            var riscv_assembler = new RiscvAsmAssembler(context, path, text, riscv_image)
            assembled = riscv_assembler.assemble()
            text = ""
            if !assembled {
                return this.bag.errorCount()
            }
            if !riscv_image.writeObject(output) {
                return this.bag.errorCount() + 1
            }
            print("object: " + output + " (assembly, riscv)")
            return this.bag.errorCount()
        }
        if this.archName == "loongarch" {
            var la64_image = new La64CodeGenerator(context)
            var la64_assembler = new La64AsmAssembler(context, path, text, la64_image)
            assembled = la64_assembler.assemble()
            text = ""
            if !assembled {
                return this.bag.errorCount()
            }
            if !la64_image.writeObject(output) {
                return this.bag.errorCount() + 1
            }
            print("object: " + output + " (assembly, loongarch)")
            return this.bag.errorCount()
        }
        var image = new X64CodeGenerator(context, false)
        var assembler = new AssemblyAssembler(context, path, text, image)
        assembled = assembler.assemble()
        /* 汇编器内部已丢掉源码副本，这里再解除本地引用，避免整份 .s 一直驻留 */
        text = ""
        if !assembled {
            return this.bag.errorCount()
        }
        /* 函数内标签（jmp/jcc 目标）统一回填成 rel32 */
        image.emitter.resolveLocalLabels()
        var written = false
        if this.platformName == "linux" {
            written = image.writeObjectForPlatform(output, this.platformName)
        } else {
            written = image.writeObject(output)
        }
        if !written {
            return this.bag.errorCount() + 1
        }
        print("object: " + output + " (assembly)")
        return this.bag.errorCount()
    }

    /* ---------------------------------------------------------------- 前端调试 */

    parseSingleFile(path: string) {
        var source = SourceFile.load(path)
        if source == nil {
            this.bag.error(path, 0, 0, "F0001", "无法读取源文件")
            return
        }
        if this.emitMode == "tokens" {
            this.dumpTokens(source)
        } else {
            var program = Parser.parseSource(source, this.bag, this.pool)
            if !this.bag.hasErrors() {
                var sink: TextSink = new StdioTextSink()
                var printer = new AstPrinter(sink)
                printer.printProgram(program)
                sink.close()
            }
        }
        source.releaseContent()
    }

    dumpTokens(source: SourceFile) {
        var lexer = new Lexer(source, this.bag, this.pool)
        var tokens = lexer.scanAll()
        for token in tokens {
            print((string)token.line + ":" + (string)token.column + " " + token.describe())
        }
    }

    report() {
        this.bag.emitAll()
    }

    dispose() {
        this.bag.clear()
        this.pool.clear()
    }
}

/* 运行时 print/println 的实现：puts(字符串) [+ putchar('\n')]。
 * 以 MIR 函数的形式注入，调用点只是普通函数调用，便于后续替换成真正的
 * modules/runtime 实现（那时只需换掉这两个函数体）。 */
export function make_runtime_print_function(name: string, newline: bool): MirFunction {
    var mir = new MirFunction(name)
    mir.symbolName = name
    mir.returnTypeName = "void"
    var parameter_register = 0
    mir.parameters.push(parameter_register)
    var register_count = 1
    var data_instr = MirInstr.make(MirOpcode.MoLoadField)
    data_instr.dest = register_count
    data_instr.src1 = parameter_register
    data_instr.intValue = 48
    mir.push(data_instr)
    register_count += 1
    if newline {
        /* println：puts(s.data) */
        var put_arguments: Vector<int> = []
        put_arguments.push(data_instr.dest)
        var call_puts = MirInstr.make(MirOpcode.MoCall)
        call_puts.dest = register_count
        call_puts.arguments = put_arguments
        call_puts.symbol = "puts"
        mir.push(call_puts)
        register_count += 1
    } else {
        /* print：printf("%s", s.data)——格式串同样要取 data */
        var format_instr = MirInstr.make(MirOpcode.MoConstString)
        format_instr.dest = register_count
        format_instr.textValue = "%s"
        mir.push(format_instr)
        register_count += 1
        var format_data_instr = MirInstr.make(MirOpcode.MoLoadField)
        format_data_instr.dest = register_count
        format_data_instr.src1 = format_instr.dest
        format_data_instr.intValue = 48
        mir.push(format_data_instr)
        register_count += 1
        var printf_arguments: Vector<int> = []
        printf_arguments.push(format_data_instr.dest)
        printf_arguments.push(data_instr.dest)
        var call_printf = MirInstr.make(MirOpcode.MoCall)
        call_printf.dest = register_count
        call_printf.arguments = printf_arguments
        call_printf.symbol = "printf"
        mir.push(call_printf)
        register_count += 1
    }
    var ret = MirInstr.make(MirOpcode.MoReturn)
    ret.src1 = -1
    mir.push(ret)
    mir.registerCount = register_count
    return mir
}

/* 运行时字符串哈希（Map 的字符串键定位）：遍历 String.data（+48）逐字节算
 * hash = hash*31 + byte，遇 0 结束。以 MIR 函数的形式注入，调用点只是普通函数调用。 */
export function make_runtime_str_hash_function(): MirFunction {
    var mir = new MirFunction("__runtime_str_hash")
    mir.symbolName = "__runtime_str_hash"
    mir.returnTypeName = "int"
    mir.parameters.push(0)
    /* v0 = 字符串参数；v1 = 哈希累加器；v2 = data 指针；
     * v3 = 乘数 31；v4 = 步长 1；v5 = 当前字节 */
    var loop_label = "hash_loop"
    var end_label = "hash_end"
    var init_hash = MirInstr.make(MirOpcode.MoConstInt)
    init_hash.dest = 1
    init_hash.intValue = 7
    mir.push(init_hash)
    var data_instr = MirInstr.make(MirOpcode.MoLoadField)
    data_instr.dest = 2
    data_instr.src1 = 0
    data_instr.intValue = 48
    mir.push(data_instr)
    var mul_instr = MirInstr.make(MirOpcode.MoConstInt)
    mul_instr.dest = 3
    mul_instr.intValue = 31
    mir.push(mul_instr)
    var step_instr = MirInstr.make(MirOpcode.MoConstInt)
    step_instr.dest = 4
    step_instr.intValue = 1
    mir.push(step_instr)
    var loop_start = MirInstr.make(MirOpcode.MoLabel)
    loop_start.target = loop_label
    mir.push(loop_start)
    var byte_instr = MirInstr.make(MirOpcode.MoLoadIndirectByte)
    byte_instr.dest = 5
    byte_instr.src1 = 2
    mir.push(byte_instr)
    var check_instr = MirInstr.make(MirOpcode.MoJumpIfZero)
    check_instr.src1 = 5
    check_instr.target = end_label
    mir.push(check_instr)
    /* hash = hash * 31 + byte */
    var multiply_instr = MirInstr.make(MirOpcode.MoMul)
    multiply_instr.dest = 1
    multiply_instr.src1 = 1
    multiply_instr.src2 = 3
    mir.push(multiply_instr)
    var add_instr = MirInstr.make(MirOpcode.MoAdd)
    add_instr.dest = 1
    add_instr.src1 = 1
    add_instr.src2 = 5
    mir.push(add_instr)
    /* 指针后移一个字节 */
    var advance_instr = MirInstr.make(MirOpcode.MoAdd)
    advance_instr.dest = 2
    advance_instr.src1 = 2
    advance_instr.src2 = 4
    mir.push(advance_instr)
    var jump_back = MirInstr.make(MirOpcode.MoJump)
    jump_back.target = loop_label
    mir.push(jump_back)
    var loop_end = MirInstr.make(MirOpcode.MoLabel)
    loop_end.target = end_label
    mir.push(loop_end)
    var ret = MirInstr.make(MirOpcode.MoReturn)
    ret.src1 = 1
    mir.push(ret)
    mir.registerCount = 6
    return mir
}

/* 由符号找回方法信息（可达性队列只需要符号）。 */
export function find_method_info(symbol: Symbol): MethodInfo {    if symbol.ownerClass == nil {
        return nil
    }
    for method in symbol.ownerClass.methods {
        if method.symbol == symbol {
            return method
        }
    }
    return nil
}

/* 把 .y 换成 .exe（保留原目录）。 */
export function replace_extension(path: string, extension: string): string {    var index = path.length - 1
    while index >= 0 {
        var code = path.charCodeAt(index)
        if code == '/' || code == '\\' {
            break
        }
        if code == '.' {
            return path.substring(0, index) + extension
        }
        index -= 1
    }
    return path + extension
}

/* 路径规范化（--lib 判定函数是否属于库源文件）：去掉前导 "./"，统一分隔符。 */
export function normalize_library_path(path: string): string {
    var out = ""
    var index = 0
    while index < path.length {
        var code = path.charCodeAt(index)
        if code == '\\' {
            out = out + "/"
        } else {
            out = out + path.substring(index, 1)
        }
        index += 1
    }
    while out.startsWith("./") {
        out = out.substring(2, out.length - 2)
    }
    return out
}

/* 库路径 → 库名（去掉目录与扩展名，用于 ZIP 内 .mir 条目名）。 */
export function mir_stem_of_path(path: string): string {
    var name = path
    var slash = last_path_sep(name)
    if slash >= 0 {
        name = name.substring(slash + 1, name.length - slash - 1)
    }
    var dot = last_char_index(name, 46)
    if dot > 0 {
        name = name.substring(0, dot)
    }
    if name.length == 0 {
        name = "library"
    }
    return name
}
