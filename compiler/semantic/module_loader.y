// ============================================================================
// compiler / semantic —— 模块加载
//
// 职责：
//   1) 把入口文件、runtime 基础库、所有 import 的包展开成"确定的源文件列表"；
//   2) 平台后缀筛选（_windows/_linux/_darwin/_unix/_none/_test）；
//   3) 扫描每个文件里的 import 声明，递归加载依赖包或相对文件；
//   4) 输出顺序稳定（排序后加入），保证编译结果可复现（自举不动点依赖）。
//
// import 扫描用词法分析器而不是字符串查找：只有"真正的 import 关键字 + 字符串"
// 才算依赖，注释与字符串字面量里的 import 不会误判。
// ============================================================================

import "common" { CountingDiagnosticSink, DiagnosticSink, SourceFile, StringPool }
import "frontend" { Lexer, TokenTag }

import "fs"

export class ModuleLoader {
    var target: TargetInfo
    var bag: DiagnosticSink
    var testMode: bool = false
    /* runtime 与 modules 的根前缀（"" 或 "../"），由驱动按 cwd 探测后传入 */
    var rootPrefix: string = ""
    var sourceFiles: Vector<string> = []
    var added: Map<string, bool> = new Map<string, bool>()
    var pendingPackages: Vector<string> = []
    var pendingFiles: Vector<string> = []

    init(target: TargetInfo, bag: DiagnosticSink, root_prefix: string, test_mode: bool) {
        this.target = target
        this.bag = bag
        this.testMode = test_mode
        this.rootPrefix = root_prefix
        this.sourceFiles = []
        this.added = new Map<string, bool>()
        this.pendingPackages = []
        this.pendingFiles = []
    }

    /* 入口：返回去重后的全部源文件路径。 */
    collect(entry_files: Vector<string>): Vector<string> {
        this.loadRuntime()
        for path in entry_files {
            this.addFile(path)
        }
        /* 递归展开：包路径与相对文件可能继续带来新的依赖 */
        var guard = 0
        while (this.pendingPackages.length > 0 || this.pendingFiles.length > 0) && guard < 10000 {
            if this.pendingFiles.length > 0 {
                var file_path = this.pendingFiles[0]
                this.pendingFiles.remove(0)
                this.scanFileImports(file_path)
                guard += 1
                continue
            }
            var package_path = this.pendingPackages[0]
            this.pendingPackages.remove(0)
            this.loadPackage(package_path)
            guard += 1
        }
        this.sortPaths()
        return this.sourceFiles
    }

    /* runtime 基础库总是并入（容器、String、Object 等都在这里）。 */
    loadRuntime() {
        this.loadPackage("runtime")
    }

    normalize(path: string): string {
        var out = path
        while out.startsWith("./") {
            out = out.substring(2, out.length - 2)
        }
        return out
    }

    addFile(path: string) {
        var normalized = this.normalize(path)
        if this.added.has(normalized) {
            return
        }
        this.added.set(normalized, true)
        this.sourceFiles.push(normalized)
        this.pendingFiles.push(normalized)
    }

    /* 包路径 → 目录：runtime → modules/runtime；net/http → modules/net/http */
    /* 包路径 → 目录：
     *   * modules/<路径> 存在 → 基础库（modules/runtime、modules/net/http）；
     *   * 打开子目录隔离时，"工程根/<包名>" 是工程子模块目录；
     *   * 其余情况沿用基础库路径（找不到时由后续阶段报缺文件）。 */
    packageDirectory(package_path: string): string {
        var base = this.rootPrefix + "modules/" + package_path
        if directory_exists(base) {
            return base
        }
        if g_isolate_on {
            return g_isolate_root + package_path
        }
        return base
    }

    loadPackage(package_path: string) {
        var directory = this.packageDirectory(package_path)
        var listing = fs.list(directory)
        if listing.length == 0 {
            return
        }
        var names = listing.split("\n")
        /* 目录列表本身无序：先收集再排序，保证加载顺序稳定 */
        var candidates: Vector<string> = []
        for file_name in names {
            if !file_name.endsWith(".y") {
                continue
            }
            if !ModuleLoader.platformSuffixMatches(file_name, this.target.platform, this.testMode) {
                continue
            }
            candidates.push(file_name)
        }
        ModuleLoader.sortStrings(candidates)
        for file_name in candidates {
            this.addFile(directory + "/" + file_name)
        }
    }

