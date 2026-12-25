// ============================================================================
// compiler / driver —— 程序入口
//
// 命令行规则与 compiler/（v1 编译器）保持一致：
//   y2 [选项] <入口.y> [更多.y ...]
//   y2 build [选项]             按当前目录（或 -C 指定目录）的 y.mod 编译工程
//   y2 clean [选项]             清理 y.mod 里登记的产物
//   y2 run <文件.y> [选项] [-- 程序参数]
//                               编译后立即运行
//
// 选项：-o / --arch / --platform / --target / --list-targets / --info
//       --emit=tokens|ast|asm|obj|check / -O0..-O3 / -Os / -Oz / --no-opt
//       --lib / --test / --leak-check / --memleak / --keep
//       --no-cache / --cache-dir / -v|--verbose / --version / -h|--help
//       --  之后的参数交给被编译出来的程序（仅 run）
// ============================================================================

import "driver" { CompilerDriver, find_root_prefix, last_char_index, last_path_sep, replace_extension }
import "semantic" { set_modules_prefix, set_package_isolation }

import "os"
import "fs"

export const Y2_VERSION: string = "0.1.0"

export function print_usage() {
    print("YI 第二代编译器 y2 " + Y2_VERSION + "（YI 实现，分层 MIR + 多目标后端）")
    print("用法: y2 [选项] <入口.y> [更多.y ...]")
    print("      y2 build [选项]     按当前目录的 y.mod 编译工程")
    print("      y2 clean [选项]     清理 y.mod 登记的产物")
    print("      y2 run <文件.y> [选项] [-- 程序参数]")
    print("                         编译并立即运行")
    print("")
    print("选项:")
    print("  -o <文件>          指定输出文件")
    print("  --arch <架构>      目标架构：x64 / x86 / arm64 / arm / arm7 / arm9 / m3 / m4 / m0 / mips / mips64 / loongarch / riscv（默认 x64）")
    print("  --platform <平台>  目标平台：windows / linux（默认 windows）")
    print("  --target <目标>    目标三元组或 arch-os 简写（等价于 --arch + --platform）")
    print("  --list-targets     打印目标矩阵")
    print("  --info             打印当前工程信息（y.mod）")
    print("  --mod <文件>       指定工程文件（默认按查找规则找 y.mod）")
    print("  --emit=tokens      输出词法单元")
    print("  --emit=ast         输出语法树")
    print("  --emit=obj         只生成目标文件（COFF / ELF 随平台）")
    print("  --emit=check       仅做词法/语法/语义检查")
    print("  -O0/-O1/-O2/-O3    优化等级（默认 -O1）")
    print("  -Os / -Oz          体积优先（当前等价 -O2）")
    print("  --no-opt           关闭优化器（等价 -O0）")
    print("  --no-regalloc      关闭寄存器分配（全部走栈槽，排错用）")
    print("  --parallel         打开函数级并行代码生成")
    print("  --leak-check       结束前打印内存分配统计")
    print("  --memleak          跟踪存活块，退出时打印泄漏报告（慢）")
    print("  --lib              build 模式下产出 YI 静态库（.yar：ZIP 内含 MIR）")
    print("  --noabi / --test / --keep / --no-cache / --cache-dir")
    print("                     兼容 v1 命令行：y2 无对应实现，接受但忽略")
    print("  -v, --verbose      显示过程")
    print("  --version          显示版本")
    print("  -h, --help         显示帮助")
}

/* ------------------------------------------------------------ 命令行状态 */

