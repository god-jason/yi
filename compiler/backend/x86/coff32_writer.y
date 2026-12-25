// ============================================================================
// compiler / linker —— COFF32 目标文件写出（x86 / i386）
//
// 为什么需要独立的目标文件：
//   * 32 位 PE 链接器暂未实现，先产出标准 COFF32（.obj），交给外部 i386 链接器
//     （MSVC link / GNU ld -m i386pe）完成链接；
//   * 便于与 MSVC / MinGW 工具链互操作（objdump、dumpbin 都能读）。
//
// 文件结构（全部小端）：
//   COFF 头（20） + 节表（3 × 40） + .text 数据 + .rdata 数据 + .data 数据
//   + .text 重定位表 + 符号表（每项 18 字节）+ 字符串表
//
// 与 x64 版（coff_writer.y）的关键差别：
//   * Machine = 0x014C（i386）；
//   * 重定位类型分两种：调用/分支用 IMAGE_REL_I386_REL32 (0x0014)，
//     取地址（数据标签 / 全局变量 / 函数地址）用 IMAGE_REL_I386_DIR32 (0x0006)；
//   * 外部函数不需要 IAT：直接是"未定义符号"（SectionNumber = 0），由链接器解析。
//
// 节索引固定：1 = .text，2 = .rdata，3 = .data，0 = 未定义（外部）。
// ============================================================================

import "backend" { FixupKind }
import "linker" { PeBuffer, write_ascii_into, write_u32le }
import "semantic" { ModuleLoader, align_up }

import "fs"

/* COFF 头 / 节特征常量 */
export const COFF32_MACHINE_I386: int = 0x014C
export const COFF32_CHAR_CODE: int = 0x60000020
export const COFF32_CHAR_RDATA: int = 0x40000040
export const COFF32_CHAR_DATA: int = 0xC0000040
/* IMAGE_REL_I386_* */
export const COFF32_RELOC_DIR32: int = 0x0006
export const COFF32_RELOC_REL32: int = 0x0014
/* IMAGE_SYM_CLASS_EXTERNAL */
export const COFF32_STORAGE_EXTERNAL: int = 2

export class Coff32Writer {
    var code: X86CodeGenerator

    init(code: X86CodeGenerator) {
        this.code = code
    }

    /* 生成目标文件；成功返回 true。 */
    writeObject(path: string): bool {
        /* ---------------- 符号表收集 ---------------- */
        var symbol_names: Vector<string> = []
        var symbol_sections: Vector<int> = []
        var symbol_values: Vector<int> = []
        var symbol_index_of: Map<string, int> = new Map<string, int>()
        /* 全局变量名（.data 节，按名字排序保证输出确定） */
        var data_names: Vector<string> = []
        for global_name in this.code.globalInitials.keys() {
            data_names.push(global_name)
        }
        ModuleLoader.sortStrings(data_names)
        /* 1) 本单元定义的函数（.text，节索引 1） */
        for function_name in this.code.functionOffsets.keys() {
            add_coff32_symbol(function_name, 1, this.code.functionOffsets[function_name],
                              symbol_names, symbol_sections, symbol_values, symbol_index_of)
        }
        /* 2) 字符串等数据标签（.rdata，节索引 2） */
        for label_name in this.code.dataEmitter.labels.keys() {
            add_coff32_symbol(label_name, 2, this.code.dataEmitter.labelOffset(label_name),
                              symbol_names, symbol_sections, symbol_values, symbol_index_of)
        }
        /* 3) 全局变量（.data，节索引 3，每个占 8 字节，与 x64 布局一致） */
        var data_index = 0
        while data_index < data_names.length {
            add_coff32_symbol(data_names[data_index], 3, data_index * 8,
                              symbol_names, symbol_sections, symbol_values, symbol_index_of)
            data_index += 1
        }

        /* ---------------- 重定位收集 ---------------- */
        var relocation_positions: Vector<int> = []
        var relocation_symbols: Vector<int> = []
        var relocation_types: Vector<int> = []
        for fixup in this.code.emitter.fixups {
            /* 函数内标签已由 ByteEmitter.resolveLocalLabels 就地回填 */
            if fixup.kind == FixupKind.FkLabel {
                continue
            }
            if !symbol_index_of.has(fixup.name) {
                if fixup.kind == FixupKind.FkData || fixup.kind == FixupKind.FkGlobal {
                    this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                                "L0011", "目标文件缺少数据符号 '" + fixup.name + "'")
                    return false
                }
                /* 代码引用但本单元没定义 → 外部符号（未定义，SectionNumber = 0） */
                add_coff32_symbol(fixup.name, 0, 0, symbol_names, symbol_sections,
                                  symbol_values, symbol_index_of)
            }
            relocation_positions.push(fixup.position)
            relocation_symbols.push(symbol_index_of[fixup.name])
            relocation_types.push(coff32_relocation_type(fixup.kind))
        }

        /* ---------------- 节尺寸与文件布局 ---------------- */
        var text_size = this.code.emitter.length()
        var rdata_size = this.code.dataEmitter.length()
        var data_size = data_names.length * 8
        var text_aligned = align_up(text_size, 16)
        var rdata_aligned = align_up(rdata_size, 16)
        var data_aligned = align_up(data_size, 16)
        var relocation_entry_size = 10
        var relocation_bytes = relocation_positions.length * relocation_entry_size
        var header_size = 20 + 3 * 40
        var text_file_offset = align_up(header_size, 16)
        var rdata_file_offset = text_file_offset + text_aligned
        var data_file_offset = rdata_file_offset + rdata_aligned
        var relocation_file_offset = data_file_offset + data_aligned
        var symbol_table_offset = relocation_file_offset + relocation_bytes
        var symbol_count = symbol_names.length
        var string_table_offset = symbol_table_offset + symbol_count * 18

