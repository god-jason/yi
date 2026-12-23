// ============================================================================
// compiler / backend —— x86（i386，32 位）指令编码器
//
// 只覆盖 X86CodeGenerator 需要的指令子集（与 x64_encoder.y 一一对应）：
//   mov / lea / add / sub / imul / idiv / cdq / cmp / test / setcc / jcc / jmp
//   call（直接 rel32）/ push / pop / leave / ret / neg / not / and / or / xor
//   shl / sar / sub esp,imm / add esp,imm
//
// 与 x86-64 版本的差别：
//   * 没有 REX 前缀，只有 8 个 32 位通用寄存器；
//   * 栈槽访存统一编码成 [ebp + disp32]，不压缩 disp8（编码简单，不必关心位移范围）；
//   * call 发 rel32 并登记 FkFunction 重定位，外部符号在 COFF 里就是"未定义符号"，
//     不需要像 PE32+ 那样经 IAT 间接调用；
//   * 取数据地址用 `mov r32, imm32`（DIR32 绝对地址重定位），而不是 RIP 相对 lea。
//
// 约定：寄存器编号直接用 x86 编码的 reg/rm 字段值（0=eax … 7=edi）。
// ============================================================================

/* 32 位通用寄存器编号 */

/* x86 条件码（jcc/setcc 的低 4 位；32 位与 64 位一致，但这里独立命名，
 * 避免与 x64_encoder.y 的 CC_* 常量混淆） */


/* 编译期常量集中到 enum：旧编译器会把顶层 const 的初始化展开进同一个
 * 全局初始化函数且不回收临时槽，数量过多会触发 254 上限；
 * enum 成员是编译期常量，不占运行时全局。 */
var REG_EAX: int
var REG_ECX: int
var REG_EDX: int
var REG_EBX: int
var REG_ESP: int
var REG_EBP: int
var REG_ESI: int
var REG_EDI: int
var X86_CC_E: int
var X86_CC_NE: int
var X86_CC_L: int
var X86_CC_GE: int
var X86_CC_LE: int
var X86_CC_G: int

function init(): void {
    REG_EAX = 0
    REG_ECX = 1
    REG_EDX = 2
    REG_EBX = 3
    REG_ESP = 4
    REG_EBP = 5
    REG_ESI = 6
    REG_EDI = 7
    X86_CC_E = 0x4
    X86_CC_NE = 0x5
    X86_CC_L = 0xC
    X86_CC_GE = 0xD
    X86_CC_LE = 0xE
    X86_CC_G = 0xF
}

class X86Encoder {
    var emitter: ByteEmitter

    init(emitter: ByteEmitter) {
        this.emitter = emitter
    }

    emitByte(value: int): void {
        this.emitter.emitByte(value)
    }

    /* ModRM 字节（mod/reg/rm 各 2/3/3 位） */
    emitModRm(mod: int, reg: int, rm: int): void {
        this.emitByte(((mod & 3) << 6) | ((reg & 7) << 3) | (rm & 7))
    }

    /* [base + disp32] 操作数：mod=10；esp 作基址时必须补一个 SIB 字节 */
    emitMemDisp(reg: int, base: int, disp: int): void {
        this.emitModRm(2, reg, base)
        if (base & 7) == 4 {
            /* SIB：scale=0, index=100(无), base=100(esp) */
            this.emitByte(0x24)
        }
        this.emitter.emitInt32(disp)
    }

    /* ---------------------------------------------------------------- 传送 */

    /* mov r32, imm32 */
    movRegImm(reg: int, value: int): void {
        this.emitByte(0xB8 + (reg & 7))
        this.emitter.emitInt32(value)
    }

    /* mov r32, offset 符号：立即数是绝对地址，登记 DIR32 重定位 */
    movRegSymbol(reg: int, name: string): void {
        this.movRegSymbolKind(reg, name, FixupKind.FkData)
    }

