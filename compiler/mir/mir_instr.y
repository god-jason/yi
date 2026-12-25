// ============================================================================
// compiler / mir —— MIR 指令与函数
//
// 设计目标（与旧实现的关键差别）：
//   * 不再用"汇编文本行"当中间表示：MIR 是结构化的三地址码，可被优化器读写、
//     可序列化成 .mir 文本、也可以直接喂给编码器；
//   * 指令是显式的操作码枚举 + 虚拟寄存器编号，后续做寄存器分配时不依赖字符串；
//   * 函数内先用线性指令 + 标签（足够覆盖控制流），后续可升级为基本块/CFG，
//     指令字段保持兼容。
//
// 虚拟寄存器约定：
//   * 参数与局部变量直接占用 vreg（编号从 0 开始）；
//   * 表达式临时值用递增的 vreg；
//   * 后端把每个 vreg 映射到栈槽（第一版），后续替换为线性扫描分配。
// ============================================================================

import "common" { TextSink }
import "strconv" { bits_f64, f64_bits, parse_int }

export enum MirOpcode: int {
    MoNop = 0,
    /* 常量：dest = 立即数 / 浮点 / 字符串（字符串只记录标签与内容） */
    MoConstInt = 1,
    MoConstFloat = 2,
    MoConstString = 3,
    /* 传送与算术 */
    MoMove = 4,
    MoAdd = 5,
    MoSub = 6,
    MoMul = 7,
    MoDiv = 8,
    MoMod = 9,
    MoNeg = 10,
    MoBitAnd = 11,
    MoBitOr = 12,
    MoBitXor = 13,
    MoShl = 14,
    MoShr = 15,
    MoBitNot = 16,
    MoLogicalNot = 17,
    /* 比较：dest = (src1 比较码 src2) ? 1 : 0；intValue 存比较码 */
    MoCompare = 18,
    /* 控制流 */
    MoLabel = 19,
    MoJump = 20,
    MoJumpIfZero = 21,
    MoJumpIfNotZero = 22,
    /* 调用：dest = 返回值，arguments 是实参 vreg，symbol 是被调符号 */
    MoCall = 23,
    MoCallIndirect = 24,
    MoReturn = 25,
    /* 全局变量 */
    MoLoadGlobal = 26,
    MoStoreGlobal = 27,
    /* 对象字段（基址是 vreg，偏移在 intValue） */
    MoLoadField = 28,
    MoStoreField = 29,
    /* 参数传递的显式形式（第一版后端直接用 MoCall.arguments） */
    MoPushArg = 30,
    MoAddressOfGlobal = 31,
    /* 类型转换 */
    MoConvert = 32,
    /* 取地址/解引用（指针语法） */
    MoAddressOf = 33,
    MoLoadIndirect = 34,
    MoStoreIndirect = 35,
    /* 对象模型（字段读写复用上面的 MoLoadField=28 / MoStoreField=29） */
    MoNewObject = 36,
    MoCallMethod = 39,
    /* 字符串拼接（两个 String 对象 → 新 String） */
    MoStringConcat = 40,
    /* Vector 容器（元素 16 字节装箱：tag@0 + payload@8） */
    MoVectorLiteral = 41,
    MoVectorGet = 42,
    MoVectorSet = 43,
    MoVectorAdd = 44,
    /* Map 容器（kind@24=3 / len@32 / cap@40=4096 / entries@48，
     * 条目 32 字节：key_tag@0 / key@8 / val_tag@16 / val@24）
     *   MoMapSet: src1=map, src2=键, arguments=[值, 探测暂存槽], intValue=键标签
     *   MoMapGet / MoMapHas: src1=map, src2=键, dest=结果, intValue=键标签 */
    MoNewMap = 45,
    MoMapSet = 46,
    MoMapGet = 47,
    MoMapHas = 48,
    /* 按字节读内存：dest = 零扩展的 *src1（用于运行时字符串哈希遍历） */
    MoLoadIndirectByte = 49,
    /* String 方法：后端直接内联展开（不调用 runtime.String 的方法体，
     * 那些方法体依赖 ARC/装箱/指针运算，MIR 尚未覆盖）。
     *   MoStringCharCodeAt: dest=字节值, src1=String, src2=下标
     *   MoStringSubstring : dest=新 String, src1=String, src2=起点,
     *                       arguments=[长度, 起点暂存槽, 长度暂存槽]
     *                       （第二参是长度，与 runtime.String.substring 一致）
     *   MoStringIndexOf / MoStringEquals / MoStringStartsWith / MoStringEndsWith:
     *                       dest=结果, src1=String, src2=参数字符串
     *   MoStringTrim / MoStringToUpper / MoStringToLower:
     *                       dest=新 String, src1=String,
     *                       arguments=后端跨调用用的暂存槽（trim 两个，其余零个）
     *   MoStringSplit     : dest=Vector<string>, src1=String, src2=分隔符,
     *                       arguments=[下标, 段首, 新段, 段长度] 四个暂存槽 */
    MoStringCharCodeAt = 50,
    MoStringSubstring = 51,
    MoStringIndexOf = 52,
    MoStringEquals = 53,
    MoStringStartsWith = 54,
    MoStringEndsWith = 55,
    MoStringTrim = 56,
    MoStringToUpper = 57,
    MoStringToLower = 58,
    MoStringSplit = 59,
    /* 运行期类型判定：dest = (对象头[0] == intValue) ? 1 : 0。
     * 对象头 [0] 存放类 id（qualifiedName 的 FNV-1a），派生类继承同一套判定：
     * `x is T` 展开成"对 T 及其全部派生类的 id 逐个比较再合并"。 */
    MoIsInstance = 60,
    /* 闭包：dest = 闭包对象（[0]=代码地址 [8]=外层栈帧指针），
     * symbol = 闭包函数符号名。闭包函数以 env 作为隐含第 0 个形参。 */
    MoClosure = 61,
    /* 读闭包捕获的变量：dest = [ [src1+8] + intValue ]（intValue 是外层栈槽偏移） */
    MoLoadFrameVar = 62,
    /* 原生数组分配：dest = Array 对象，src1 = 元素个数，
     * intValue = 元素字节宽度 esz，src2 = 元素装箱标签 */
    MoNewArray = 63,
    /* 取顶层函数地址：dest = &symbol（rt_mem_fnaddr(name) 的落地形式） */
    MoFunctionAddress = 64,
    /* 按字节写指针目标：* (Ptr<byte>)p = v（只写 1 字节） */
    MoStoreIndirectByte = 65,
    /* 原生数组按下标读写：dest = arr[i] / arr[i] = v，
     * intValue = 元素字节宽度（1/2/4/8），紧凑存储、不做装箱。 */
    MoArrayLoad = 66,
    MoArrayStore = 67,
    /* 指针按下标访问（Ptr<T> 的 p[i]）：地址 = base + i*sizeof(T)，
     * 按元素真实宽度读写（2/4 字节不能按 8 字节来，否则会踩坏相邻元素） */
    MoLoadIndirectWord = 68,
    MoLoadIndirectDword = 69,
    MoStoreIndirectWord = 70,
    MoStoreIndirectDword = 71,
    /* 聚合值（定长数组 T[N] / POD 结构体）：这类 vreg 本身是"栈上内联缓冲的
     * 地址"，不占普通的 8 字节槽。MirFunction.wideRegisters 记录它们的字节数。
     *   MoZeroBytes: 把 src1 指向的 intValue 个字节清零
     *   MoCopyBytes: 把 src2 指向的 intValue 个字节拷到 src1 指向处 */
    MoZeroBytes = 72,
    MoCopyBytes = 73,
    /* 分配 intValue 字节的裸内存（无对象头，calloc 清零）：dest = 地址 */
    MoNewBytes = 74
}