        /* 字符串表：4 字节总长度 + 以 0 结尾的名字序列（长符号名用偏移索引） */
        var string_table = new Buffer()
        var string_offsets: Vector<int> = []
        var string_cursor = 4
        for name in symbol_names {
            string_offsets.push(string_cursor)
            string_cursor += name.length + 1
        }
        string_table.resize(string_cursor)
        write_u32le(string_table, 0, string_cursor)
        var string_index = 0
        while string_index < symbol_names.length {
            write_ascii_into(string_table, string_offsets[string_index], symbol_names[string_index])
            string_index += 1
        }

        /* ---------------- 写文件 ---------------- */
        var out = new PeBuffer()
        /* COFF 头（20 字节） */
        out.writeU16(COFF32_MACHINE_I386)
        out.writeU16(3)                          /* NumberOfSections */
        out.writeU32(0)                          /* TimeDateStamp */
        out.writeU32(symbol_table_offset)        /* PointerToSymbolTable */
        out.writeU32(symbol_count)               /* NumberOfSymbols */
        out.writeU16(0)                          /* SizeOfOptionalHeader */
        out.writeU16(0)                          /* Characteristics */
        /* 节表：.text 带重定位，.rdata / .data 不带 */
        write_coff32_section(out, ".text", text_size, text_file_offset, relocation_file_offset,
                             relocation_positions.length, COFF32_CHAR_CODE)
        write_coff32_section(out, ".rdata", rdata_size, rdata_file_offset, 0, 0, COFF32_CHAR_RDATA)
        write_coff32_section(out, ".data", data_size, data_file_offset, 0, 0, COFF32_CHAR_DATA)
        /* 节数据 */
        out.fillTo(text_file_offset)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.fillTo(rdata_file_offset)
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        out.fillTo(data_file_offset)
        data_index = 0
        while data_index < data_names.length {
            out.writeU32(this.code.globalInitials[data_names[data_index]])
            out.writeU32(0)
            data_index += 1
        }
        /* 重定位表（每项 10 字节） */
        out.fillTo(relocation_file_offset)
        var relocation_index = 0
        while relocation_index < relocation_positions.length {
            out.writeU32(relocation_positions[relocation_index])
            out.writeU32(relocation_symbols[relocation_index])
            out.writeU16(relocation_types[relocation_index])
            relocation_index += 1
        }
        /* 符号表（每项 18 字节） */
        out.fillTo(symbol_table_offset)
        var symbol_index = 0
        while symbol_index < symbol_names.length {
            var name = symbol_names[symbol_index]
            if name.length <= 8 {
                var pad = 0
                while pad < 8 {
                    if pad < name.length {
                        out.writeU8(name.charCodeAt(pad))
                    } else {
                        out.writeU8(0)
                    }
                    pad += 1
                }
            } else {
                /* 长名：前 4 字节为 0，后 4 字节为字符串表偏移 */
                out.writeU32(0)
                out.writeU32(string_offsets[symbol_index])
            }
            out.writeU32(symbol_values[symbol_index])   /* Value：节内偏移 */
            out.writeU16(symbol_sections[symbol_index]) /* SectionNumber：0=未定义 */
            out.writeU16(0)                            /* Type */
            out.writeU8(COFF32_STORAGE_EXTERNAL)
            out.writeU8(0)                             /* NumberOfAuxSymbols */
            symbol_index += 1
        }
        /* 字符串表 */
        out.writeBytesSequence(string_table.bytes())
        fs.write_bytes(path, out.data)
        return true
    }
}

/* 重定位类型：取地址（数据标签 / 全局变量）用 DIR32，调用/分支用 REL32 */
export function coff32_relocation_type(kind: int): int {
    if kind == FixupKind.FkData || kind == FixupKind.FkGlobal {
        return COFF32_RELOC_DIR32
    }
    return COFF32_RELOC_REL32
}

/* 追加一个符号表项（同名只登记一次，索引即出现顺序） */
export function add_coff32_symbol(name: string, section: int, value: int,
                           symbol_names: Vector<string>, symbol_sections: Vector<int>,
                           symbol_values: Vector<int>,
                           symbol_index_of: Map<string, int>) {
    if symbol_index_of.has(name) {
        return
    }
    symbol_index_of.set(name, symbol_names.length)
    symbol_names.push(name)
    symbol_sections.push(section)
    symbol_values.push(value)
}

/* 节头（40 字节）：名字 8 + 虚拟尺寸/地址 + 原始数据尺寸/偏移 + 重定位 + 特征 */
export function write_coff32_section(out: PeBuffer, name: string, raw_size: int, raw_offset: int,
                              relocation_offset: int, relocation_count: int,
                              characteristics: int) {
    var index = 0
    while index < 8 {
        if index < name.length {
            out.writeU8(name.charCodeAt(index))
        } else {
            out.writeU8(0)
        }
        index += 1
    }
    out.writeU32(0)                       /* VirtualSize */
    out.writeU32(0)                       /* VirtualAddress */
    out.writeU32(raw_size)                /* SizeOfRawData */
    out.writeU32(raw_offset)              /* PointerToRawData */
    out.writeU32(relocation_offset)       /* PointerToRelocations */
    out.writeU32(0)                       /* PointerToLinenumbers */
    out.writeU16(relocation_count)        /* NumberOfRelocations */
    out.writeU16(0)                       /* NumberOfLinenumbers */
    out.writeU32(characteristics)
}
