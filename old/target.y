// ============================================================================
// YI 正式编译器 —— 目标平台模型
// 目标矩阵：x64/x86/arm/arm64/riscv × windows/linux/darwin
// backend 标记该目标是否已有可产出机器码的后端（当前编译器内置 x86-64 后端，
// 仅在 windows 目标下与 COFF 目标文件 + 系统链接器配合可用）。
// ============================================================================

class Target {
    var triple: string = ""
    var arch: string = ""
    var os: string = ""
    var backend: bool = false

    init(triple: string, arch: string, os: string, backend: bool) {
        this.triple = triple
        this.arch = arch
        this.os = os
        this.backend = backend
    }

    isWindows(): bool {
        return this.os == "windows"
    }

    isUnix(): bool {
        return this.os == "linux" || this.os == "darwin"
    }

    /* 无操作系统（bare metal / noabi）：没有 CRT、没有系统调用、没有导入表 */
    isBare(): bool {
        return this.os == "none"
    }

    /* 指针宽度（位），用于 ABI 描述 */
    pointerBits(): int {
        if this.arch == "x86" || this.arch == "arm" {
            return 32
        }
        return 64
    }

    exeSuffix(): string {
        if this.isWindows() {
            return ".exe"
        }
        return ""
    }

    describe(): string {
        var b = "需交叉工具链"
        if this.backend {
            b = "本机可汇编并链接"
        }
        return this.triple + " (arch=" + this.arch + ", os=" + this.os + ", 指针 " +
               (string)this.pointerBits() + " 位, " + b + ")"
    }
}

class TargetTable {
    var items: Vector<Target>

    init() {
        this.items = []
        this.add("x86_64-windows-gnu", "x64", "windows", true)
        this.add("i686-windows-gnu", "x86", "windows", false)
        this.add("aarch64-windows-gnu", "arm64", "windows", false)
        this.add("armv7-windows-gnu", "arm", "windows", false)
        this.add("riscv64-windows-gnu", "riscv", "windows", false)
        this.add("x86_64-linux-gnu", "x64", "linux", false)
        this.add("i686-linux-gnu", "x86", "linux", false)
        this.add("aarch64-linux-gnu", "arm64", "linux", false)
        this.add("armv7-linux-gnueabihf", "arm", "linux", false)
        this.add("riscv64-linux-gnu", "riscv", "linux", false)
        this.add("x86_64-darwin", "x64", "darwin", false)
        this.add("i686-darwin", "x86", "darwin", false)
        this.add("aarch64-darwin", "arm64", "darwin", false)
        this.add("armv7-darwin", "arm", "darwin", false)
        this.add("riscv64-darwin", "riscv", "darwin", false)
        /* bare metal / noabi：无 CRT、无系统调用、无导入表 */
        this.add("x86_64-none-elf", "x64", "none", true)
        this.add("i686-none-elf", "x86", "none", false)
        this.add("aarch64-none-elf", "arm64", "none", false)
        this.add("armv7-none-eabi", "arm", "none", false)
        this.add("riscv64-none-elf", "riscv", "none", false)
    }

    add(triple: string, arch: string, os: string, backend: bool): void {
        this.items.add(new Target(triple, arch, os, backend))
    }

    count(): int {
        return this.items.length
    }

    find(triple: string): Target {
        for t in this.items {
            if t.triple == triple {
                return t
            }
        }
        return nil
    }

    /* 架构名规范化：接受 x86_64 / amd64 / aarch64 / i686 / armv7 / riscv64 等 */
    normArch(name: string): string {
        if name == "x86_64" || name == "amd64" || name == "x64" {
            return "x64"
        }
        if name == "i386" || name == "i686" || name == "x86" {
            return "x86"
        }
        if name == "aarch64" || name == "arm64" {
            return "arm64"
        }
        if name == "armv7" || name == "armv6" || name == "arm" {
            return "arm"
        }
        if name == "riscv64" || name == "riscv" {
            return "riscv"
        }
        return ""
    }

    /* 系统名规范化：接受 win32 / win / windows、gnu-linux / linux、macos / darwin 等 */
    normOs(name: string): string {
        if name == "windows" || name == "win" || name == "win32" || name == "win64" {
            return "windows"
        }
        if name == "linux" || name == "gnu" || name == "gnu-linux" || name == "unix" {
            return "linux"
        }
        if name == "darwin" || name == "macos" || name == "mac" || name == "osx" {
            return "darwin"
        }
        /* 无操作系统：none / bare / baremetal / noos / freestanding */
        if name == "none" || name == "bare" || name == "baremetal" || name == "noos" ||
           name == "freestanding" || name == "elf" {
            return "none"
        }
        return ""
    }

    /* 按 (arch, os) 精确查找目标 */
    findByArchOs(arch: string, osName: string): Target {
        for t in this.items {
            if t.arch == arch && t.os == osName {
                return t
            }
        }
        return nil
    }

    /* 支持完整三元组与 arch-os 简写（x64-windows / arm64-linux / x64-windows-gnu ...） */
    resolve(name: string): Target {
        var exact = this.find(name)
        if exact != nil {
            return exact
        }
        var dash = name.indexOf("-")
        if dash <= 0 {
            return nil
        }
        var arch = name.substring(0, dash)
        var rest = name.substring(dash + 1, name.length - dash - 1)
        for t in this.items {
            if t.arch == arch && t.os == rest {
                return t
            }
        }
        var dash2 = rest.indexOf("-")
        if dash2 > 0 {
            var os2 = rest.substring(0, dash2)
            for t in this.items {
                if t.arch == arch && t.os == os2 {
                    return t
                }
            }
        }
        return nil
    }

    printAll(): void {
        print("目标矩阵（" + (string)this.count() + " 项，* 表示本机可汇编并链接）：")
        for t in this.items {
            var mark = " "
            if t.backend {
                mark = "*"
            }
            print(" " + mark + " " + t.describe())
        }
    }
}