    /* mov r32, offset 符号（重定位种类由调用方指定）：
     *   FkGlobal   → 全局变量（.data）
     *   FkFunction → 函数地址
     *   FkExternal → 外部符号（交给链接器） */
    movRegSymbolKind(reg: int, name: string, kind: int): void {
        this.emitByte(0xB8 + (reg & 7))
        this.emitter.addFixup(kind, name)
    }

    movRegReg(dst: int, src: int): void {
        this.emitByte(0x89)
        this.emitModRm(3, src, dst)
    }

    /* mov reg, [ebp + disp32]（栈槽读取） */
    loadRegFromStack(reg: int, disp: int): void {
        this.emitByte(0x8B)
        this.emitModRm(2, reg, REG_EBP)
        this.emitter.emitInt32(disp)
    }

    /* mov [ebp + disp32], reg（栈槽写入） */
    storeRegToStack(disp: int, reg: int): void {
        this.emitByte(0x89)
        this.emitModRm(2, reg, REG_EBP)
        this.emitter.emitInt32(disp)
    }

    /* lea reg, [ebp + disp32]（取栈槽地址） */
    leaRegFromStack(reg: int, disp: int): void {
        this.emitByte(0x8D)
        this.emitModRm(2, reg, REG_EBP)
        this.emitter.emitInt32(disp)
    }

    /* mov reg, [base + disp32]（对象字段读取） */
    loadRegFromRegDisp(dst_reg: int, base_reg: int, disp: int): void {
        this.emitByte(0x8B)
        this.emitMemDisp(dst_reg, base_reg, disp)
    }

    /* mov [base + disp32], reg（对象字段写入） */
    storeRegToRegDisp(base_reg: int, src_reg: int, disp: int): void {
        this.emitByte(0x89)
        this.emitMemDisp(src_reg, base_reg, disp)
    }

    /* movzx r32, byte [base + disp32]（0F B6 /r）：按字节读内存 */
    loadByteFromRegDisp(dst_reg: int, base_reg: int, disp: int): void {
        this.emitByte(0x0F)
        this.emitByte(0xB6)
        this.emitMemDisp(dst_reg, base_reg, disp)
    }

    /* mov byte [base + disp32], r8（88 /r）：逐字节写内存 */
    storeByteToRegDisp(base_reg: int, src_reg: int, disp: int): void {
        this.emitByte(0x88)
        this.emitMemDisp(src_reg, base_reg, disp)
    }

    /* mov dword [base + disp32], imm32（C7 /0 id）：字段写立即数 */
    storeImmToRegDisp(base_reg: int, disp: int, value: int): void {
        this.emitByte(0xC7)
        this.emitMemDisp(0, base_reg, disp)
        this.emitter.emitInt32(value)
    }

    /* ---------------------------------------------------------------- 算术 */

    addRegReg(dst: int, src: int): void {
        this.emitByte(0x01)
        this.emitModRm(3, src, dst)
    }

    subRegReg(dst: int, src: int): void {
        this.emitByte(0x29)
        this.emitModRm(3, src, dst)
    }

    /* dst = dst * src（0F AF /r 的双操作数 imul） */
    imulRegReg(dst: int, src: int): void {
        this.emitByte(0x0F)
        this.emitByte(0xAF)
        this.emitModRm(3, dst, src)
    }

    /* idiv reg：调用方负责把被除数放进 eax；商在 eax、余数在 edx */
    idivReg(reg: int): void {
        this.emitByte(0x99)                  /* cdq：把 eax 符号扩展到 edx:eax */
        this.emitByte(0xF7)
        this.emitModRm(3, 7, reg)            /* /7 = idiv */
    }

    negReg(reg: int): void {
        this.emitByte(0xF7)
        this.emitModRm(3, 3, reg)            /* /3 = neg */
    }

    notReg(reg: int): void {
        this.emitByte(0xF7)
        this.emitModRm(3, 2, reg)            /* /2 = not */
    }

    andRegReg(dst: int, src: int): void {
        this.emitByte(0x21)
        this.emitModRm(3, src, dst)
    }