/* 比较码（与 x86 条件码对应，编码器只做映射） */
export enum MirCompareOp: int {
    McEq = 0,
    McNe = 1,
    McLt = 2,
    McLe = 3,
    McGt = 4,
    McGe = 5
}

export class MirInstr {
    var opcode: int = MirOpcode.MoNop
    /* 目标虚拟寄存器；-1 表示无结果 */
    var dest: int = -1
    var src1: int = -1
    var src2: int = -1
    /* 调用实参 / 其他多操作数 */
    var arguments: Vector<int> = []
    /* 调用的符号名（函数/方法/导入） */
    var symbol: string = ""
    /* 跳转目标标签 */
    var target: string = ""
    /* 立即数（常量值 / 字段偏移 / 比较码 / 转换种类） */
    var intValue: int = 0
    var floatValue: float64 = 0.0
    /* 字符串常量内容与标签 */
    var textValue: string = ""
    var dataLabel: string = ""
    /* 结果的类型名（后端据此决定宽度/是否引用） */
    var typeName: string = ""
    /* 类名（MoNewObject 使用） */
    var className: string = ""
    /* 源位置（调试信息） */
    var sourceLine: int = 0
    /* 字段访存的真实宽度（1/2/4/8）与是否浮点：POD 结构体的窄字段必须按
     * 实际宽度读写，否则会踩坏相邻字段；float32 字段还要做精度转换。 */
    var elementWidth: int = 8
    var isFloatField: bool = false