export class Options {
    /* 子命令：""（直接编译）/ build / clean / run */
    var cmd: string = ""
    var inputs: Vector<string> = []
    var output: string = ""
    var emit: string = "build"
    var archName: string = "x64"
    var platformName: string = "windows"
    var optLevel: int = 1
    var verbose: bool = false
    var noRegalloc: bool = false
    var parallel: bool = false
    var leakCheck: bool = false
    var memLeak: bool = false
    /* -- 之后：交给被编译程序的参数 */
    var progArgs: Vector<string> = []
    /* 工程目录（build/clean 用）：空表示当前目录 */
    var projectDir: string = ""
    /* 显式指定的工程文件（--mod）：空表示按默认查找规则找 y.mod */
    var modPath: string = ""
    /* 工程登记的 C 静态库/目标文件（y.mod 的 clibs） */
    var clibs: Vector<string> = []
    /* --lib：产出 YI 静态库（.yar：ZIP 内含 MIR）而不是可执行文件 */
    var buildLib: bool = false

    init() {
        this.inputs = []
        this.progArgs = []
        this.clibs = []
        this.buildLib = false
    }
}

export function arg_error(message: string) {
    os.write_stderr("y2: " + message + "\n")
    print_usage()
    os.exit(1)
}

/* 目标三元组 / arch-os 简写 → arch + platform。
 * 支持 "x86_64-windows-gnu"、"x64-windows"、"aarch64-linux" 这类写法。 */
export function apply_target(o: Options, target: string) {
    var text = target
    /* 三元组第一段是架构 */
    var dash = text.indexOf("-")
    var arch_part = text
    var rest = ""
    if dash >= 0 {
        arch_part = text.substring(0, dash)
        rest = text.substring(dash + 1, text.length - dash - 1)
    }
    if arch_part == "x86_64" || arch_part == "x86-64" || arch_part == "amd64" {
        o.archName = "x64"
    } else if arch_part == "i386" || arch_part == "i686" || arch_part == "x86" {
        o.archName = "x86"
    } else if arch_part == "aarch64" || arch_part == "arm64" {
        o.archName = "arm64"
    } else if arch_part == "arm" || arch_part == "armv7" {
        o.archName = "arm"
    } else if arch_part == "arm7" || arch_part == "armv4" || arch_part == "armv4t" {
        o.archName = "arm7"
    } else if arch_part == "arm9" || arch_part == "armv5" || arch_part == "armv5te" {
        o.archName = "arm9"
    } else if arch_part == "m4" || arch_part == "thumbv7em" || arch_part == "cortex-m4" {
        o.archName = "m4"
    } else if arch_part == "m3" || arch_part == "thumbv7m" || arch_part == "cortex-m3" {
        o.archName = "m3"
    } else if arch_part == "m0" || arch_part == "thumbv6m" || arch_part == "cortex-m0" {
        o.archName = "m0"
    } else if arch_part == "mips" || arch_part == "mipsel" || arch_part == "mips32" ||
              arch_part == "mips32el" {
        o.archName = "mips"
    } else if arch_part == "mips64" || arch_part == "mips64el" || arch_part == "mips64r2" {
        o.archName = "mips64"
    } else if arch_part == "loongarch" || arch_part == "loongarch64" ||
              arch_part == "la64" {
        o.archName = "loongarch"
    } else if arch_part == "riscv64" || arch_part == "riscv" {
        o.archName = "riscv"
    } else if arch_part.length > 0 {
        o.archName = arch_part
    }
    /* 第二段是平台 */
    var dash2 = rest.indexOf("-")
    var os_part = rest
    if dash2 >= 0 {
        os_part = rest.substring(0, dash2)
    }
    if os_part.length > 0 {
        o.platformName = os_part
    }
}

