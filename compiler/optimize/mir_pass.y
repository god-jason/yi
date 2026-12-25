// ============================================================================
// compiler / optimize —— MIR 优化框架
//
// 与旧实现的差别：
//   旧优化器只能在 AST 上做"常量折叠/局部传播"，因为 AST 里混着语义与副作用，
//   稍微激进一点就会改变语义（项目历史上有过常量传播误判导致编译器自身崩溃）。
//   这里优化作用在结构化的 MIR 上：
//     * 指令显式读写虚拟寄存器，数据流一目了然；
//     * 每条指令有无副作用是明确的（调用/返回/写入有副作用，算术没有）；
//     * pass 之间通过"标签切分直线段"保守处理控制流，先保证正确性。
//
// pass 以基类多态组织（而不是接口数组），避免泛型擦除 + 接口派发在容器里的组合风险。
// ============================================================================

import "mir" { MirFunction, MirInstr, MirOpcode }

export class MirPassBase {
    passName(): string {
        return "pass"
    }

    /* 返回 true 表示本次运行有改动（PassManager 用于统计与迭代） */
    execute(function_node: MirFunction): bool {
        return false
    }
}

export class MirPassManager {
    var passes: Vector<MirPassBase> = []
    var optLevel: int = 1
    var verbose: bool = false
    var lastReport: string = ""

    init(opt_level: int, verbose: bool) {
        this.passes = []
        this.optLevel = opt_level
        this.verbose = verbose
        this.lastReport = ""
    }

    push(pass: MirPassBase) {
        this.passes.push(pass)
    }

    /* 对一批函数运行全部 pass；每轮至少两次（第二轮吃第一轮产生的机会）。 */
    runAll(functions: Vector<MirFunction>) {
        if this.optLevel <= 0 {
            return
        }
        var rounds = 2
        if this.optLevel >= 2 {
            rounds = 3
        }
        var round = 0
        var total_changes = 0
        while round < rounds {
            var changes = 0
            for function_node in functions {
                if function_node.isExtern {
                    continue
                }
                for pass in this.passes {
                    if pass.execute(function_node) {
                        changes += 1
                    }
                }
            }
            total_changes += changes
            round += 1
            if changes == 0 {
                break
            }
        }
        this.lastReport = "passes=" + (string)this.passes.length +
                          " rounds=" + (string)round +
                          " changes=" + (string)total_changes
    }
}

/* ---------------------------------------------------------------- 指令属性 */

/* 指令是否写 dest */
export function mir_writes_dest(instr: MirInstr): bool {
    if instr.dest < 0 {
        return false
    }
    var opcode = instr.opcode
    if opcode == MirOpcode.MoNop || opcode == MirOpcode.MoLabel ||
       opcode == MirOpcode.MoJump || opcode == MirOpcode.MoJumpIfZero ||
       opcode == MirOpcode.MoJumpIfNotZero || opcode == MirOpcode.MoReturn ||
       opcode == MirOpcode.MoStoreGlobal || opcode == MirOpcode.MoStoreField ||
       opcode == MirOpcode.MoStoreIndirect {
        return false
    }
    return true
}

/* 指令是否有副作用（不能因为结果未使用就删掉） */
export function mir_has_side_effect(instr: MirInstr): bool {
    var opcode = instr.opcode
    if opcode == MirOpcode.MoCall || opcode == MirOpcode.MoCallIndirect ||
       opcode == MirOpcode.MoCallMethod {
        return true
    }
    if opcode == MirOpcode.MoNewObject || opcode == MirOpcode.MoNewMap {
        return true
    }
    /* Map 写入：dest 只是探测下标的暂存槽，结果无人使用也不能删 */
    if opcode == MirOpcode.MoMapSet {
        return true
    }
    /* Vector 写入：add/set 修改容器本身，返回值常被丢弃，绝不能当死代码删 */
    if opcode == MirOpcode.MoVectorAdd || opcode == MirOpcode.MoVectorSet {
        return true
    }
    if opcode == MirOpcode.MoReturn || opcode == MirOpcode.MoStoreGlobal ||
       opcode == MirOpcode.MoStoreField || opcode == MirOpcode.MoStoreIndirect ||
       opcode == MirOpcode.MoPushArg {
        return true
    }
    return false
}

/* 指令读取的虚拟寄存器（用于活跃性/死代码判断） */
export function mir_read_registers(instr: MirInstr): Vector<int> {
    var out: Vector<int> = []
    if instr.src1 >= 0 {
        out.push(instr.src1)
    }
    if instr.src2 >= 0 {
        out.push(instr.src2)
    }
    for argument in instr.arguments {
        out.push(argument)
    }
    return out
}

/* 简化的常量表：只在直线段（两个标签之间）内有效。
 * 跨控制流合流时值可能不同，因此遇到标签必须清空 —— 这是正确性底线。
 *
 * 失效（forget）与清空（clear）都用"纪元号"实现，不调用 Map.delete：
 * 阶段 0 的引导编译器把 Map.delete 的参数按原始值传递（与泛型形参的装箱
 * 约定不一致），用 delete 的代码在 y1 编出来的产物里会踩空指针。纪元号
 * 方案只有 Map.set/has/取下标，两个阶段的行为都正确。 */
export class MirConstantTable {
    var values: Map<int, int> = new Map<int, int>()
    var stamps: Map<int, int> = new Map<int, int>()
    var epoch: int = 1

    clear() {
        this.epoch += 1
    }

    set(register: int, value: int) {
        if register >= 0 {
            this.values.set(register, value)
            this.stamps.set(register, this.epoch)
        }
    }

    has(register: int): bool {
        if !this.stamps.has(register) {
            return false
        }
        return this.stamps[register] == this.epoch
    }

    get(register: int): int {
        if this.has(register) {
            return this.values[register]
        }
        return 0
    }

    forget(register: int) {
        if this.has(register) {
            this.stamps.set(register, 0)
        }
    }
}
