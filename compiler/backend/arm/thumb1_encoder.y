// ============================================================================
// compiler / backend —— thumb-1（ARMv6-M / Cortex-M0）指令编码
//
// 定位：与 ArmEncoder（A32）、Thumb2Encoder（Thumb-2）实现同一套发射接口，
//       供 ArmCodeGenerator 复用。Cortex-M0 只实现了 ARMv6-M 的 16 位 Thumb
//       子集：没有 IT 块、没有条件执行的数据运算、没有 movw/movt、没有 sdiv、
//       大多数指令的寄存器字段只有 3 位（只能寻址 r0-r7）。
//
// 因此这一层的差异不只是"换字节"，而是三条结构性约束：
//   1. 帧指针：Thumb-1 够不着 r11，所以帧指针改用 r7；
//   2. 槽位寻址：ldr/str 的 16 位形式只支持"基址 + 非负立即数"，而槽位相对
//      帧指针是负偏移。这里把槽位统一换算成 [sp + 非负偏移]（区间 0..1020，
//      覆盖 255 个虚拟寄存器），超出时借 r6 中转地址；
//   3. 条件执行：数据运算没有条件码字段，条件置值（mov<cond>）改写成
//      "b<inv> 跳过 / movs / 落点"。
//
// 寄存器使用约定（与 ArmCodeGenerator 的模型一致）：
//   r0-r3  表达式计算的临时寄存器；
//   r4-r6  本层临时寄存器（只在单条指令的编码内使用，绝不跨指令保存）；
//   r7     帧指针；lr 返回地址；
//   32 位常量走函数末尾的文字池（ldr Rd, [pc, #imm8*4]）。
// ============================================================================

import "backend" { ByteEmitter }

export class Thumb1Encoder extends ArmEncoder {
    /* 当前函数帧大小：固定由 [sp + frameSize - 槽偏移] 访问栈槽 */
    var frameSize: int
    /* 条件置值 / 内联除法生成的局部标签计数 */
    var localLabelCounter: int

    init(emitter: ByteEmitter, cpu: string) {
        super(emitter, cpu)
        this.frameSize = 0
        this.localLabelCounter = 0
    }

    /* ARMv6-M：没有 movw/movt、没有硬件除法，32 位常量只能走文字池 */
    supportsMovWide(): bool {
        return false
    }

    supportsHardwareDivide(): bool {
        return false
    }

    usesLiteralPool(): bool {
        return true
    }

    /* 记下本函数的帧大小：槽位 [fp - k] 换算成 [sp + frame - k] 访问 */
    beginFunction(frame: int) {
        this.frameSize = frame
    }

    /* ------------------------------------------------------------ 基础发射 */

    /* 发一个 16 位半字（小端） */
    emitHalf(value: int) {
        this.emitter.emitByte(value & 0xFF)
        this.emitter.emitByte((value >> 8) & 0xFF)
    }

    /* 新局部标签（同一 .text 内唯一） */
    freshLabel(prefix: string): string {
        this.localLabelCounter += 1
        return ".Lt1" + prefix + (string)this.localLabelCounter
    }

    /* 逻辑寄存器 → 物理寄存器：帧指针落在 r7 上 */
    physicalRegister(register: int): int {
        if register == ArmRegister.Fp {
            return 7
        }
        return register
    }

    /* ------------------------------------------------------------ 文字池 */

    /* 把一个 32 位常量 / 符号地址装进 rd（rd 可以是 r0-r7，高寄存器借 r6） */
    loadLiteralTo(rd: int, value: int, symbol: string) {
        var target = rd
        if target >= 8 || target == ArmRegister.Sp {
            target = 6
        }
        this.literals.push(new ArmLiteral(this.position(), value, symbol))
        this.emitHalf(0x4800 | ((target & 7) << 8))
        if target != rd {
            this.movRegister(rd, target)
        }
    }