export function parse_args(o: Options) {
    var arguments = os.args()
    var index = 0
    /* 子命令：与 v1 一致，第一个非选项参数是 build / clean / run 时按子命令处理 */
    if arguments.length > 0 {
        var first = arguments[0]
        if first == "build" || first == "clean" || first == "run" {
            o.cmd = first
            index = 1
        }
    }
    while index < arguments.length {
        var argument = arguments[index]
        if argument == "-h" || argument == "--help" {
            print_usage()
            os.exit(0)
        } else if argument == "--version" {
            print("y2 " + Y2_VERSION)
            os.exit(0)
        } else if argument == "--list-targets" {
            print_targets()
            os.exit(0)
        } else if argument == "--info" {
            print_project_info(o)
            os.exit(0)
        } else if argument == "--test" || argument == "--keep" ||
                  argument == "--noabi" || argument == "--no-cache" {
            /* v1 命令行兼容：y2 没有库缓存 / 测试块 / 裸机目标，接受但忽略 */
            if o.verbose {
                os.write_stderr("y2: 提示：" + argument + " 在 y2 中无对应实现，已忽略\n")
            }
        } else if argument == "--memleak" {
            o.leakCheck = true
            o.memLeak = true
            rt_enable_leak_tracking()
        } else if argument == "--leak-check" {
            o.leakCheck = true
        } else if argument == "--no-opt" {
            o.optLevel = 0
        } else if argument == "-v" || argument == "--verbose" {
            o.verbose = true
        } else if argument == "--lib" {
            /* --lib：把工程的 sources 编译成 MIR 并打成 YI 静态库（.yar：ZIP 内含 MIR） */
            o.buildLib = true
        } else if argument == "--parallel" {
            o.parallel = true
        } else if argument == "--no-regalloc" {
            o.noRegalloc = true
        } else if argument == "-o" {
            index += 1
            if index < arguments.length {
                o.output = arguments[index]
            } else {
                arg_error("选项 -o 需要文件名")
            }
        } else if argument == "--arch" {
            index += 1
            if index < arguments.length {
                o.archName = arguments[index]
            } else {
                arg_error("选项 --arch 需要架构名")
            }
        } else if argument.startsWith("--arch=") {
            o.archName = argument.substring(7, argument.length - 7)
        } else if argument == "--platform" {
            index += 1
            if index < arguments.length {
                o.platformName = arguments[index]
            } else {
                arg_error("选项 --platform 需要平台名")
            }
        } else if argument.startsWith("--platform=") {
            o.platformName = argument.substring(11, argument.length - 11)
        } else if argument == "--target" {
            index += 1
            if index < arguments.length {
                apply_target(o, arguments[index])
            } else {
                arg_error("选项 --target 需要目标名")
            }
        } else if argument.startsWith("--target=") {
            apply_target(o, argument.substring(9, argument.length - 9))
        } else if argument == "--mod" {
            index += 1
            if index < arguments.length {
                o.modPath = arguments[index]
            } else {
                arg_error("选项 --mod 需要工程文件名")
            }
        } else if argument.startsWith("--mod=") {
            o.modPath = argument.substring(6, argument.length - 6)
        } else if argument == "-C" {
            index += 1
            if index < arguments.length {
                o.projectDir = arguments[index]
            } else {
                arg_error("选项 -C 需要目录名")
            }
        } else if argument == "--cache-dir" {
            /* 无库缓存：吃掉参数，保持命令行兼容 */
            index += 1
        } else if argument.startsWith("--cache-dir=") {
        } else if argument.startsWith("--emit=") {
            o.emit = argument.substring(7, argument.length - 7)
        } else if argument == "-O0" || argument == "-O1" || argument == "-O2" ||
                  argument == "-O3" {
            o.optLevel = argument.charCodeAt(2) - '0'
        } else if argument == "-Os" || argument == "-Oz" {
            o.optLevel = 2
        } else if argument == "--" {
            /* 之后的参数交给被编译出来的程序（run） */
            index += 1
            while index < arguments.length {
                o.progArgs.push(arguments[index])
                index += 1
            }
            break
        } else if argument.startsWith("-") {
            arg_error("未知选项 '" + argument + "'")
        } else {
            o.inputs.push(argument)
        }
        index += 1
    }
}

/* ------------------------------------------------------------ 工程文件 */

export class ProjectSpec {
    var dir: string = ""
    var name: string = ""
    var version: string = ""
    var archName: string = ""
    var platformName: string = ""
    var entry: string = ""
    var output: string = ""
    var sources: Vector<string> = []
    var modules: Vector<string> = []
    /* 子目录隔离：subdirs（默认，每个子目录是子模块）/ none（工程内同一命名空间） */
    var isolate: string = "subdirs"
    /* C 静态库 / 导入库 / 目标文件（.a / .lib / .o） */
    var clibs: Vector<string> = []
    /* YI 静态库（.yar 编译单元包） */
    var ylibs: Vector<string> = []

