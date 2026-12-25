// ============================================================================
// compiler / optimize —— 常量折叠 + 强度削弱
//
// 常量折叠：
//   * 直线段内跟踪 vreg 的常量值（ConstInt / Move from constant）；
//   * 两个操作数都是常量时，把算术/位运算/比较直接折成 ConstInt；
//   * 遇到标签或函数调用（可能改变全局状态）时清空常量表 —— 保守但正确。
//
// 强度削弱：
//   * 乘以 2 的幂 → 左移；
//   * 除以 2 的幂暂不处理（整数除法需要处理负数舍入，等 MIR 有更精确的类型信息再做）。
//
// 浮点不参与折叠（与项目既有约定一致：浮点语义依赖目标平台，编译期求值易错）。
// ============================================================================

import "mir" { MirCompareOp, MirFunction, MirOpcode }

export class ConstantFoldingPass extends MirPassBase {
    var foldCount: int = 0

    passName(): string {
        return "const_fold"
    }

    execute(function_node: MirFunction): bool {
        this.foldCount = 0
        var constants = new MirConstantTable()
        var instructions = function_node.instructions
        var index = 0
        while index < instructions.length {
            var instr = instructions[index]
            var opcode = instr.opcode
            if opcode == MirOpcode.MoLabel || opcode == MirOpcode.MoJump ||
               opcode == MirOpcode.MoJumpIfZero || opcode == MirOpcode.MoJumpIfNotZero ||
               opcode == MirOpcode.MoCall || opcode == MirOpcode.MoCallIndirect {
                /* 控制流合流或外部调用：之前的常量推断不再可靠 */
                constants.clear()
                index += 1
                continue
            }
            if opcode == MirOpcode.MoConstInt {
                constants.set(instr.dest, instr.intValue)
                index += 1
                continue
            }
            if opcode == MirOpcode.MoMove {
                if constants.has(instr.src1) {
                    instr.opcode = MirOpcode.MoConstInt
                    instr.intValue = constants.get(instr.src1)
                    instr.src1 = -1
                    constants.set(instr.dest, instr.intValue)
                    this.foldCount += 1
                } else {
                    constants.forget(instr.dest)
                }
                index += 1
                continue
            }
            if opcode == MirOpcode.MoAdd || opcode == MirOpcode.MoSub ||
               opcode == MirOpcode.MoMul || opcode == MirOpcode.MoBitAnd ||
               opcode == MirOpcode.MoBitOr || opcode == MirOpcode.MoBitXor ||
               opcode == MirOpcode.MoShl || opcode == MirOpcode.MoShr {
                if constants.has(instr.src1) && constants.has(instr.src2) {
                    var left = constants.get(instr.src1)
                    var right = constants.get(instr.src2)
                    var value = fold_binary_integer(opcode, left, right)
                    instr.opcode = MirOpcode.MoConstInt
                    instr.intValue = value
                    instr.src1 = -1
                    instr.src2 = -1
                    constants.set(instr.dest, value)
                    this.foldCount += 1
                } else {
                    constants.forget(instr.dest)
                }
                index += 1
                continue
            }
            if opcode == MirOpcode.MoCompare {
                if constants.has(instr.src1) && constants.has(instr.src2) {
                    var compare_left = constants.get(instr.src1)
                    var compare_right = constants.get(instr.src2)
                    var result = 0
                    if compare_integers(instr.intValue, compare_left, compare_right) {
                        result = 1
                    }
                    instr.opcode = MirOpcode.MoConstInt
                    instr.intValue = result
                    instr.src1 = -1
                    instr.src2 = -1
                    constants.set(instr.dest, result)
                    this.foldCount += 1
                } else {
                    constants.forget(instr.dest)
                }
                index += 1
                continue
            }
            if opcode == MirOpcode.MoLogicalNot {
                if constants.has(instr.src1) {
                    var operand = constants.get(instr.src1)
                    var negated = 0
                    if operand == 0 {
                        negated = 1
                    }
                    instr.opcode = MirOpcode.MoConstInt
                    instr.intValue = negated
                    instr.src1 = -1
                    constants.set(instr.dest, negated)
                    this.foldCount += 1
                } else {
                    constants.forget(instr.dest)
                }
                index += 1
                continue
            }
            if opcode == MirOpcode.MoNeg {
                if constants.has(instr.src1) {
                    var neg_operand = constants.get(instr.src1)
                    instr.opcode = MirOpcode.MoConstInt
                    instr.intValue = -neg_operand
                    instr.src1 = -1
                    constants.set(instr.dest, instr.intValue)
                    this.foldCount += 1
                } else {
                    constants.forget(instr.dest)
                }
                index += 1
                continue
            }
            if mir_writes_dest(instr) {
                constants.forget(instr.dest)
            }
            index += 1
        }
        return this.foldCount > 0
    }
}

