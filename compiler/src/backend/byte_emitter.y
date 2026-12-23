// ============================================================================
// compiler / backend —— 字节发射器与重定位
//
// 为什么不用"先写汇编文本再解析"：
//   旧实现把整份汇编攒成字符串数组，再让自研汇编器解析回机器码，
//   既浪费内存（自举规模 38 万行）又让优化器只能对文本做正则式窥孔。
//   这里直接发射字节，指令选择的结果就是最终机器码。
//
// 重定位模型：
//   * 函数内标签：同一函数内解析成 32 位相对位移；
//   * 函数符号 / 数据标签 / 导入槽：位置与名字先记录下来，等 PE 布局完成
//     （各节 RVA 确定）后统一回填。
//
// 所有位移都是"相对下一条指令"的 rel32（x86 的 call/jmp/jcc/lea rip 约定）。
// ============================================================================

enum FixupKind: int {
    FkLabel = 0,
    FkFunction = 1,
    FkData = 2,
    FkImport = 3,
    /* 全局变量（.data 节里的符号） */
    FkGlobal = 4,
    /* 本文件未定义、需要链接器解析的符号（手写汇编里的 call printf 等）：
     * 目标文件里登记成未定义符号（SHN_UNDEF / COFF section 0），
     * 由链接器决定最终地址；可执行文件阶段出现即为错误。 */
    FkExternal = 5
}

class CodeFixup {
    var position: int = 0
    var kind: int = FixupKind.FkLabel
    var name: string = ""

    init(position: int, kind: int, name: string) {
        this.position = position
        this.kind = kind
        this.name = name
    }
}

class ByteEmitter {
    var buffer: Buffer
    var fixups: Vector<CodeFixup>
    var labels: Map<string, int>

    init() {
        this.buffer = new Buffer()
        this.fixups = []
        this.labels = new Map<string, int>()
    }

    position(): int {
        return this.buffer.length()
    }

    emitByte(value: int): void {
        this.buffer.writeUint8(value & 255)
    }

    /* 小端 32 位（Buffer 只有大端写接口，这里逐字节写） */
    emitInt32(value: int): void {
        this.buffer.writeUint8(value & 255)
        this.buffer.writeUint8((value >> 8) & 255)
        this.buffer.writeUint8((value >> 16) & 255)
        this.buffer.writeUint8((value >> 24) & 255)
    }

    emitInt64(value: int): void {
        this.emitInt32(value & 0xFFFFFFFF)
        this.emitInt32((value >> 32) & 0xFFFFFFFF)
    }

    patchInt32(at: int, value: int): void {
        this.buffer.setUint8(at, value & 255)
        this.buffer.setUint8(at + 1, (value >> 8) & 255)
        this.buffer.setUint8(at + 2, (value >> 16) & 255)
        this.buffer.setUint8(at + 3, (value >> 24) & 255)
    }

    bindLabel(name: string): void {
        this.labels.set(name, this.position())
    }

    hasLabel(name: string): bool {
        return this.labels.has(name)
    }

    labelOffset(name: string): int {
        if this.labels.has(name) {
            return this.labels[name]
        }
        return -1
    }

    /* 记录一个待回填的 rel32（当前位置就是字段起点），并先写 0。 */
    addFixup(kind: int, name: string): void {
        this.fixups.add(new CodeFixup(this.position(), kind, name))
        this.emitInt32(0)
    }

    /* 函数内标签回填（相对下一条指令）。 */
    resolveLocalLabels(): void {
        for fixup in this.fixups {
            if fixup.kind != FixupKind.FkLabel {
                continue
            }
            var target = this.labelOffset(fixup.name)
            if target < 0 {
                continue
            }
            var relative = target - (fixup.position + 4)
            this.patchInt32(fixup.position, relative)
        }
    }

    bytes(): byte[] {
        return this.buffer.bytes()
    }

    length(): int {
        return this.buffer.length()
    }
}