    init() {
        this.sources = []
        this.modules = []
        this.clibs = []
        this.ylibs = []
        this.isolate = "subdirs"
    }
}

export function join_dir(dir: string, name: string): string {
    if dir.length == 0 {
        return name
    }
    var last = dir.substring(dir.length - 1, 1)
    if last == "/" || last == "\\" {
        return dir + name
    }
    return dir + "/" + name
}

/* --mod 指定的工程文件所在目录；没给 --mod 时用 -C 指定的目录（空=当前目录） */
export function project_dir(o: Options): string {
    if o.modPath.length == 0 {
        return o.projectDir
    }
    var index = o.modPath.length - 1
    while index >= 0 {
        var ch = o.modPath.charCodeAt(index)
        if ch == '/' || ch == '\\' {
            return o.modPath.substring(0, index)
        }
        index -= 1
    }
    return ""
}

/* y.mod 极简解析：key: value 形式的标量，以及 "- 项" 形式的列表段。
 * 支持 sources / modules 两段；# 之后是注释。 */
export function load_project(dir: string, mod_path: string): ProjectSpec {
    var spec = new ProjectSpec()
    spec.dir = dir
    var path = mod_path
    if path.length == 0 {
        path = join_dir(dir, "y.mod")
    }
    var text = fs.read_text(path)
    if text.length == 0 {
        return spec
    }
    var lines = text.split("\n")
    var section = ""
    for raw_line in lines {
        var line = raw_line.trim()
        if line.length == 0 || line.startsWith("#") {
            continue
        }
        if line.startsWith("- ") || line == "-" {
            var item = line.substring(1, line.length - 1).trim()
            if item.length == 0 {
                continue
            }
            if section == "sources" {
                spec.sources.push(join_dir(dir, item))
            } else if section == "modules" {
                spec.modules.push(item)
            } else if section == "clibs" {
                spec.clibs.push(join_dir(dir, item))
            } else if section == "ylibs" {
                spec.ylibs.push(join_dir(dir, item))
            }
            continue
        }
        var colon = line.indexOf(":")
        if colon <= 0 {
            continue
        }
        var key = line.substring(0, colon).trim()
        var value = line.substring(colon + 1, line.length - colon - 1).trim()
        if key == "sources" || key == "modules" || key == "clibs" || key == "ylibs" {
            section = key
            continue
        }
        section = ""
        if key == "name" {
            spec.name = value
        } else if key == "version" {
            spec.version = value
        } else if key == "arch" {
            spec.archName = value
        } else if key == "platform" {
            spec.platformName = value
        } else if key == "entry" {
            spec.entry = join_dir(dir, value)
        } else if key == "output" {
            spec.output = join_dir(dir, value)
        } else if key == "isolate" {
            spec.isolate = value
        }
    }
    return spec
}

export function print_project_info(o: Options) {
    var spec = load_project(project_dir(o), o.modPath)
    if spec.name.length == 0 && spec.sources.length == 0 {
        os.write_stderr("y2: 当前目录没有 y.mod\n")
        os.exit(1)
    }
    print("工程: " + spec.name + " " + spec.version)
    print("目录: " + join_dir(spec.dir, "."))
    print("入口: " + spec.entry)
    print("产物: " + spec.output)
    print("架构: " + spec.archName + "  平台: " + spec.platformName)
    print("隔离: " + spec.isolate)
    print("源文件: " + (string)spec.sources.length + " 个，模块: " +
          (string)spec.modules.length + " 个")
    print("C 库: " + (string)spec.clibs.length + " 个，YI 库: " +
          (string)spec.ylibs.length + " 个")
    for lib in spec.clibs {
        print("  clib " + lib)
    }
    for lib in spec.ylibs {
        print("  ylib " + lib)
    }
}

