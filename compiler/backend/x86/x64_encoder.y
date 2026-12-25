// ============================================================================
// compiler / backend —— x86-64 指令编码器
//
// 只覆盖编译器目前需要的指令（后续按需扩展）：
//   mov / lea / add / sub / imul / idiv / cqo / cmp / test / setcc / jcc / jmp
//   call（直接与经 IAT 间接）/ push / pop / leave / ret / neg / not / and / or / xor / shl / sar
//
// 约定：
//   * 寄存器编号用 x86 编码编号（0=rax,1=rcx,2=rdx,6=rsi,7=rdi,8=r8...）；
//   * 所有栈槽访存统一用 [rbp + disp32]（编码简单、不受 disp8 范围影响）；
//   * 调用/跳转/取数据地址都发 rel32，并登记重定位。
//
// 说明：第一版 codegen 把所有虚拟寄存器放在栈槽里，因此这里的访存形式占主导；
// 引入寄存器分配后只需增加"寄存器→寄存器"形式的调用点，编码器接口不变。
// ============================================================================


/* x86 条件码 */


/* 编译期常量集中到 enum：旧编译器会把顶层 const 的初始化展开进同一个
 * 全局初始化函数且不回收临时槽，数量过多会触发 254 上限；
 * enum 成员是编译期常量，不占运行时全局。 */
import "backend" { ByteEmitter, FixupKind }

export var REG_RAX: int
export var REG_RCX: int
export var REG_RDX: int
export var REG_RBX: int
export var REG_RSP: int
export var REG_RBP: int
export var REG_RSI: int
export var REG_RDI: int
export var REG_R8: int
export var REG_R9: int
export var REG_R10: int
export var REG_R11: int
export var REG_R12: int
export var REG_R13: int
export var REG_R14: int
export var REG_R15: int
export var CC_E: int
export var CC_NE: int
export var CC_L: int
export var CC_GE: int
export var CC_LE: int
export var CC_G: int
export var CC_B: int
export var CC_AE: int

function init() {
    REG_RAX = 0
    REG_RCX = 1
    REG_RDX = 2
    REG_RBX = 3
    REG_RSP = 4
    REG_RBP = 5
    REG_RSI = 6
    REG_RDI = 7
    REG_R8 = 8
    REG_R9 = 9
    REG_R10 = 10
    REG_R11 = 11
    REG_R12 = 12
    REG_R13 = 13
    REG_R14 = 14
    REG_R15 = 15
    CC_E = 0x4
    CC_NE = 0x5
    CC_L = 0xC
    CC_GE = 0xD
    CC_LE = 0xE
    CC_G = 0xF
    CC_B = 0x2
    CC_AE = 0x3
}

export class X64Encoder {
    var emitter: ByteEmitter

    init(emitter: ByteEmitter) {
        this.emitter = emitter
    }

    emitByte(value: int) {
        this.emitter.emitByte(value)
    }

    /* REX 前缀：W=1 时是 64 位操作数；reg/rm 的高位扩展位 */
    emitRex(w: int, reg: int, rm: int) {
        var rex = 0x40
        if w == 1 {
            rex = rex | 8
        }
        if reg >= 8 {
            rex = rex | 4
        }
        if rm >= 8 {
            rex = rex | 1
        }
        this.emitByte(rex)
    }

    emitModRm(mod: int, reg: int, rm: int) {
        this.emitByte(((mod & 3) << 6) | ((reg & 7) << 3) | (rm & 7))
    }

    /* ---------------------------------------------------------------- 基本传送 */

