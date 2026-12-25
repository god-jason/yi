// ============================================================================
// compiler / optimize —— 复制传播 / 死代码消除 / 分支化简
//
// 这三个 pass 都只做"保守但确定安全"的变换：
//   * 复制传播：只在直线段内跟踪 Move 别名，遇到标签/调用立即清空；
//   * 死代码：删除"结果从未被任何指令读取、且自身无副作用"的指令；
//   * 分支化简：删除跳到紧邻标签的无条件跳转。
//
// 不做的事（留给后续阶段）：
//   * 跨基本块的数据流分析（需要 CFG 与支配关系）；
//   * 调用点的寄存器/栈帧优化；
//   * 循环不变量外提。
// ============================================================================

import "mir" { MirFunction, MirInstr, MirOpcode }

export class CopyPropagationPass extends MirPassBase {
    var changeCount: int = 0

    passName(): string {
        return "copy_prop"
    }

    execute(function_node: MirFunction): bool {
        this.changeCount = 0
        var aliases: Map<int, int> = new Map<int, int>()
        var instructions = function_node.instructions
        var index = 0
        while index < instructions.length {
            var instr = instructions[index]
            var opcode = instr.opcode
            if opcode == MirOpcode.MoLabel || opcode == MirOpcode.MoJump ||
               opcode == MirOpcode.MoJumpIfZero || opcode == MirOpcode.MoJumpIfNotZero ||
               opcode == MirOpcode.MoCall || opcode == MirOpcode.MoCallIndirect {
                aliases.clear()
                index += 1
                continue
            }
            /* 源操作数替换成最终别名。
             * 取地址指令的源不能替换：它的语义是"这个 vreg 的栈槽地址"，
             * 换成别名会指向另一个（可能没被分配的）槽位，读出来就是垃圾。 */
            if instr.src1 >= 0 && opcode != MirOpcode.MoAddressOf {
                var resolved1 = resolve_alias(aliases, instr.src1)
                if resolved1 != instr.src1 {
                    instr.src1 = resolved1
                    this.changeCount += 1
                }
            }
            if instr.src2 >= 0 {
                var resolved2 = resolve_alias(aliases, instr.src2)
                if resolved2 != instr.src2 {
                    instr.src2 = resolved2
                    this.changeCount += 1
                }
            }
            var argument_index = 0
            while argument_index < instr.arguments.length {
                var resolved_argument = resolve_alias(aliases, instr.arguments[argument_index])
                if resolved_argument != instr.arguments[argument_index] {
                    instr.arguments[argument_index] = resolved_argument
                    this.changeCount += 1
                }
                argument_index += 1
            }
            /* 记录/清除别名。清除用"置 -1"而不是 Map.delete：阶段 0 的引导编译器
             * 把 delete 的参数按原始值传（与装箱约定不一致），用 delete 会踩空指针。
             * 写入 dest 时，凡是别名指向 dest 的寄存器（dest 的值已变）都要失效；
             * 否则 `var b = a` 之后修改 a，后续读 b 会被错误替换成新 a。 */
            if opcode == MirOpcode.MoMove && instr.src1 >= 0 {
                invalidate_alias_target(aliases, instr.dest)
                aliases.set(instr.dest, instr.src1)
            } else if mir_writes_dest(instr) {
                invalidate_alias_target(aliases, instr.dest)
            }
            index += 1
        }
        return this.changeCount > 0
    }
}

export class DeadCodePass extends MirPassBase {
    passName(): string {
        return "dead_code"
    }

    execute(function_node: MirFunction): bool {
        var instructions = function_node.instructions
        /* 统计所有被读取的 vreg（保守：只要被读过就保留其生产指令） */
        var used: Map<int, bool> = new Map<int, bool>()
        for instr in instructions {
            for register in mir_read_registers(instr) {
                used.set(register, true)
            }
        }
        /* 被闭包捕获的 vreg 在函数体内没有读取点，但闭包会按栈槽读它，
         * 必须当成"已使用"，否则写入指令被删掉，闭包永远读到 0。 */
        for captured in function_node.capturedRegisters {
            used.set(captured, true)
        }
        var kept: Vector<MirInstr> = []
        var removed = 0
        for instr in instructions {
            if instr.opcode == MirOpcode.MoNop {
                removed += 1
                continue
            }
            if mir_writes_dest(instr) && !mir_has_side_effect(instr) && !used.has(instr.dest) {
                removed += 1
                continue
            }
            kept.push(instr)
        }
        if removed > 0 {
            function_node.instructions = kept
        }
        return removed > 0
    }
}

export class BranchSimplifyPass extends MirPassBase {
    passName(): string {
        return "branch_simplify"
    }

    execute(function_node: MirFunction): bool {
        var instructions = function_node.instructions
        var kept: Vector<MirInstr> = []
        var removed = 0
        var index = 0
        while index < instructions.length {
            var instr = instructions[index]
            if instr.opcode == MirOpcode.MoJump && index + 1 < instructions.length {
                var next = instructions[index + 1]
                if next.opcode == MirOpcode.MoLabel && next.target == instr.target {
                    /* 跳到紧邻标签：直接删掉跳转，控制流自然落下去 */
                    removed += 1
                    index += 1
                    continue
                }
            }
            kept.push(instr)
            index += 1
        }
        if removed > 0 {
            function_node.instructions = kept
        }
        return removed > 0
    }
}

/* 沿别名链找到最终寄存器（防御性限制跳数，避免异常环导致死循环）。
 * 别名表里 -1 表示"已失效"，与"没有记录"等价。 */
export function resolve_alias(aliases: Map<int, int>, register: int): int {
    var current = register
    var steps = 0
    while steps < 16 {
        if !aliases.has(current) {
            return current
        }
        var next = aliases[current]
        if next < 0 || next == current {
            return current
        }
        current = next
        steps += 1
    }
    return current
}

/* 某个寄存器被重新赋值：使"别名指向它"以及"它自身作为别名"的记录全部失效。 */
function invalidate_alias_target(aliases: Map<int, int>, register: int): int {
    if aliases.has(register) {
        aliases.set(register, -1)
    }
    var stale: Vector<int> = []
    for key in aliases.keys() {
        if key != register && resolve_alias(aliases, key) == register {
            stale.push(key)
        }
    }
    var index = 0
    while index < stale.length {
        aliases.set(stale[index], -1)
        index += 1
    }
    return 0
}
