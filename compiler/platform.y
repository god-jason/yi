// ============================================================================
// YI 正式编译器 —— 平台（操作系统）抽象
//
// 设计说明：
//   代码生成只依赖两套抽象——
//     * AsmBackend  ：指令集 / 寄存器 / 调用约定的差异（见 backend.y）
//     * Platform    ：目标文件格式、符号装饰、入口符号、链接命令的差异
//   本文件定义 Platform 接口与 Windows / Linux / Darwin 三个实现，
//   由 PlatformTable 按目标三元组选择，供 yi.y 与 codegen.y 使用。
// ============================================================================

interface Platform {
    /* 平台名（windows / linux / darwin） */
    osName(): string

    /* 可执行文件后缀（.exe 或空） */
    exeSuffix(): string

    /* 链接入口符号名（ELF/_start 由运行时提供 C main） */
    entrySymbol(): string

    /* 符号装饰：GAS 在 Mach-O 上要求 C 符号带前导下划线 */
    sym(name: string): string

    /* 段名 */
    sectionText(): string
    sectionRo(): string
    sectionData(): string

    /* 运行时静态库候选路径 */
    runtimeLibs(): Vector<string>

    /* 汇编与链接命令（%1=汇编文件 %2=目标文件 %3=可执行文件 %4=运行库） */
    assembleCmd(asmPath: string, objPath: string, triple: string): string
    linkCmd(objPath: string, rtPath: string, exePath: string, triple: string): string

    /* 本机是否具备该目标的工具链（能汇编 + 能链接） */
    localToolchain(): bool

    /* 缺工具链时的提示 */
    hint(): string
}

// ---------------------------------------------------------------------------
// Windows（PE/COFF）：x86-64 由 yi 自带的汇编器/链接器（asm_x64.y + pe.y）完成，
// 本类只保留符号装饰、段名与"外部工具链"回退描述（x86-32 目标仍需要 MinGW）
// ---------------------------------------------------------------------------
class WindowsPlatform implements Platform {
    var arch: string = "x64"

    init(arch: string) {
        this.arch = arch
    }

    osName(): string {
        return "windows"
    }

    exeSuffix(): string {
        return ".exe"
    }

    entrySymbol(): string {
        return "main"
    }

    sym(name: string): string {
        return name
    }

    sectionText(): string {
        return "  .text"
    }

    sectionRo(): string {
        return "  .section .rdata"
    }

    sectionData(): string {
        return "  .section .data"
    }

    runtimeLibs(): Vector<string> {
        return ["bootstrap/libyirt.a", "libyirt.a", "../bootstrap/libyirt.a"]
    }

    assembleCmd(asmPath: string, objPath: string, triple: string): string {
        if this.arch == "x86" {
            return "gcc -m32 -c -o " + asmPath + " " + objPath
        }
        return "gcc -c -o " + objPath + " " + asmPath
    }

    linkCmd(objPath: string, rtPath: string, exePath: string, triple: string): string {
        if this.arch == "x86" {
            return "gcc -m32 -o " + exePath + " " + objPath + " " + rtPath
        }
        return "gcc -o " + exePath + " " + objPath + " " + rtPath
    }

    localToolchain(): bool {
        /* 本机 MinGW 仅能完整链接 64 位 Windows 目标 */
        return this.arch == "x64"
    }

    hint(): string {
        return "Windows " + this.arch + " 目标需要 i686-w64-mingw32 工具链与 32 位运行时"
    }
}

// ---------------------------------------------------------------------------
// Linux（ELF）：使用目标前缀 gcc 或 clang 交叉工具链
// ---------------------------------------------------------------------------
class LinuxPlatform implements Platform {
    var arch: string = "x64"

    init(arch: string) {
        this.arch = arch
    }

    osName(): string {
        return "linux"
    }

    exeSuffix(): string {
        return ""
    }

    entrySymbol(): string {
        return "main"
    }

    sym(name: string): string {
        return name
    }

    sectionText(): string {
        return "  .text"
    }

    sectionRo(): string {
        return "  .section .rodata"
    }

    sectionData(): string {
        return "  .section .data"
    }

    runtimeLibs(): Vector<string> {
        return ["modules/libyirt-linux.a", "bootstrap/libyirt-linux.a"]
    }

    assembleCmd(asmPath: string, objPath: string, triple: string): string {
        return "clang --target=" + triple + " -c -o " + objPath + " " + asmPath
    }

    linkCmd(objPath: string, rtPath: string, exePath: string, triple: string): string {
        return "clang --target=" + triple + " -o " + exePath + " " + objPath + " " + rtPath +
               " -lpthread -lm"
    }

    localToolchain(): bool {
        return false
    }

    hint(): string {
        return "Linux 目标需要 clang/目标前缀 gcc 与 Linux 版 libyirt 运行时"
    }
}

// ---------------------------------------------------------------------------
// macOS（Mach-O）：符号带前导下划线，使用 clang 交叉工具链
// ---------------------------------------------------------------------------
class DarwinPlatform implements Platform {
    var arch: string = "arm64"

    init(arch: string) {
        this.arch = arch
    }

    osName(): string {
        return "darwin"
    }

    exeSuffix(): string {
        return ""
    }

    entrySymbol(): string {
        return "_main"
    }

    sym(name: string): string {
        return "_" + name
    }

    sectionText(): string {
        return "  .text"
    }

    sectionRo(): string {
        return "  .section __TEXT,__const"
    }

    sectionData(): string {
        return "  .section __DATA,__data"
    }

    runtimeLibs(): Vector<string> {
        return ["modules/libyirt-darwin.a", "bootstrap/libyirt-darwin.a"]
    }

    assembleCmd(asmPath: string, objPath: string, triple: string): string {
        return "clang --target=" + triple + " -c -o " + objPath + " " + asmPath
    }

    linkCmd(objPath: string, rtPath: string, exePath: string, triple: string): string {
        return "clang --target=" + triple + " -o " + exePath + " " + objPath + " " + rtPath +
               " -lpthread -lm"
    }

    localToolchain(): bool {
        return false
    }

    hint(): string {
        return "macOS 目标需要 clang 与 macOS 版 libyirt 运行时"
    }
}

// ---------------------------------------------------------------------------
// 平台工厂：按 架构 + 系统 生成对应 Platform
// ---------------------------------------------------------------------------
class PlatformTable {
    create(arch: string, os: string): Platform {
        if os == "windows" {
            return new WindowsPlatform(arch)
        }
        if os == "linux" {
            return new LinuxPlatform(arch)
        }
        if os == "darwin" {
            return new DarwinPlatform(arch)
        }
        /* 无操作系统 / noabi：按 ELF 处理（无符号装饰、无导入表） */
        if os == "none" {
            return new LinuxPlatform(arch)
        }
        return new WindowsPlatform(arch)
    }
}
