// ============================================================================
// compiler / semantic —— 目标信息
//
// 只保存"影响语义与布局"的目标属性：
//   * 字长（指针/整数宽度）：x64/arm64 → 8，x86/arm/riscv32 → 4
//   * 对象头大小：64 位 24 字节，32 位 20 字节
//
// 具体的指令编码、调用约定、目标文件格式属于 backend/platform 层，
// 这里只提供语义层需要的最小集合。
// ============================================================================

export class TargetInfo {
    var arch: string = "x64"
    var platform: string = "windows"
    var wordSize: int = 8
    var headerSize: int = 24

    init(arch: string, platform: string) {
        this.arch = arch
        this.platform = platform
        /* 32 位目标：x86 / arm（ARMv7-A32）/ arm7（ARMv4T）/ arm9（ARMv5TE）/
         * m3（ARMv7-M Thumb-2）/ m4（ARMv7E-M Thumb-2）/ m0（ARMv6-M Thumb）/
         * mips（mips32 r2，o32） */
        if arch == "x86" || arch == "arm" || arch == "arm7" || arch == "arm9" ||
           arch == "m3" || arch == "m4" || arch == "m0" || arch == "mips" {
            this.wordSize = 4
            this.headerSize = 20
        } else {
            this.wordSize = 8
            this.headerSize = 24
        }
    }

    static defaults(): TargetInfo {
        return new TargetInfo("x64", "windows")
    }

    is64Bit(): bool {
        return this.wordSize == 8
    }

    /* 目标三元组：x86_64-windows-gnu 形式（缓存键与调试信息使用） */
    triple(): string {
        var arch_name = "x86_64"
        if this.arch == "x86" {
            arch_name = "i386"
        } else if this.arch == "arm64" {
            arch_name = "aarch64"
        } else if this.arch == "arm" {
            arch_name = "armv7"
        } else if this.arch == "arm7" {
            arch_name = "armv4t"
        } else if this.arch == "arm9" {
            arch_name = "armv5te"
        } else if this.arch == "m4" {
            arch_name = "thumbv7em"
        } else if this.arch == "m3" {
            arch_name = "thumbv7m"
        } else if this.arch == "m0" {
            arch_name = "thumbv6m"
        } else if this.arch == "mips" {
            arch_name = "mipsel"
        } else if this.arch == "mips64" {
            arch_name = "mips64el"
        } else if this.arch == "loongarch" {
            arch_name = "loongarch64"
        } else if this.arch == "riscv" {
            arch_name = "riscv64"
        }
        var platform_name = this.platform + "-gnu"
        if this.platform == "none" {
            platform_name = "none"
        }
        return arch_name + "-" + platform_name
    }

    describe(): string {
        return this.triple() + " (word=" + (string)this.wordSize +
               ", header=" + (string)this.headerSize + ")"
    }
}