/* clibs / ylibs 的登记检查：库文件必须存在。
 * clibs 由 CoffLinker 真实链接；ylibs 目前尚未实现读取（报 C0009）。 */
export function check_project_libs(spec: ProjectSpec): bool {
    for lib in spec.clibs {
        if !fs.exists(lib) {
            os.write_stderr("y2: error[C0009]: 找不到 C 静态库 " + lib + "\n")
            return false
        }
    }
    for lib in spec.ylibs {
        if !fs.exists(lib) {
            os.write_stderr("y2: error[C0009]: 找不到 YI 静态库 " + lib + "\n")
            return false
        }
    }
    return true
}

/* ------------------------------------------------------------ 目标矩阵 */

export function print_targets() {
    print("架构        平台        产物")
    print("x64         windows     PE32+ 可执行（默认）")
    print("x64         linux       ELF64 可执行")
    print("x64         其它        目标文件 / 可执行（--emit=obj 出 ELF）")
    print("x86         windows     目标文件（COFF）")
    print("arm         armv7       ELF32 目标文件 / 可执行（A32）")
    print("arm7        armv4t      ELF32 目标文件 / 可执行（A32，无 movw/movt、无硬件除法）")
    print("arm9        armv5te     ELF32 目标文件 / 可执行（A32，无 movw/movt、无硬件除法）")
    print("m3          thumbv7m    ELF32 目标文件 / 可执行（Thumb-2）")
    print("m4          thumbv7em   ELF32 目标文件 / 可执行（Thumb-2）")
    print("m0          thumbv6m    ELF32 目标文件 / 可执行（Thumb-1，仅 16 位指令）")
    print("mips        mipsel      ELF32 目标文件 / 可执行（mips32 r2，o32）")
    print("mips64      mips64el    ELF64 目标文件 / 可执行（mips64 r2，n64）")
    print("loongarch   loongarch64 ELF64 目标文件 / 可执行（LoongArch64）")
    print("arm64       aarch64     ELF64 目标文件 / 可执行")
    print("riscv       riscv64     ELF64 目标文件 / 可执行")
}

/* ------------------------------------------------------------ 子命令 */

/* clean：删掉 y.mod 登记的产物（y2 不产生中间文件与库缓存） */
export function run_clean(o: Options) {
    var spec = load_project(project_dir(o), o.modPath)
    if spec.output.length == 0 {
        os.write_stderr("y2: 没有可清理的产物（y.mod 未登记 output）\n")
        return
    }
    if fs.exists(spec.output) {
        fs.remove(spec.output)
        print("已删除 " + spec.output)
    } else if o.verbose {
        print("产物不存在，无需删除：" + spec.output)
    }
}

/* build：按 y.mod 的 sources 列表编译，产物路径取 output */
export function build_project(o: Options): int {
    var spec = load_project(project_dir(o), o.modPath)
    if spec.sources.length == 0 {
        os.write_stderr("y2: " + join_dir(project_dir(o), "y.mod") +
                        " 里没有 sources 段，无法构建\n")
        return 1
    }
    /* y.mod 里的 arch/platform 只在命令行没显式指定时生效 */
    if spec.archName.length > 0 && o.archName == "x64" {
        o.archName = spec.archName
    }
    if spec.platformName.length > 0 && o.platformName == "windows" {
        o.platformName = spec.platformName
    }
    if o.output.length == 0 {
        o.output = spec.output
    }
    if !check_project_libs(spec) {
        return 1
    }
    /* 子目录隔离（规范 11.1）：工程内每个子目录是独立子模块；
     * y.mod 写 `isolate: none` 可以退回单一命名空间（compiler 自身暂时如此）。 */
    var isolate_root = spec.dir
    if isolate_root.length > 0 && !isolate_root.endsWith("/") {
        isolate_root = isolate_root + "/"
    }
    set_modules_prefix(find_root_prefix() + "modules/")
    set_package_isolation(isolate_root, spec.isolate != "none")
    /* --lib：只产出 YI 静态库（.yar：ZIP 内含 MIR） */
    if o.buildLib {
        return build_library_project(o, spec)
    }
    /* 工程登记的 C 静态库随本次构建参与链接 */
    o.clibs = spec.clibs
    /* ylibs：编译产物包（.yar=ZIP 内含 .mir），由驱动读取 MIR 并入代码生成 */
    var sources: Vector<string> = []
    for source in spec.sources {
        sources.push(source)
    }
    return compile_inputs(o, sources, spec.ylibs)
}