export class StrengthReducePass extends MirPassBase {
    var changeCount: int = 0

    passName(): string {
        return "strength_reduce"
    }

    execute(function_node: MirFunction): bool {
        this.changeCount = 0
        var constants = new MirConstantTable()
        var instructions = function_node.instructions
        var index = 0
        while index < instructions.length {
            var instr = instructions[index]
            var opcode = instr.opcode
            if opcode == MirOpcode.MoLabel || opcode == MirOpcode.MoJump ||
               opcode == MirOpcode.MoJumpIfZero || opcode == MirOpcode.MoJumpIfNotZero ||
               opcode == MirOpcode.MoCall || opcode == MirOpcode.MoCallIndirect {
                constants.clear()
                index += 1
                continue
            }
            if opcode == MirOpcode.MoConstInt {
                constants.set(instr.dest, instr.intValue)
                index += 1
                continue
            }
            if opcode == MirOpcode.MoMul && constants.has(instr.src2) {
                var factor = constants.get(instr.src2)
                var shift = power_of_two_shift(factor)
                if shift >= 0 {
                    /* 乘 2 的幂 → 左移：功能等价，且后端少一次乘法 */
                    instr.opcode = MirOpcode.MoShl
                    instr.src2 = -1
                    instr.intValue = shift
                    this.changeCount += 1
                }
                constants.forget(instr.dest)
                index += 1
                continue
            }
            if mir_writes_dest(instr) {
                constants.forget(instr.dest)
            }
            index += 1
        }
        return this.changeCount > 0
    }
}

export function fold_binary_integer(opcode: int, left: int, right: int): int {
    if opcode == MirOpcode.MoAdd {
        return left + right
    }
    if opcode == MirOpcode.MoSub {
        return left - right
    }
    if opcode == MirOpcode.MoMul {
        return left * right
    }
    if opcode == MirOpcode.MoBitAnd {
        return left & right
    }
    if opcode == MirOpcode.MoBitOr {
        return left | right
    }
    if opcode == MirOpcode.MoBitXor {
        return left ^ right
    }
    if opcode == MirOpcode.MoShl {
        return left << right
    }
    if opcode == MirOpcode.MoShr {
        return left >> right
    }
    return 0
}

export function compare_integers(compare_code: int, left: int, right: int): bool {
    if compare_code == MirCompareOp.McEq {
        return left == right
    }
    if compare_code == MirCompareOp.McNe {
        return left != right
    }
    if compare_code == MirCompareOp.McLt {
        return left < right
    }
    if compare_code == MirCompareOp.McLe {
        return left <= right
    }
    if compare_code == MirCompareOp.McGt {
        return left > right
    }
    if compare_code == MirCompareOp.McGe {
        return left >= right
    }
    return false
}

/* 2 的幂返回移位量，否则 -1。 */
export function power_of_two_shift(value: int): int {
    if value <= 0 {
        return -1
    }
    if value == 1 {
        return 0
    }
    if value == 2 {
        return 1
    }
    if value == 4 {
        return 2
    }
    if value == 8 {
        return 3
    }
    if value == 16 {
        return 4
    }
    if value == 32 {
        return 5
    }
    if value == 64 {
        return 6
    }
    if value == 128 {
        return 7
    }
    if value == 256 {
        return 8
    }
    if value == 512 {
        return 9
    }
    if value == 1024 {
        return 10
    }
    return -1
}