    init(opcode: int) {
        this.opcode = opcode
        this.arguments = []
    }

    static make(opcode: int): MirInstr {
        return new MirInstr(opcode)
    }

    describe(): string {
        var float_flag = "0"
        if this.isFloatField {
            float_flag = "1"
        }
        return "  ins op=" + (string)this.opcode +
               " dest=" + (string)this.dest +
               " src1=" + (string)this.src1 +
               " src2=" + (string)this.src2 +
               " iv=" + (string)this.intValue +
               " fv=" + mir_float_bits_text(this.floatValue) +
               " type=" + mir_quote_string(this.typeName) +
               " cls=" + mir_quote_string(this.className) +
               " sym=" + mir_quote_string(this.symbol) +
               " tgt=" + mir_quote_string(this.target) +
               " txt=" + mir_quote_string(this.textValue) +
               " data=" + mir_quote_string(this.dataLabel) +
               " line=" + (string)this.sourceLine +
               " width=" + (string)this.elementWidth +
               " float=" + float_flag +
               " args=" + mir_int_list_text(this.arguments)
    }
}

export class MirFunction {
    var name: string = ""
    /* 全局符号名（带包前缀，链接时使用） */
    var symbolName: string = ""
    var parameters: Vector<int> = []
    var returnTypeName: string = "void"
    var instructions: Vector<MirInstr> = []
    /* 局部变量占用的 vreg 数量（含参数） */
    var registerCount: int = 0
    var isExtern: bool = false
    /* extern 函数在目标平台的名字 */
    var externalName: string = ""
    /* 所属包（单元切分/缓存用） */
    var packageName: string = ""
    var sourcePath: string = ""
    var isMethod: bool = false
    var ownerClassName: string = ""
    /* 方法隐式接收者（this）占用的 vreg；-1 表示不是方法 */
    var thisRegister: int = -1
    /* 被取过地址的 vreg：必须留在栈槽里（地址才稳定） */
    var forcedSpills: Vector<int> = []
    /* 被闭包捕获的 vreg：函数体内看不到读取，但闭包体会按栈槽来读，
     * 死代码消除必须把它们当成"已使用"，否则写入被删、闭包读到 0。 */
    var capturedRegisters: Vector<int> = []
    /* 聚合值寄存器（定长数组 / POD 结构体）：这些 vreg 的值是"栈上内联缓冲
     * 的地址"，缓冲字节数记录在 wideSizes 的同一下标处。 */
    var wideRegisters: Vector<int> = []
    var wideSizes: Vector<int> = []

    init(name: string) {
        this.name = name
        this.symbolName = name
        this.parameters = []
        this.instructions = []
        this.registerCount = 0
        this.isExtern = false
        this.externalName = ""
        this.packageName = ""
        this.sourcePath = ""
        this.isMethod = false
        this.ownerClassName = ""
        this.thisRegister = -1
        this.forcedSpills = []
        this.capturedRegisters = []
        this.wideRegisters = []
        this.wideSizes = []
    }