/* 库文件名 → 展开目录名（去掉目录与扩展名） */
export function library_stem(path: string): string {
    var name = path
    var slash = last_path_sep(name)
    if slash >= 0 {
        name = name.substring(slash + 1, name.length - slash - 1)
    }
    var dot = last_char_index(name, 46)
    if dot > 0 {
        name = name.substring(0, dot)
    }
    return name
}

/* --lib：编译库源码为 MIR 并打成 .yar（ZIP 内含 <name>.mir）；产物路径取 output */
export function build_library_project(o: Options, spec: ProjectSpec): int {
    var out_path = o.output
    if out_path.length == 0 {
        out_path = spec.output
    }
    if out_path.length == 0 {
        out_path = join_dir(spec.dir, spec.name + ".yar")
    } else if !out_path.endsWith(".yar") {
        out_path = replace_extension(out_path, ".yar")
    }
    var driver = new CompilerDriver("lib", o.verbose, out_path, o.optLevel)
    driver.enableRegisters = !o.noRegalloc
    driver.enableParallel = o.parallel
    driver.archName = o.archName
    driver.platformName = o.platformName
    driver.clibs = o.clibs
    driver.ylibPaths = spec.ylibs
    var errors = driver.buildLibrary(spec.sources, out_path)
    driver.report()
    driver.dispose()
    if o.leakCheck {
        rt_mem_report()
    }
    if errors == 0 {
        print("lib: " + out_path + " sources=" + (string)spec.sources.length +
              " target=" + o.archName + "-" + o.platformName)
    }
    return errors
}

export function compile_inputs(o: Options, paths: Vector<string>,
                               ylibs: Vector<string>): int {
    if paths.length == 0 {
        print_usage()
        return 1
    }
    var driver = new CompilerDriver(o.emit, o.verbose, o.output, o.optLevel)
    driver.enableRegisters = !o.noRegalloc
    driver.enableParallel = o.parallel
    driver.archName = o.archName
    driver.platformName = o.platformName
    driver.clibs = o.clibs
    driver.ylibPaths = ylibs
    var errors = driver.compileFiles(paths)
    driver.report()
    driver.dispose()
    if o.leakCheck {
        rt_mem_report()
    }
    return errors
}

/* run：编译后执行产物（把 -- 之后的参数原样传给它） */
export function run_built(o: Options): int {
    var no_ylibs: Vector<string> = []
    var errors = compile_inputs(o, o.inputs, no_ylibs)
    if errors > 0 {
        return errors
    }
    var exe = o.output
    if exe.length == 0 {
        exe = replace_extension(o.inputs[0], ".exe")
    }
    var command = "\"" + exe + "\""
    for argument in o.progArgs {
        command = command + " \"" + argument + "\""
    }
    return os.exec(command)
}

/* ------------------------------------------------------------ 入口 */

export function main() {
    /* 本二进制由 YI 自己的编译器生成，类描述符带 +72 字段回收表：
     * 打开开关，对象归零时才能连带释放字段（否则字段引用的子对象全泄漏）。 */
    rt_enable_field_release()
    var options = new Options()
    parse_args(options)
    var errors = 0
    if options.cmd == "clean" {
        run_clean(options)
    } else if options.cmd == "build" {
        errors = build_project(options)
    } else if options.cmd == "run" {
        errors = run_built(options)
    } else {
        var no_ylibs: Vector<string> = []
        errors = compile_inputs(options, options.inputs, no_ylibs)
    }
    if errors > 0 {
        os.exit(1)
    }
}