    /* mov reg, imm64（10 字节，简单可靠；后续可按值域缩成 imm32） */
    movRegImm(reg: int, value: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xB8 + (reg & 7))
        this.emitter.emitInt64(value)
    }

    movRegReg(dst: int, src: int) {
        this.emitRex(1, src, dst)
        this.emitByte(0x89)
        this.emitModRm(3, src, dst)
    }

    /* mov reg, [rbp + disp] */
    loadRegFromStack(reg: int, disp: int) {
        this.emitRex(1, reg, REG_RBP)
        this.emitByte(0x8B)
        this.emitModRm(2, reg, REG_RBP)
        this.emitter.emitInt32(disp)
    }

    /* mov [rbp + disp], reg */
    storeRegToStack(disp: int, reg: int) {
        this.emitRex(1, reg, REG_RBP)
        this.emitByte(0x89)
        this.emitModRm(2, reg, REG_RBP)
        this.emitter.emitInt32(disp)
    }

    /* lea reg, [rip + rel32]：取数据标签地址 */
    leaRip(reg: int, name: string) {
        this.emitRex(1, reg, 0)
        this.emitByte(0x8D)
        this.emitModRm(0, reg, 5)
        this.emitter.addFixup(FixupKind.FkData, name)
    }

    /* mov reg, [base + disp32]（对象字段读取） */
    loadRegFromRegDisp(dst_reg: int, base_reg: int, disp: int) {
        this.emitRex(1, dst_reg, base_reg)
        this.emitByte(0x8B)
        this.emitModRm(2, dst_reg, base_reg)
        if (base_reg & 7) == 4 {
            /* rsp/r12 作为基址时必须跟一个 SIB 字节 */
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* mov [base + disp32], reg（对象字段写入） */
    storeRegToRegDisp(base_reg: int, src_reg: int, disp: int) {
        this.emitRex(1, src_reg, base_reg)
        this.emitByte(0x89)
        this.emitModRm(2, src_reg, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* mov reg, [rip + symbol]：读全局变量（.data 节） */
    loadRegRipData(reg: int, symbol: string) {
        this.emitRex(1, reg, 0)
        this.emitByte(0x8B)
        this.emitModRm(0, reg, 5)
        this.emitter.addFixup(FixupKind.FkGlobal, symbol)
    }

    /* mov [rip + symbol], reg：写全局变量 */
    storeRegRipData(symbol: string, reg: int) {
        this.emitRex(1, reg, 0)
        this.emitByte(0x89)
        this.emitModRm(0, reg, 5)
        this.emitter.addFixup(FixupKind.FkGlobal, symbol)
    }

    /* lea reg, [rbp + disp]：取局部栈槽地址 */
    leaStack(reg: int, disp: int) {
        this.emitRex(1, reg, REG_RBP)
        this.emitByte(0x8D)
        this.emitModRm(2, reg, REG_RBP)
        this.emitter.emitInt32(disp)
    }

    /* lea reg, [rip + symbol]：取全局变量地址 */
    leaRipData(reg: int, symbol: string) {
        this.emitRex(1, reg, 0)
        this.emitByte(0x8D)
        this.emitModRm(0, reg, 5)
        this.emitter.addFixup(FixupKind.FkGlobal, symbol)
    }

    /* lea reg, [rip + 函数符号]：取函数地址（闭包对象的 [0] 槽） */
    leaRipFunction(reg: int, symbol: string) {
        this.emitRex(1, reg, 0)
        this.emitByte(0x8D)
        this.emitModRm(0, reg, 5)
        this.emitter.addFixup(FixupKind.FkFunction, symbol)
    }

    /* ---------------------------------------------------------------- 浮点（SSE） */

    /* movsd xmm, [rbp+disp] */
    loadXmmFromStack(xmm: int, disp: int) {
        this.emitByte(0xF2)
        this.emitRex(0, xmm, 0)
        this.emitByte(0x0F)
        this.emitByte(0x10)
        this.emitModRm(2, xmm, REG_RBP)
        this.emitter.emitInt32(disp)
    }

    /* movsd [rbp+disp], xmm */
    storeXmmToStack(disp: int, xmm: int) {
        this.emitByte(0xF2)
        this.emitRex(0, xmm, 0)
        this.emitByte(0x0F)
        this.emitByte(0x11)
        this.emitModRm(2, xmm, REG_RBP)
        this.emitter.emitInt32(disp)
    }

    /* addsd/subsd/mulsd/divsd dst, src（opcode：58/5C/59/5E） */
    sseArith(opcode: int, dst: int, src: int) {
        this.emitByte(0xF2)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(opcode)
        this.emitModRm(3, dst, src)
    }

    /* sqrtsd dst, src：标量双精度开方（F2 0F 51 /r） */
    sqrtScalar(dst: int, src: int) {
        this.emitByte(0xF2)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x51)
        this.emitModRm(3, dst, src)
    }

    /* ucomisd dst, src：设置 CF/ZF/PF（用无符号条件码读取结果） */
    ucomisd(dst: int, src: int) {
        this.emitByte(0x66)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x2E)
        this.emitModRm(3, dst, src)
    }

    /* andpd dst, src：按位与（清符号位即 fabs，66 0F 54 /r） */
    andpd(dst: int, src: int) {
        this.emitByte(0x66)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x54)
        this.emitModRm(3, dst, src)
    }

    /* roundsd dst, src, mode：SSE4.1 舍入（66 0F 3A 0B /r ib）
     * mode：0=就近取偶 1=向下取整(floor) 2=向上取整(ceil) 3=截断 */
    roundsdScalar(dst: int, src: int, mode: int) {
        this.emitByte(0x66)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x3A)
        this.emitByte(0x0B)
        this.emitModRm(3, dst, src)
        this.emitByte(mode)
    }

    /* minsd / maxsd dst, src（F2 0F 5D / 5F /r） */
    minScalar(dst: int, src: int) {
        this.emitByte(0xF2)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x5D)
        this.emitModRm(3, dst, src)
    }

    maxScalar(dst: int, src: int) {
        this.emitByte(0xF2)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x5F)
        this.emitModRm(3, dst, src)
    }

    /* movq xmm, reg64：把通用寄存器的位模式搬进 xmm（66 REX.W 0F 6E /r） */
    movqXmmReg(xmm: int, reg: int) {
        this.emitByte(0x66)
        this.emitRex(1, xmm, reg)
        this.emitByte(0x0F)
        this.emitByte(0x6E)
        this.emitModRm(3, xmm, reg)
    }

    /* movq reg64, xmm：把 xmm 的位模式搬进通用寄存器（66 REX.W 0F 7E /r） */
    movqRegXmm(reg: int, xmm: int) {
        this.emitByte(0x66)
        this.emitRex(1, xmm, reg)
        this.emitByte(0x0F)
        this.emitByte(0x7E)
        this.emitModRm(3, xmm, reg)
    }

    /* movapd dst, src：xmm 之间的 128 位复制（66 0F 28 /r） */
    movapdXmm(dst: int, src: int) {
        this.emitByte(0x66)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x28)
        this.emitModRm(3, dst, src)
    }

    /* cvtsi2sd xmm, reg64：整数 → 双精度 */
    intToFloat(xmm: int, reg: int) {
        this.emitByte(0xF2)
        this.emitRex(1, xmm, reg)
        this.emitByte(0x0F)
        this.emitByte(0x2A)
        this.emitModRm(3, xmm, reg)
    }

    /* cvttsd2si reg64, xmm：双精度 → 整数（截断） */
    floatToInt(reg: int, xmm: int) {
        this.emitByte(0xF2)
        this.emitRex(1, reg, xmm)
        this.emitByte(0x0F)
        this.emitByte(0x2C)
        this.emitModRm(3, reg, xmm)
    }

    /* movss xmm, [base+disp32]：读 32 位浮点字段 */
    loadFloat32FromRegDisp(xmm: int, base_reg: int, disp: int) {
        this.emitByte(0xF3)
        this.emitRex(0, xmm, base_reg)
        this.emitByte(0x0F)
        this.emitByte(0x10)
        this.emitModRm(2, xmm, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* movss [base+disp32], xmm：写 32 位浮点字段 */
    storeFloat32ToRegDisp(base_reg: int, xmm: int, disp: int) {
        this.emitByte(0xF3)
        this.emitRex(0, xmm, base_reg)
        this.emitByte(0x0F)
        this.emitByte(0x11)
        this.emitModRm(2, xmm, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* cvtss2sd dst, src：单精度 → 双精度 */
    convertFloat32ToFloat64(dst: int, src: int) {
        this.emitByte(0xF3)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x5A)
        this.emitModRm(3, dst, src)
    }

    /* cvtsd2ss dst, src：双精度 → 单精度 */
    convertFloat64ToFloat32(dst: int, src: int) {
        this.emitByte(0xF2)
        this.emitRex(0, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0x5A)
        this.emitModRm(3, dst, src)
    }

    /* mov qword [reg + disp32], imm32：写对象字段常量（对象头 kind/len/cap） */
    storeImmToRegDisp(reg: int, disp: int, value: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xC7)
        this.emitModRm(2, 0, reg)
        if (reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
        this.emitter.emitInt32(value)
    }

    /* lea dst, [base + disp32]：取对象内字段地址（如 data = obj + 56） */
    leaRegDisp(dst_reg: int, base_reg: int, disp: int) {
        this.emitRex(1, dst_reg, base_reg)
        this.emitByte(0x8D)
        this.emitModRm(2, dst_reg, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* shl reg, imm8 */
    shlRegImm(reg: int, amount: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xC1)
        this.emitModRm(3, 4, reg)
        this.emitByte(amount)
    }

    /* shr reg, imm8（逻辑右移，C1 /5） */
    shrRegImm(reg: int, amount: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xC1)
        this.emitModRm(3, 5, reg)
        this.emitByte(amount)
    }

    /* sar reg, imm8（算术右移，C1 /7） */
    sarRegImm(reg: int, amount: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xC1)
        this.emitModRm(3, 7, reg)
        this.emitByte(amount)
    }

    /* test reg, reg（置 ZF） */
    testReg(reg: int) {
        this.emitRex(1, reg, reg)
        this.emitByte(0x85)
        this.emitModRm(3, reg, reg)
    }

    /* add reg, imm32 */
    addRegImm(reg: int, value: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0x81)
        this.emitModRm(3, 0, reg)
        this.emitter.emitInt32(value)
    }

    /* sub reg, imm32（48 81 /5 id）：为出栈实参腾出空间 / 释放空间 */
    subRegImm(reg: int, value: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0x81)
        this.emitModRm(3, 5, reg)
        this.emitter.emitInt32(value)
    }

    /* and reg, imm32 */
    andRegImm(reg: int, value: int) {        this.emitRex(1, 0, reg)
        this.emitByte(0x81)
        this.emitModRm(3, 4, reg)
        this.emitter.emitInt32(value)
    }

    /* movzx reg32, byte [base + disp32]（0F B6 /r）：按字节读内存 */
    loadByteFromRegDisp(dst_reg: int, base_reg: int, disp: int) {
        this.emitRex(0, dst_reg, base_reg)
        this.emitByte(0x0F)
        this.emitByte(0xB6)
        this.emitModRm(2, dst_reg, base_reg)
        if (base_reg & 7) == 4 {
            /* rsp/r12 作为基址时必须跟一个 SIB 字节 */
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* mov byte [base + disp32], reg8（88 /r）：逐字节写内存（字符串变换用） */
    storeByteToRegDisp(base_reg: int, src_reg: int, disp: int) {
        this.emitRex(0, src_reg, base_reg)
        this.emitByte(0x88)
        this.emitModRm(2, src_reg, base_reg)
        if (base_reg & 7) == 4 {
            /* rsp/r12 作为基址时必须跟一个 SIB 字节 */
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* movzx reg, word [base + disp32]（0F B7 /r）：按 2 字节读内存 */
    loadWordFromRegDisp(dst_reg: int, base_reg: int, disp: int) {
        this.emitRex(0, dst_reg, base_reg)
        this.emitByte(0x0F)
        this.emitByte(0xB7)
        this.emitModRm(2, dst_reg, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* mov reg32, dword [base + disp32]（8B /r）：按 4 字节读内存（零扩展到 64 位） */
    loadDwordFromRegDisp(dst_reg: int, base_reg: int, disp: int) {
        this.emitRex(0, dst_reg, base_reg)
        this.emitByte(0x8B)
        this.emitModRm(2, dst_reg, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* mov word [base + disp32], reg16（66 89 /r）：按 2 字节写内存 */
    storeWordToRegDisp(base_reg: int, src_reg: int, disp: int) {
        this.emitByte(0x66)
        this.emitRex(0, src_reg, base_reg)
        this.emitByte(0x89)
        this.emitModRm(2, src_reg, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* mov dword [base + disp32], reg32（89 /r）：按 4 字节写内存 */
    storeDwordToRegDisp(base_reg: int, src_reg: int, disp: int) {
        this.emitRex(0, src_reg, base_reg)
        this.emitByte(0x89)
        this.emitModRm(2, src_reg, base_reg)
        if (base_reg & 7) == 4 {
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* ---------------------------------------------------------------- 算术 */

    addRegReg(dst: int, src: int) {
        this.emitRex(1, src, dst)
        this.emitByte(0x01)
        this.emitModRm(3, src, dst)
    }

    subRegReg(dst: int, src: int) {
        this.emitRex(1, src, dst)
        this.emitByte(0x29)
        this.emitModRm(3, src, dst)
    }

    imulRegReg(dst: int, src: int) {
        this.emitRex(1, dst, src)
        this.emitByte(0x0F)
        this.emitByte(0xAF)
        this.emitModRm(3, dst, src)
    }

    /* 除法：被除数在 rax，除数在 reg；cqo 后 idiv */
    divReg(reg: int, is_mod: bool) {
        this.emitRex(1, 0, 0)
        this.emitByte(0x99)                 /* cqo */
        this.emitRex(1, 0, reg)
        this.emitByte(0xF7)
        /* /7 = idiv（有符号）：商在 RAX、余数在 RDX。求模也必须用 idiv，
         * 用 /6 的无符号 div 会让负数（cqo 之后的 RDX）触发 #DE。 */
        this.emitModRm(3, 7, reg)
    }

    negReg(reg: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xF7)
        this.emitModRm(3, 3, reg)
    }

    notReg(reg: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xF7)
        this.emitModRm(3, 2, reg)
    }

    andRegReg(dst: int, src: int) {
        this.emitRex(1, src, dst)
        this.emitByte(0x21)
        this.emitModRm(3, src, dst)
    }

    orRegReg(dst: int, src: int) {
        this.emitRex(1, src, dst)
        this.emitByte(0x09)
        this.emitModRm(3, src, dst)
    }

    xorRegReg(dst: int, src: int) {
        this.emitRex(1, src, dst)
        this.emitByte(0x31)
        this.emitModRm(3, src, dst)
    }

    /* 移位：计数必须在 cl；这里固定用 cl */
    shlRegCl(reg: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xD3)
        this.emitModRm(3, 4, reg)
    }

    sarRegCl(reg: int) {
        this.emitRex(1, 0, reg)
        this.emitByte(0xD3)
        this.emitModRm(3, 7, reg)
    }

    /* ---------------------------------------------------------------- 比较与分支 */

    cmpRegReg(left: int, right: int) {
        /* 计算 left - right 并设置标志 */
        this.emitRex(1, right, left)
        this.emitByte(0x39)
        this.emitModRm(3, right, left)
    }

    testRegReg(reg: int) {
        this.emitRex(1, reg, reg)
        this.emitByte(0x85)
        this.emitModRm(3, reg, reg)
    }

    /* setcc reg8（用 64 位寄存器名的低 8 位；调用方随后需 movzx 清高位） */
    setcc(condition: int, reg: int) {
        this.emitRex(0, 0, reg)
        this.emitByte(0x0F)
        this.emitByte(0x90 + condition)
        this.emitModRm(3, 0, reg)
    }

    /* movzx reg64, reg8 */
    movzxReg8(reg: int) {
        this.emitRex(1, reg, reg)
        this.emitByte(0x0F)
        this.emitByte(0xB6)
        this.emitModRm(3, reg, reg)
    }

    jcc(condition: int, label: string) {
        this.emitByte(0x0F)
        this.emitByte(0x80 + condition)
        this.emitter.addFixup(FixupKind.FkLabel, label)
    }

    jmp(label: string) {
        this.emitByte(0xE9)
        this.emitter.addFixup(FixupKind.FkLabel, label)
    }

    /* ---------------------------------------------------------------- 调用与栈 */

    callSymbol(symbol: string) {
        this.emitByte(0xE8)
        this.emitter.addFixup(FixupKind.FkFunction, symbol)
    }

    /* call [rip + rel32]：rel32 指向 .idata 里的 IAT 槽 */
    callImport(import_name: string) {
        this.emitByte(0xFF)
        this.emitModRm(0, 2, 5)
        this.emitter.addFixup(FixupKind.FkImport, import_name)
    }

    callReg(reg: int) {
        this.emitRex(0, 0, reg)
        this.emitByte(0xFF)
        this.emitModRm(3, 2, reg)
    }

    pushReg(reg: int) {
        if reg >= 8 {
            this.emitByte(0x41)
        }
        this.emitByte(0x50 + (reg & 7))
    }

    popReg(reg: int) {
        if reg >= 8 {
            this.emitByte(0x41)
        }
        this.emitByte(0x58 + (reg & 7))
    }

    leave() {
        this.emitByte(0xC9)
    }

    ret() {
        this.emitByte(0xC3)
    }

    /* 函数序言：push rbp; mov rbp,rsp; 保存被调者寄存器; sub rsp,frame
     * 保存 7 个被调者保存寄存器（供寄存器分配使用），它们跨调用稳定。 */
    prologue(frame_size: int) {
        this.pushReg(REG_RBP)
        this.movRegReg(REG_RBP, REG_RSP)
        this.pushReg(REG_RBX)
        this.pushReg(REG_RSI)
        this.pushReg(REG_RDI)
        this.pushReg(REG_R12)
        this.pushReg(REG_R13)
        this.pushReg(REG_R14)
        this.pushReg(REG_R15)
        if frame_size > 0 {
            this.emitRex(1, 0, REG_RSP)
            this.emitByte(0x81)
            this.emitModRm(3, 5, REG_RSP)
            this.emitter.emitInt32(frame_size)
        }
    }

    /* rep stosb：把 AL 重复写 RCX 次到 [RDI]（调用前自行设置 AL=0 / RDI / RCX） */
    repStosByte() {
        this.emitByte(0xF3)
        this.emitByte(0xAA)
    }

    /* rep movsb：[RSI] → [RDI]，共 RCX 字节 */
    repMovsByte() {
        this.emitByte(0xF3)
        this.emitByte(0xA4)
    }

    epilogue(frame_size: int) {
        if frame_size > 0 {
            /* add rsp, frame_size */
            this.emitRex(1, 0, REG_RSP)
            this.emitByte(0x81)
            this.emitModRm(3, 0, REG_RSP)
            this.emitter.emitInt32(frame_size)
        }
        this.popReg(REG_R15)
        this.popReg(REG_R14)
        this.popReg(REG_R13)
        this.popReg(REG_R12)
        this.popReg(REG_RDI)
        this.popReg(REG_RSI)
        this.popReg(REG_RBX)
        this.popReg(REG_RBP)
        this.ret()
    }
}
