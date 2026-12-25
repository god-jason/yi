// ============================================================================
// compiler / backend —— 目标代码生成接口
//
// 目的：让驱动、MIR、优化器与"具体指令集"完全解耦。
// 每个架构实现一个 MirCodeGenerator：
//   * x64    → X64CodeGenerator（已有，PE/COFF 输出）
//   * x86    → X86CodeGenerator（COFF 输出）
//   * arm64  → Arm64CodeGenerator（ELF 输出）
//   * arm    → ArmCodeGenerator（A32 / Thumb-2 / Thumb-1，ELF 输出）
//   * riscv  → RiscvCodeGenerator（ELF 输出）
//   * mips   → MipsCodeGenerator（mips32 o32 / mips64 n64，ELF 输出）
//   * loongarch → La64CodeGenerator（LA64，ELF 输出）
//
// 后端文件按架构分目录：src/backend/{x86,arm,riscv,mips,loongarch}/，
// 公共设施（字节发射、MIR 接口、寄存器分配）留在 src/backend/ 根下。
//
// 接口故意保持很小：
//   - generateFunction / emitEntryStub / resolveLocalLabels 是"发码"阶段；
//   - writeObject / writeExecutable 是"落盘"阶段；
//   - errorCount 供驱动汇总错误。
//
// 架构之间不共享指令发射逻辑（各指令集差异太大），但共享：
//   MIR、寄存器分配策略（线性扫描）、对象布局、符号命名、驱动编排。
// ============================================================================

import "backend/arm" { Arm64CodeGenerator, ArmCodeGenerator }
import "backend/loongarch" { La64CodeGenerator }
import "backend/mips" { MipsCodeGenerator }
import "backend/riscv" { RiscvCodeGenerator }
import "backend/x86" { X64CodeGenerator, X86CodeGenerator }
import "mir" { MirFunction }
import "semantic" { SemanticContext }

export interface MirCodeGenerator {
    errorCount(): int
    generateFunction(function_node: MirFunction)
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int
    resolveLocalLabels()
    writeObject(path: string): bool
    writeExecutable(path: string): bool
}

/* 按目标架构创建代码生成器；未实现的架构返回 nil，由驱动报错。 */
export function create_mir_code_generator(arch: string, context: SemanticContext,
                                   enable_registers: bool): MirCodeGenerator {
    if arch == "x64" {
        return new X64CodeGenerator(context, enable_registers)
    }
    if arch == "x86" {
        return new X86CodeGenerator(context, enable_registers)
    }
    if arch == "arm64" {
        return new Arm64CodeGenerator(context, enable_registers)
    }
    if arch == "arm" {
        return new ArmCodeGenerator(context, enable_registers, "arm")
    }
    /* ARMv4T / ARMv5TE：同一套 A32 生成器，靠 cpu 变体关掉 movw/movt 与硬件除法 */
    if arch == "arm7" {
        return new ArmCodeGenerator(context, enable_registers, "arm7")
    }
    if arch == "arm9" {
        return new ArmCodeGenerator(context, enable_registers, "arm9")
    }
    /* Cortex-M3：ARMv7-M，Thumb-2 编码（有 movw/movt 与 sdiv） */
    if arch == "m3" {
        return new ArmCodeGenerator(context, enable_registers, "m3")
    }
    /* Cortex-M4：Thumb-2 编码（同一套指令选择，换编码器） */
    if arch == "m4" {
        return new ArmCodeGenerator(context, enable_registers, "m4")
    }
    /* Cortex-M0：ARMv6-M，只有 16 位 Thumb 指令（无 IT / movw / sdiv） */
    if arch == "m0" {
        return new ArmCodeGenerator(context, enable_registers, "m0")
    }
    /* mips32 r2（o32）与 mips64 r2（n64）：同一套后端，靠 cpu 变体切换字长 */
    if arch == "mips" {
        return new MipsCodeGenerator(context, "mips")
    }
    if arch == "mips64" {
        return new MipsCodeGenerator(context, "mips64")
    }
    /* LoongArch64 */
    if arch == "loongarch" {
        return new La64CodeGenerator(context)
    }
    if arch == "riscv" {
        return new RiscvCodeGenerator(context, enable_registers)
    }
    return nil
}