    orRegReg(dst: int, src: int): void {
        this.emitByte(0x09)
        this.emitModRm(3, src, dst)
    }

    xorRegReg(dst: int, src: int): void {
        this.emitByte(0x31)
        this.emitModRm(3, src, dst)
    }

    /* 移位：计数固定用 cl（D3 /4 与 D3 /7） */
    shlRegCl(reg: int): void {
        this.emitByte(0xD3)
        this.emitModRm(3, 4, reg)
    }

    sarRegCl(reg: int): void {
        this.emitByte(0xD3)
        this.emitModRm(3, 7, reg)
    }

    /* shl reg, imm8（C1 /4 ib）：数组下标按元素宽度放大时用 */
    shlRegImm(reg: int, amount: int): void {
        this.emitByte(0xC1)
        this.emitModRm(3, 4, reg)
        this.emitByte(amount & 31)
    }

    /* ---------------------------------------------------------------- 比较与分支 */

    /* 计算 left - right 并设置标志（39 /r 是 r/m32, r32 形式） */
    cmpRegReg(left: int, right: int): void {
        this.emitByte(0x39)
        this.emitModRm(3, right, left)
    }

    testRegReg(reg: int): void {
        this.emitByte(0x85)
        this.emitModRm(3, reg, reg)
    }

    /* setcc r8：只对 al..bl 有意义；调用方随后用 movzxReg8 清掉高位 */
    setcc(condition: int, reg: int): void {
        this.emitByte(0x0F)
        this.emitByte(0x90 + condition)
        this.emitModRm(3, 0, reg)
    }

    /* movzx r32, r8（0F B6 /r，源和目的用同一个寄存器号） */
    movzxReg8(reg: int): void {
        this.emitByte(0x0F)
        this.emitByte(0xB6)
        this.emitModRm(3, reg, reg)
    }

    jcc(condition: int, label: string): void {
        this.emitByte(0x0F)
        this.emitByte(0x80 + condition)
        this.emitter.addFixup(FixupKind.FkLabel, label)
    }

    jmp(label: string): void {
        this.emitByte(0xE9)
        this.emitter.addFixup(FixupKind.FkLabel, label)
    }

    /* ---------------------------------------------------------------- 调用与栈 */

    /* call rel32：目标符号在 COFF 里是重定位项（外部函数即未定义符号） */
    callSymbol(symbol: string): void {
        this.emitByte(0xE8)
        this.emitter.addFixup(FixupKind.FkFunction, symbol)
    }

    /* call r32（间接调用，MoCallIndirect 用） */
    callReg(reg: int): void {
        this.emitByte(0xFF)
        this.emitModRm(3, 2, reg)
    }

    pushReg(reg: int): void {
        this.emitByte(0x50 + (reg & 7))
    }

    popReg(reg: int): void {
        this.emitByte(0x58 + (reg & 7))
    }

    /* push imm32（cdecl 传立即数实参，如 calloc(1, size)） */
    pushImm(value: int): void {
        this.emitByte(0x68)
        this.emitter.emitInt32(value)
    }

    /* sub esp, imm32（81 /5） */
    subEspImm(value: int): void {
        this.emitByte(0x81)
        this.emitModRm(3, 5, REG_ESP)
        this.emitter.emitInt32(value)
    }

    /* add esp, imm32（81 /0） */
    addEspImm(value: int): void {
        this.emitByte(0x81)
        this.emitModRm(3, 0, REG_ESP)
        this.emitter.emitInt32(value)
    }

    leave(): void {
        this.emitByte(0xC9)
    }

    ret(): void {
        this.emitByte(0xC3)
    }

    /* 序言：push ebp; mov ebp,esp; sub esp,frame */
    prologue(frame_size: int): void {
        this.pushReg(REG_EBP)
        this.movRegReg(REG_EBP, REG_ESP)
        if frame_size > 0 {
            this.subEspImm(frame_size)
        }
    }

    /* 收尾：leave（mov esp,ebp; pop ebp）; ret */
    epilogue(): void {
        this.leave()
        this.ret()
    }
}