    /* 文字池落盘：函数末尾按 4 字节对齐铺数据，回填每条 ldr 的 imm8。
     * Thumb 的 PC 是"本指令 + 4"，且取值的两个字地址低位被清零。 */
    flushLiteralPool() {
        if this.literals.length == 0 {
            return
        }
        while this.position() % 4 != 0 {
            this.emitter.emitByte(0)
        }
        var pool = this.position()
        var index = 0
        while index < this.literals.length {
            var item = this.literals[index]
            var pc = (item.position + 4) & 0xFFFFFFFC
            var offset = pool + index * 4 - pc
            if offset < 0 || offset > 1020 || offset % 4 != 0 {
                this.truncatedBranches += 1
            }
            var word = this.emitter.buffer.getUint16(item.position)
            this.emitter.buffer.setUint16(item.position,
                                          (word & 0xFF00) | ((offset >> 2) & 0xFF))
            if item.symbol.length > 0 {
                this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkAbs32,
                                              item.symbol))
            }
            this.emitWord(item.value & 0xFFFFFFFF)
            index += 1
        }
        this.literals = []
    }

    /* ------------------------------------------------------------ 常量与传送 */

    /* mov Rd, #imm：0..255 一条 movs，其余走文字池 */
    movImmediate(rd: int, value: int) {
        this.movUnsigned(rd, value)
    }

    movUnsigned(rd: int, value: int) {
        var target = this.physicalRegister(rd)
        if value >= 0 && value <= 255 && target < 8 {
            this.emitHalf(0x2000 | ((target & 7) << 8) | (value & 0xFF))
            return
        }
        this.loadLiteralTo(rd, value, "")
    }

    /* 取符号地址（字符串常量）：文字池 + R_ARM_ABS32 */
    loadSymbolAddress(rd: int, symbol: string) {
        this.loadLiteralTo(rd, 0, symbol)
    }

    /* mov Rd, Rm：0x4600 形式覆盖 r0-r12，SP 需要单独编码 */
    movRegister(rd: int, rm: int) {
        var destination = this.physicalRegister(rd)
        var source = this.physicalRegister(rm)
        if destination == source {
            return
        }
        if destination == ArmRegister.Sp {
            /* Thumb-1 没有 "mov sp, rm"：恢复帧指针只能用"加回帧大小" */
            if rd == ArmRegister.Fp || source == 7 {
                this.restoreStackPointer()
                return
            }
            /* add sp, Rm（Rm 必须是低寄存器） */
            if source < 8 {
                this.emitHalf(0x4485 | ((source & 7) << 3))
            }
            return
        }
        if source == ArmRegister.Sp {
            /* add Rd, sp, #0 */
            if destination < 8 {
                this.emitHalf(0xA800 | ((destination & 7) << 8))
            }
            return
        }
        if destination < 16 && source < 16 {
            this.emitHalf(0x4600 | ((destination & 8) << 4) |
                          ((source & 15) << 3) | (destination & 7))
        }
    }

    /* sp = sp + frameSize（函数尾声用；ADD/SUB sp 的立即数只有 7 位，分段加） */
    restoreStackPointer() {
        var remaining = this.frameSize
        while remaining > 508 {
            this.emitHalf(0xB000 | 127)
            remaining -= 508
        }
        if remaining > 0 {
            this.emitHalf(0xB000 | ((remaining / 4) & 0x7F))
        }
    }

    /* ------------------------------------------------------------ 数据运算 */

    /* 二元运算：先保证 rd == rn，再落到 16 位的 3 位寄存器编码 */
    emitLowBinary(rd: int, rn: int, rm: int, base: int) {
        var destination = this.physicalRegister(rd)
        var left = this.physicalRegister(rn)
        var right = this.physicalRegister(rm)
        if destination != left {
            this.movRegister(destination, left)
        }
        if destination < 8 && right < 8 {
            this.emitHalf(base | ((right & 7) << 3) | (destination & 7))
        }
    }

    /* 数据运算（寄存器形式）：覆盖代码生成器实际使用的 add/sub/and/orr/eor/mov/mvn/cmp */
    dataRegister(condition: int, opcode: int, set_flags: bool, rn: int,
                 rd: int, rm: int) {
        if condition != ArmCondition.CondAl {
            /* 没有条件执行：用条件跳转把这条指令包起来 */
            var skip = this.freshLabel("cond")
            this.branch(arm_inverse_condition(condition), skip)
            this.dataRegister(ArmCondition.CondAl, opcode, set_flags, rn, rd, rm)
            this.emitter.bindLabel(skip)
            return
        }
        if opcode == ArmOpcode.OpMov {
            this.movRegister(rd, rm)
            return
        }
        if opcode == ArmOpcode.OpMvn {
            this.complementRegister(rd, rm)
            return
        }
        if opcode == ArmOpcode.OpCmp {
            this.compareRegisters(rn, rm)
            return
        }
        if opcode == ArmOpcode.OpAdd {
            this.addRegisters(rd, rn, rm)
            return
        }
        if opcode == ArmOpcode.OpSub {
            this.subtractRegisters(rd, rn, rm)
            return
        }
        if opcode == ArmOpcode.OpAnd {
            this.emitLowBinary(rd, rn, rm, 0x4000)
            return
        }
        if opcode == ArmOpcode.OpOrr {
            this.emitLowBinary(rd, rn, rm, 0x4300)
            return
        }
        if opcode == ArmOpcode.OpEor {
            this.emitLowBinary(rd, rn, rm, 0x4040)
            return
        }
        if opcode == ArmOpcode.OpRsb {
            this.negateRegister(rd, rn)
        }
    }

    /* 立即数形式：Thumb-1 只有 8 位立即数，编不进去就返回 false 交给调用方 */
    dataImmediate(condition: int, opcode: int, set_flags: bool, rn: int,
                  rd: int, value: int): bool {
        if condition != ArmCondition.CondAl || value < 0 || value > 255 {
            return false
        }
        if opcode == ArmOpcode.OpMov && this.physicalRegister(rd) < 8 {
            this.emitHalf(0x2000 | ((this.physicalRegister(rd) & 7) << 8) | value)
            return true
        }
        if opcode == ArmOpcode.OpCmp {
            this.compareImmediate(rn, value)
            return true
        }
        if opcode == ArmOpcode.OpAdd {
            this.addImmediate(rd, rn, value)
            return true
        }
        if opcode == ArmOpcode.OpSub {
            this.subtractImmediate(rd, rn, value)
            return true
        }
        return false
    }

    /* 条件置值：rd = condition ? value : 0。
     * 没有条件执行，只能写成 "b<inv> 跳过 / movs / 落点"（movs 在分支之后，
     * 因此不会破坏调用方 cmp 设的标志位）。 */
    movImmediateIf(condition: int, rd: int, value: int) {
        if condition == ArmCondition.CondAl {
            this.movImmediate(rd, value)
            return
        }
        var skip = this.freshLabel("set")
        this.branch(arm_inverse_condition(condition), skip)
        this.movImmediate(rd, value)
        this.emitter.bindLabel(skip)
    }

    /* rd = condition ? 1 : 0：两条跳转夹出两个 movs，全程不动标志位顺序 */
    setZeroOne(condition: int, rd: int) {
        if condition == ArmCondition.CondAl {
            this.movUnsigned(rd, 1)
            return
        }
        var zero_label = this.freshLabel("z0")
        var end_label = this.freshLabel("z1")
        this.branch(arm_inverse_condition(condition), zero_label)
        this.movUnsigned(rd, 1)
        this.branch(ArmCondition.CondAl, end_label)
        this.emitter.bindLabel(zero_label)
        this.movUnsigned(rd, 0)
        this.emitter.bindLabel(end_label)
    }

    addImmediate(rd: int, rn: int, value: int) {
        if value < 0 {
            this.subtractImmediate(rd, rn, 0 - value)
            return
        }
        var destination = this.physicalRegister(rd)
        var left = this.physicalRegister(rn)
        if destination != left {
            this.movRegister(destination, left)
        }
        if destination >= 8 {
            return
        }
        var remaining = value
        while remaining > 255 {
            this.emitHalf(0x3000 | ((destination & 7) << 8) | 255)
            remaining -= 255
        }
        if remaining > 0 {
            this.emitHalf(0x3000 | ((destination & 7) << 8) | remaining)
        }
    }

    subtractImmediate(rd: int, rn: int, value: int) {
        if value < 0 {
            this.addImmediate(rd, rn, 0 - value)
            return
        }
        var destination = this.physicalRegister(rd)
        var left = this.physicalRegister(rn)
        if destination == ArmRegister.Sp && left == ArmRegister.Sp {
            /* 开帧：记下帧大小（槽位寻址要用），并按 imm7*4 分段扣减 */
            this.frameSize = value
            var remaining = value
            while remaining > 508 {
                this.emitHalf(0xB080 | 127)
                remaining -= 508
            }
            if remaining > 0 {
                this.emitHalf(0xB080 | ((remaining / 4) & 0x7F))
            }
            return
        }
        if destination != left {
            this.movRegister(destination, left)
        }
        if destination >= 8 {
            return
        }
        var rest = value
        while rest > 255 {
            this.emitHalf(0x3800 | ((destination & 7) << 8) | 255)
            rest -= 255
        }
        if rest > 0 {
            this.emitHalf(0x3800 | ((destination & 7) << 8) | rest)
        }
    }

    /* rsbs Rd, Rn, #0 */
    negateRegister(rd: int, rn: int) {
        var destination = this.physicalRegister(rd)
        var source = this.physicalRegister(rn)
        if destination < 8 && source < 8 {
            this.emitHalf(0x4240 | ((source & 7) << 3) | (destination & 7))
        }
    }

    /* mvns Rd, Rm */
    complementRegister(rd: int, rm: int) {
        var destination = this.physicalRegister(rd)
        var source = this.physicalRegister(rm)
        if destination < 8 && source < 8 {
            this.emitHalf(0x43C0 | ((source & 7) << 3) | (destination & 7))
        }
    }

    addRegisters(rd: int, rn: int, rm: int) {
        this.emitLowAddSub(rd, rn, rm, 0x1800)
    }

    subtractRegisters(rd: int, rn: int, rm: int) {
        this.emitLowAddSub(rd, rn, rm, 0x1A00)
    }

    /* add/sub：优先 "adds rd, rn, rm"（3 位寄存器），否则借 r5/r6 中转 */
    emitLowAddSub(rd: int, rn: int, rm: int, base: int) {
        var destination = this.physicalRegister(rd)
        var left = this.physicalRegister(rn)
        var right = this.physicalRegister(rm)
        if destination < 8 && left < 8 && right < 8 {
            this.emitHalf(base | ((right & 7) << 6) | ((left & 7) << 3) |
                          (destination & 7))
            return
        }
        /* 高寄存器：搬进 r6 再算（r6 只在单条指令内使用） */
        if right >= 8 {
            this.movRegister(6, right)
            right = 6
        }
        if left >= 8 {
            this.movRegister(5, left)
            left = 5
        }
        if destination < 8 && left < 8 && right < 8 {
            this.emitHalf(base | ((right & 7) << 6) | ((left & 7) << 3) |
                          (destination & 7))
            return
        }
        if left < 8 && right < 8 {
            this.emitHalf(base | ((right & 7) << 6) | ((left & 7) << 3) | 6)
            this.movRegister(destination, 6)
        }
    }

    andRegisters(rd: int, rn: int, rm: int) {
        this.emitLowBinary(rd, rn, rm, 0x4000)
    }

    orRegisters(rd: int, rn: int, rm: int) {
        this.emitLowBinary(rd, rn, rm, 0x4300)
    }

    exclusiveOrRegisters(rd: int, rn: int, rm: int) {
        this.emitLowBinary(rd, rn, rm, 0x4040)
    }

    /* muls rd, rm, rd（Thumb-1 的 MUL 只支持 3 位寄存器，且目标即被乘数） */
    multiply(rd: int, rn: int, rm: int) {
        var destination = this.physicalRegister(rd)
        var left = this.physicalRegister(rn)
        var right = this.physicalRegister(rm)
        if destination < 8 && right < 8 {
            if destination != left {
                this.movRegister(destination, left)
            }
            this.emitHalf(0x4340 | ((right & 7) << 3) | (destination & 7))
        }
    }

    /* 寄存器控制移位：lsls/lsrs/asrs rd, rs（rd 同时是被移位寄存器） */
    shiftRegister(rd: int, rm: int, shift_register: int, shift_kind: int) {
        var destination = this.physicalRegister(rd)
        var source = this.physicalRegister(rm)
        var amount = this.physicalRegister(shift_register)
        if destination != source {
            this.movRegister(destination, source)
        }
        if destination >= 8 || amount >= 8 {
            return
        }
        var base = 0x4080
        if shift_kind == ArmShift.ShiftAsr {
            base = 0x4100
        }
        this.emitHalf(base | ((amount & 7) << 3) | (destination & 7))
    }

    /* ------------------------------------------------------------ 比较 */

    compareRegisters(rn: int, rm: int) {
        var left = this.physicalRegister(rn)
        var right = this.physicalRegister(rm)
        if left < 8 && right < 8 {
            this.emitHalf(0x4280 | ((right & 7) << 3) | (left & 7))
            return
        }
        if left < 16 && right < 16 {
            this.emitHalf(0x4500 | ((left & 8) << 4) | ((right & 15) << 3) |
                          (left & 7))
        }
    }

    compareImmediate(rn: int, value: int) {
        var left = this.physicalRegister(rn)
        if left < 8 && value >= 0 && value <= 255 {
            this.emitHalf(0x2800 | ((left & 7) << 8) | (value & 0xFF))
            return
        }
        this.movUnsigned(6, value)
        this.compareRegisters(left, 6)
    }

    /* ------------------------------------------------------------ 访存 */

    /* [sp + offset]：优先 16 位的 sp 相对形式（0..1020，4 字节步长） */
    emitStackLoad(rd: int, offset: int) {
        var destination = this.physicalRegister(rd)
        var target = destination
        if target >= 8 {
            target = 6
        }
        if offset >= 0 && offset <= 1020 && offset % 4 == 0 {
            this.emitHalf(0x9800 | ((target & 7) << 8) | ((offset / 4) & 0xFF))
        } else {
            this.emitStackAddress(offset)
            this.emitHalf(0x6800 | (target & 7))
        }
        if target != destination {
            this.movRegister(destination, target)
        }
    }

    emitStackStore(rd: int, offset: int) {
        var source = this.physicalRegister(rd)
        if source >= 8 {
            this.movRegister(5, source)
            source = 5
        }
        if offset >= 0 && offset <= 1020 && offset % 4 == 0 {
            this.emitHalf(0x9000 | ((source & 7) << 8) | ((offset / 4) & 0xFF))
            return
        }
        this.emitStackAddress(offset)
        this.emitHalf(0x6000 | (source & 7))
    }

    /* r6 = sp + offset（offset 非负，可超过 1020） */
    emitStackAddress(offset: int) {
        var remaining = offset
        if remaining <= 1020 && remaining % 4 == 0 {
            this.emitHalf(0xA800 | (6 << 8) | ((remaining / 4) & 0xFF))
            return
        }
        this.emitHalf(0xA800 | (6 << 8) | 255)
        remaining -= 1020
        while remaining > 255 {
            this.emitHalf(0x3000 | (6 << 8) | 255)
            remaining -= 255
        }
        if remaining > 0 {
            this.emitHalf(0x3000 | (6 << 8) | remaining)
        }
    }

    /* ldr Rd, [Rn, #offset]：帧指针访问换算成 sp 相对，普通基址用 imm5*4 */
    loadWord(rd: int, rn: int, offset: int) {
        var base = this.physicalRegister(rn)
        if base == 7 {
            this.emitStackLoad(rd, this.frameSize + offset)
            return
        }
        if base == ArmRegister.Sp {
            this.emitStackLoad(rd, offset)
            return
        }
        var target = this.physicalRegister(rd)
        var destination = target
        if destination >= 8 {
            destination = 6
        }
        if offset >= 0 && offset <= 124 && base < 8 && offset % 4 == 0 {
            this.emitHalf(0x6800 | (((offset / 4) & 0x1F) << 6) |
                          ((base & 7) << 3) | (destination & 7))
        } else {
            this.emitAddressInScratch(base, offset)
            this.emitHalf(0x6800 | (destination & 7))
        }
        if destination != target {
            this.movRegister(target, destination)
        }
    }

    /* str Rd, [Rn, #offset] */
    storeWord(rd: int, rn: int, offset: int) {
        var base = this.physicalRegister(rn)
        if base == 7 {
            this.emitStackStore(rd, this.frameSize + offset)
            return
        }
        if base == ArmRegister.Sp {
            this.emitStackStore(rd, offset)
            return
        }
        var source = this.physicalRegister(rd)
        if source >= 8 {
            this.movRegister(5, source)
            source = 5
        }
        if offset >= 0 && offset <= 124 && base < 8 && offset % 4 == 0 {
            this.emitHalf(0x6000 | (((offset / 4) & 0x1F) << 6) |
                          ((base & 7) << 3) | (source & 7))
            return
        }
        this.emitAddressInScratch(base, offset)
        this.emitHalf(0x6000 | (source & 7))
    }

    /* r6 = Rn + offset（任意偏移；先搬基址再加/减） */
    emitAddressInScratch(base: int, offset: int) {
        this.movRegister(6, base)
        if offset > 0 {
            var remaining = offset
            while remaining > 255 {
                this.emitHalf(0x3000 | (6 << 8) | 255)
                remaining -= 255
            }
            this.emitHalf(0x3000 | (6 << 8) | remaining)
            return
        }
        if offset < 0 {
            var rest = 0 - offset
            while rest > 255 {
                this.emitHalf(0x3800 | (6 << 8) | 255)
                rest -= 255
            }
            this.emitHalf(0x3800 | (6 << 8) | rest)
        }
    }

    /* push {寄存器集合}：Thumb-1 只能压 r0-r7 与 lr，帧指针映射到 r7 */
    pushRegisters(mask: int) {
        var list = this.thumbLowList(mask)
        var with_lr = 0
        if (mask & 0x4000) != 0 {
            with_lr = 0x100
        }
        this.emitHalf(0xB400 | with_lr | list)
    }

    popRegisters(mask: int) {
        var list = this.thumbLowList(mask)
        var with_pc = 0
        if (mask & 0x8000) != 0 {
            with_pc = 0x100
        }
        this.emitHalf(0xBC00 | with_pc | list)
    }

    /* 寄存器掩码 → Thumb-1 的 8 位低寄存器列表（fp 位映射到 r7） */
    thumbLowList(mask: int): int {
        var list = mask & 0xFF
        if (mask & (1 << ArmRegister.Fp)) != 0 {
            list = list | 0x80
        }
        return list & 0xFF
    }

    /* ------------------------------------------------------------ 分支与调用 */

    /* 条件分支：Thumb-1 的 b<cond> 只有 ±256 字节，统一展开成
     *   b<反条件> 跳过下一条 ; b 目标
     * 即"条件成立时走远跳，不成立时顺序执行"。注意 b<cond> 的 PC 是
     * "本指令 + 4"，而紧随其后的无条件 b 只占 2 字节，所以跳过它用 imm8 = 0
     * （位移 0 正好落到 b 之后的那条指令）。 */
    branch(condition: int, label: string) {
        if condition != ArmCondition.CondAl {
            this.emitHalf(0xD000 | ((arm_inverse_condition(condition) & 15) << 8))
        }
        this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkBranch, label))
        this.emitHalf(0xE000)
    }

    /* bl symbol：32 位 Thumb BL，登记 R_ARM_THM_CALL（与 Thumb-2 一致） */
    branchLink(symbol: string) {
        this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkThumbCall, symbol))
        this.emitWord(0xDFFFF7FF)
    }

    /* 回填：32 位 BL 按 Thumb-2 的 S:J1:J2:imm10:imm11 拼位移；
     * 16 位 b 只有 ±2KB，超范围记一次截断。 */
    patchBranch(position: int, delta: int) {
        var half = this.emitter.buffer.getUint16(position)
        if (half & 0xF800) == 0xF000 || (half & 0xF800) == 0xF800 {
            thumb_patch_branch32(this.emitter.buffer, position, delta)
            return
        }
        var offset = delta + 4
        if (half & 0xF800) == 0xE000 {
            if offset < -2048 || offset > 2046 || offset % 2 != 0 {
                this.truncatedBranches += 1
            }
            this.emitter.buffer.setUint16(position, 0xE000 | ((offset >> 1) & 0x7FF))
            return
        }
        if offset < -256 || offset > 254 || offset % 2 != 0 {
            this.truncatedBranches += 1
        }
        this.emitter.buffer.setUint16(position, (half & 0xFF00) | ((offset >> 1) & 0xFF))
    }

    /* ------------------------------------------------------------ 软件除法 */

    /* 内联有符号除法（ARMv6-M 没有 sdiv，也不链接运行时）：
     * 入口 r0 = 被除数，r1 = 除数；出口 r0 = 商，r2 = 余数。
     * 逐位还原除法，固定 32 轮；r4-r6 由 push/pop 保护，不跨指令保存任何值。 */
    divideViaHelper(rd: int) {
        var negative_dividend = this.freshLabel("dvs")
        var sign_ready = this.freshLabel("dvr")
        var loop = this.freshLabel("dvl")
        var no_subtract = this.freshLabel("dvn")
        var fix_remainder = this.freshLabel("dvr2")
        var finish = this.freshLabel("dvf")
        this.emitHalf(0xB470)                      /* push {r4, r5, r6} */
        this.emitHalf(0x2500)                      /* movs r5, #0 */
        this.emitHalf(0x2800)                      /* cmp r0, #0 */
        this.branch(ArmCondition.CondGe, negative_dividend)
        this.emitHalf(0x4240)                      /* rsbs r0, r0, #0 */
        this.emitHalf(0x2501)                      /* movs r5, #1 */
        this.emitter.bindLabel(negative_dividend)
        this.emitHalf(0x2600)                      /* movs r6, #0 */
        this.emitHalf(0x2900)                      /* cmp r1, #0 */
        this.branch(ArmCondition.CondGe, sign_ready)
        this.emitHalf(0x4249)                      /* rsbs r1, r1, #0 */
        this.emitHalf(0x2601)                      /* movs r6, #1 */
        this.emitter.bindLabel(sign_ready)
        this.emitHalf(0x2200)                      /* movs r2, #0（余数） */
        this.emitHalf(0x2300)                      /* movs r3, #0（商） */
        this.emitHalf(0x2420)                      /* movs r4, #32 */
        this.emitter.bindLabel(loop)
        this.emitHalf(0x0040)                      /* lsls r0, r0, #1 */
        this.emitHalf(0x4152)                      /* adcs r2, r2, r2 */
        this.emitHalf(0x005B)                      /* lsls r3, r3, #1 */
        this.emitHalf(0x428A)                      /* cmp r2, r1 */
        this.branch(0x3, no_subtract)              /* bcc：余数还不够减 */
        this.emitHalf(0x1A52)                      /* subs r2, r2, r1 */
        this.emitHalf(0x1C5B)                      /* adds r3, r3, #1 */
        this.emitter.bindLabel(no_subtract)
        this.emitHalf(0x3C01)                      /* subs r4, r4, #1 */
        this.branch(ArmCondition.CondNe, loop)
        this.emitHalf(0x4618)                      /* mov r0, r3 */
        this.emitHalf(0x2D00)                      /* cmp r5, #0 */
        this.branch(ArmCondition.CondEq, fix_remainder)
        this.emitHalf(0x4252)                      /* rsbs r2, r2, #0 */
        this.emitter.bindLabel(fix_remainder)
        this.emitHalf(0x42B5)                      /* cmp r5, r6 */
        this.branch(ArmCondition.CondEq, finish)
        this.emitHalf(0x4240)                      /* rsbs r0, r0, #0 */
        this.emitter.bindLabel(finish)
        this.emitHalf(0xBC70)                      /* pop {r4, r5, r6} */
        if this.physicalRegister(rd) != ArmRegister.R0 {
            this.movRegister(rd, ArmRegister.R0)
        }
    }
}

