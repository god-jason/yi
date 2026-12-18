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
    var items: Array<Target>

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
        this.add("aarch64-darwin", "arm64", "darwin", false)
        this.add("armv7-darwin", "arm", "darwin", false)
        this.add("riscv64-darwin", "riscv", "darwin", false)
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