    push(instr: MirInstr) {
        this.instructions.push(instr)
    }

    instructionCount(): int {
        return this.instructions.length
    }

    /* 序列化为 .mir 文本（阶段之间落盘、并发编译、问题复现都用它）。
     * 字段完整覆盖，可与 mir_text.y 的解析器无损往返。 */
    writeText(sink: TextSink) {
        sink.writeLine("func " + mir_quote_string(this.symbolName))
        sink.writeLine("  orig " + mir_quote_string(this.name))
        sink.writeLine("  ret " + mir_quote_string(this.returnTypeName))
        sink.writeLine("  regs " + (string)this.registerCount)
        sink.writeLine("  params" + mir_int_tokens(this.parameters))
        sink.writeLine("  forced" + mir_int_tokens(this.forcedSpills))
        sink.writeLine("  captured" + mir_int_tokens(this.capturedRegisters))
        sink.writeLine("  wide" + mir_wide_tokens(this.wideRegisters, this.wideSizes))
        var method_flag = "0"
        if this.isMethod {
            method_flag = "1"
        }
        sink.writeLine("  method " + method_flag)
        sink.writeLine("  owner " + mir_quote_string(this.ownerClassName))
        sink.writeLine("  this " + (string)this.thisRegister)
        sink.writeLine("  package " + mir_quote_string(this.packageName))
        sink.writeLine("  source " + mir_quote_string(this.sourcePath))
        var extern_flag = "0"
        if this.isExtern {
            extern_flag = "1"
        }
        sink.writeLine("  extern " + extern_flag + " " + mir_quote_string(this.externalName))
        for instr in this.instructions {
            sink.writeLine(instr.describe())
        }
        sink.writeLine("end")
    }
}

/* ------------------------------------------------------------ 文本编码工具 */

export function mir_quote_string(text: string): string {
    var out = "\""
    var index = 0
    while index < text.length {
        var code = text.charCodeAt(index)
        if code == 34 {
            out = out + "\\\""
        } else if code == 92 {
            out = out + "\\\\"
        } else if code == 10 {
            out = out + "\\n"
        } else if code == 13 {
            out = out + "\\r"
        } else if code == 9 {
            out = out + "\\t"
        } else if code < 32 || code == 127 {
            out = out + "\\x" + mir_hex_byte(code)
        } else {
            out = out + text.substring(index, 1)
        }
        index += 1
    }
    return out + "\""
}

function mir_hex_byte(code: int): string {
    var digits = "0123456789abcdef"
    var high = (code >> 4) & 15
    var low = code & 15
    return digits.substring(high, 1) + digits.substring(low, 1)
}

/* 浮点按 64 位位模式写成 "有符号高32:无符号低32"，避免十进制精度损失。 */
export function mir_float_bits_text(value: float64): string {
    var bits = f64_bits(value)
    var high = (bits >> 32) & 4294967295
    if high >= 2147483648 {
        high = high - 4294967296
    }
    var low = bits & 4294967295
    return (string)high + ":" + (string)low
}

export function mir_float_from_bits_text(text: string): float64 {
    var colon = text.indexOf(":")
    if colon < 0 {
        return bits_f64(parse_int(text, 10))
    }
    var high = parse_int(text.substring(0, colon), 10)
    var low = parse_int(text.substring(colon + 1, text.length - colon - 1), 10)
    return bits_f64(high * 4294967296 + low)
}

function mir_int_tokens(items: Vector<int>): string {
    var out = ""
    var index = 0
    while index < items.length {
        out = out + " " + (string)items[index]
        index += 1
    }
    return out
}

function mir_wide_tokens(registers: Vector<int>, sizes: Vector<int>): string {
    var out = ""
    var index = 0
    while index < registers.length {
        var size = 0
        if index < sizes.length {
            size = sizes[index]
        }
        out = out + " " + (string)registers[index] + ":" + (string)size
        index += 1
    }
    return out
}

export function mir_int_list_text(items: Vector<int>): string {
    var out = ""
    var index = 0
    while index < items.length {
        if index > 0 {
            out = out + ","
        }
        out = out + (string)items[index]
        index += 1
    }
    return out
}