/* 条件码取反（eq↔ne、cs↔cc、mi↔pl、vs↔vc、hi↔ls、ge↔lt、gt↔le）：
 * 这 7 对条件码的编码恰好是"最低位异或 1"。 */
export function arm_inverse_condition(condition: int): int {
    return condition ^ 1
}

/* 回填 32 位 Thumb 分支（BL / B.W）：位移按 S:J1:J2:imm10:imm11 分散存放，
 * J1/J2 取反。delta 按 A32 约定传（目标 - 本指令 - 8），Thumb 的 PC 是
 * 本指令 + 4，所以真实位移要补 4。与 Thumb2Encoder.patchBranch 的同名逻辑一致。 */
export function thumb_patch_branch32(buffer: Buffer, position: int, delta: int) {
    var offset = delta + 4
    var word = buffer.getUint32(position)
    var first = word & 0xFFFF
    var second = (word >> 16) & 0xFFFF
    var sign = (offset >> 24) & 1
    var i1 = (offset >> 23) & 1
    var i2 = (offset >> 22) & 1
    var j1 = ((i1 ^ sign) ^ 1) & 1
    var j2 = ((i2 ^ sign) ^ 1) & 1
    var imm11 = (offset >> 1) & 0x7FF
    if (second & 0xF800) == 0x8000 {
        first = (first & 0xFBC0) | (((offset >> 20) & 1) << 10) |
                ((offset >> 12) & 0x3F)
        second = 0x8000 | (((offset >> 19) & 1) << 11) |
                 (((offset >> 18) & 1) << 13) | imm11
        buffer.setUint32(position, first | (second << 16))
        return
    }
    first = (first & 0xF800) | (sign << 10) | ((offset >> 12) & 0x3FF)
    second = (second & 0xD000) | (j1 << 13) | (j2 << 11) | imm11
    buffer.setUint32(position, first | (second << 16))
}