    /* 扫描一个文件的 import：包导入进 pendingPackages，相对文件导入进 pendingFiles。 */
    scanFileImports(file_path: string) {
        var source = SourceFile.load(file_path)
        if source == nil {
            this.bag.error(file_path, 0, 0, "F0001", "无法读取源文件")
            return
        }
        var silent = new CountingDiagnosticSink()
        var pool = new StringPool()
        var lexer = new Lexer(source, silent, pool)
        var tokens = lexer.scanAll()
        var index = 0
        while index < tokens.length {
            var token = tokens[index]
            if token.isKeyword("import") {
                var next = index + 1
                if next < tokens.length && tokens[next].tag == TokenTag.TtString {
                    var imported = tokens[next].text
                    this.resolveImport(imported, file_path)
                }
            }
            index += 1
        }
        /* 词法单元与临时词表只服务本次扫描，扫完立刻释放 */
        tokens.releaseAll()
        pool.clear()
        source.releaseContent()
    }

    resolveImport(imported: string, from_file: string) {
        if ModuleLoader.isRelativeFilePath(imported) {
            var directory = ModuleLoader.directoryOf(from_file)
            var joined = directory + "/" + imported
            this.addFile(ModuleLoader.simplifyPath(joined))
            return
        }
        if !this.pendingPackages.contains(imported) {
            this.pendingPackages.push(imported)
        }
    }

    /* ---------------------------------------------------------------- 工具 */

    static isRelativeFilePath(path: string): bool {
        return path.startsWith("./") || path.startsWith("../") || path.endsWith(".y")
    }

    static directoryOf(path: string): string {
        var index = path.length - 1
        while index >= 0 {
            var code = path.charCodeAt(index)
            if code == '/' || code == '\\' {
                return path.substring(0, index)
            }
            index -= 1
        }
        return "."
    }

    /* 合并 "a/b/../c" 这类路径，仅处理 . 与 ..，不做符号链接解析。 */
    static simplifyPath(path: string): string {
        var parts = path.split("/")
        var out: Vector<string> = []
        for part in parts {
            if part == "" || part == "." {
                continue
            }
            if part == ".." {
                if out.length > 0 {
                    out.remove(out.length - 1)
                }
                continue
            }
            out.push(part)
        }
        var result = ""
        for part_out in out {
            if result.length > 0 {
                result = result + "/"
            }
            result = result + part_out
        }
        return result
    }

    /* 平台后缀筛选：_test 只在不匹配；_windows 等按目标平台。 */
    static platformSuffixMatches(file_name: string, platform: string, test_mode: bool): bool {
        if file_name.endsWith("_test.y") {
            return test_mode
        }
        if file_name.endsWith("_windows.y") {
            return platform == "windows"
        }
        if file_name.endsWith("_linux.y") {
            return platform == "linux"
        }
        if file_name.endsWith("_darwin.y") {
            return platform == "darwin"
        }
        if file_name.endsWith("_none.y") {
            return platform == "none"
        }
        if file_name.endsWith("_unix.y") {
            return platform == "linux" || platform == "darwin"
        }
        return true
    }

    /* 插入排序：文件数不大，稳定且确定。 */
    static sortStrings(items: Vector<string>) {
        var index = 1
        while index < items.length {
            var current = items[index]
            var position = index - 1
            while position >= 0 && items[position].compareTo(current) > 0 {
                items[position + 1] = items[position]
                position -= 1
            }
            items[position + 1] = current
            index += 1
        }
    }

    sortPaths() {
        ModuleLoader.sortStrings(this.sourceFiles)
    }

    release() {
        this.sourceFiles.releaseAll()
        this.added.releaseAll()
        this.pendingPackages.releaseAll()
        this.pendingFiles.releaseAll()
    }
}
