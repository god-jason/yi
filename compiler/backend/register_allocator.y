// ============================================================================
// compiler / backend —— 线性扫描寄存器分配
//
// 第一版 codegen 把所有虚拟寄存器放在栈槽，指令密度很低。
// 这里用经典的线性扫描（Linear Scan）把活跃区间映射到物理寄存器：
//   1) 遍历指令，记录每个 vreg 的首次出现（start）与最后出现（end）；
//   2) 按 start 升序扫描，维护"仍在活跃"的区间集合与已占用寄存器；
//   3) 区间结束时释放寄存器；没有空闲寄存器时该 vreg 溢出到栈槽。
//
// 为什么只用被调者保存寄存器（rbx/rsi/rdi/r12-r15）：
//   这些寄存器在 call 之后由被调者负责恢复，因此跨调用仍然有效，
//   不需要在每个调用点做"落栈/重载"，实现简单且正确性容易保证。
//   传参与返回值使用 rcx/rdx/r8/r9/rax，与分配池不冲突。
//
// 实现约束：全部用"只追加 + Map 记录"的数据组织，不做容器元素下标搬移。
// 对象在 Vector 内搬移依赖借用/拥有规则，是历史上最容易踩悬垂的写法；
// 区间数量很小（等于 vreg 数），用并行 int 数组 + Map 完全够用。
//
// 分配结果：vreg → 物理寄存器编号；未出现在表中的 vreg 走栈槽。
// ============================================================================

import "backend/x86" { REG_R12, REG_R13, REG_R14, REG_R15, REG_RBX, REG_RDI, REG_RSI }
import "mir" { MirFunction, MirInstr, MirOpcode }
import "optimize" { mir_writes_dest }

export class RegisterAllocator {
    /* 分配池：全部是被调者保存寄存器，跨调用安全 */
    var pool: Vector<int> = []

    init() {
        this.pool = []
        this.pool.push(REG_RBX)
        this.pool.push(REG_RSI)
        this.pool.push(REG_RDI)
        this.pool.push(REG_R12)
        this.pool.push(REG_R13)
        this.pool.push(REG_R14)
        this.pool.push(REG_R15)
    }

    poolSize(): int {
        return this.pool.length
    }

    allocate(function_node: MirFunction): Map<int, int> {
        var allocation = new Map<int, int>()
        if function_node.registerCount <= 0 {
            return allocation
        }
        /* 1) 收集活跃区间：slot 下标 → vreg/start/end（end 用 Map 更新） */
        var interval_vregs: Vector<int> = []
        var interval_starts: Vector<int> = []
        var interval_ends: Map<int, int> = new Map<int, int>()
        var slot_of_vreg: Map<int, int> = new Map<int, int>()
        var position = 0
        /* 形参在函数入口就活跃：必须先登记（start = 0），否则它与"首次使用位置"
         * 更晚的另一个形参可能被判为不重叠、共用同一寄存器，序言保存时互相覆盖。 */
        for parameter in function_node.parameters {
            if !slot_of_vreg.has(parameter) {
                var parameter_slot = interval_vregs.length
                interval_vregs.push(parameter)
                interval_starts.push(0)
                interval_ends.set(parameter_slot, 0)
                slot_of_vreg.set(parameter, parameter_slot)
            }
        }
        for instr in function_node.instructions {
            var touched = mir_touched_registers(instr)
            for vreg in touched {
                if slot_of_vreg.has(vreg) {
                    interval_ends.set(slot_of_vreg[vreg], position)
                } else {
                    var slot = interval_vregs.length
                    interval_vregs.push(vreg)
                    interval_starts.push(position)
                    interval_ends.set(slot, position)
                    slot_of_vreg.set(vreg, slot)
                }
            }
            position += 1
        }
        if interval_vregs.length == 0 {
            return allocation
        }
        /* 1.5) 回边检测：线性指令列表里循环体只出现一次，回边会让"区间结束于
         *      最后一次线性使用"的判断失效 —— 循环下一轮再读时寄存器可能已被
         *      循环体复用。保守做法：存在回边时把所有区间延伸到函数末尾，
         *      循环函数因此更容易溢出到栈槽，但语义一定正确。 */
        if has_back_edge(function_node) {
            var reset_slot = 0
            while reset_slot < interval_vregs.length {
                interval_ends.set(reset_slot, 1000000)
                reset_slot += 1
            }
        }
        /* 2) 按 start 升序得到处理顺序（选择最小，标记用 Map，避免元素搬移） */
        var done: Map<int, bool> = new Map<int, bool>()
        var ordered: Vector<int> = []
        while ordered.length < interval_vregs.length {
            var best_slot = -1
            var best_start = 0
            var probe = 0
            while probe < interval_vregs.length {
                if !done.has(probe) {
                    var probe_start = interval_starts[probe]
                    if best_slot < 0 || probe_start < best_start {
                        best_slot = probe
                        best_start = probe_start
                    }
                }
                probe += 1
            }
            if best_slot < 0 {
                break
            }
            done.set(best_slot, true)
            ordered.push(best_slot)
        }
        /* 3) 线性扫描 */
        var active_slots: Vector<int> = []
        var active_ends: Vector<int> = []
        var active_registers: Vector<int> = []
        for slot in ordered {
            var start = interval_starts[slot]
            var end = interval_ends[slot]
            /* 释放已经结束的区间 */
            var scan = 0
            while scan < active_slots.length {
                if active_ends[scan] < start {
                    active_slots.remove(scan)
                    active_ends.remove(scan)
                    active_registers.remove(scan)
                    continue
                }
                scan += 1
            }
            /* 找空闲寄存器 */
            var assigned = -1
            for candidate in this.pool {
                if !vector_contains_int(active_registers, candidate) {
                    assigned = candidate
                    break
                }
            }
            if assigned >= 0 {
                /* 取过地址的 vreg 必须留在栈槽：地址才有稳定含义 */
                if vector_contains_int(function_node.forcedSpills, interval_vregs[slot]) {
                    assigned = -1
                }
            }
            if assigned >= 0 {
                allocation.set(interval_vregs[slot], assigned)
                active_slots.push(slot)
                active_ends.push(end)
                active_registers.push(assigned)
            }
            /* assigned == -1：溢出到栈槽，由 codegen 按 vreg 下标寻址 */
        }
        return allocation
    }
}

/* 指令涉及的全部 vreg（读 + 写），用于活跃区间 */
export function mir_touched_registers(instr: MirInstr): Vector<int> {
    var out: Vector<int> = []
    if mir_writes_dest(instr) {
        out.push(instr.dest)
    }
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

export function vector_contains_int(values: Vector<int>, needle: int): bool {
    for value in values {
        if value == needle {
            return true
        }
    }
    return false
}

/* 函数内是否存在向后跳转（循环回边）。 */
export function has_back_edge(function_node: MirFunction): bool {
    var label_positions: Map<string, int> = new Map<string, int>()
    var position = 0
    for instr in function_node.instructions {
        if instr.opcode == MirOpcode.MoLabel {
            label_positions.set(instr.target, position)
        } else if instr.opcode == MirOpcode.MoJump ||
                  instr.opcode == MirOpcode.MoJumpIfZero ||
                  instr.opcode == MirOpcode.MoJumpIfNotZero {
            if label_positions.has(instr.target) {
                var target_position = label_positions[instr.target]
                if target_position <= position {
                    return true
                }
            }
        }
        position += 1
    }
    return false
}
