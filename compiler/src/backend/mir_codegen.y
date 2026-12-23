// ============================================================================
// compiler / backend —— 目标代码生成接口
//
// 目的：让驱动、MIR、优化器与"具体指令集"完全解耦。
// 每个架构实现一个 MirCodeGenerator：
//   * x64    → X64CodeGenerator（已有，PE/COFF 输出）
//   * x86    → X86CodeGenerator（COFF 输出）
//   * arm64  → Arm64CodeGenerator（ELF 输出）
//   * arm    → ArmCodeGenerator（ELF 输出）
//   * riscv  → RiscvCodeGenerator（ELF 输出）
//
// 接口故意保持很小：
//   - generateFunction / emitEntryStub / resolveLocalLabels 是"发码"阶段；
//   - writeObject / writeExecutable 是"落盘"阶段；
//   - errorCount 供驱动汇总错误。
//
// 架构之间不共享指令发射逻辑（各指令集差异太大），但共享：
//   MIR、寄存器分配策略（线性扫描）、对象布局、符号命名、驱动编排。
// ============================================================================

interface MirCodeGenerator {
    errorCount(): int
    generateFunction(function_node: MirFunction): void
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int
    resolveLocalLabels(): void
    writeObject(path: string): bool
    writeExecutable(path: string): bool
}

/* 按目标架构创建代码生成器；未实现的架构返回 nil，由驱动报错。 */
function create_mir_code_generator(arch: string, context: SemanticContext,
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
        return new ArmCodeGenerator(context, enable_registers)
    }
    if arch == "riscv" {
        return new RiscvCodeGenerator(context, enable_registers)
    }
    return nil
}
