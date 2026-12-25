// ============================================================================
// compiler / linker —— COFF 目标文件写出（x86-64）
//
// 为什么需要独立的目标文件：
//   * 编译器自身可以只做前端 + 代码生成（.y → .o），由外部链接器完成链接；
//   * 便于与 MSVC / MinGW 工具链互操作（objdump、dumpbin 都能读）；
//   * 后续多单元编译时，缓存的就是这种目标文件。
//
// 结构：
//   COFF 头（20） + 节表（2 × 40） + .text 数据 + .rdata 数据
//   + .text 重定位表 + 符号表 + 字符串表
//
// 重定位类型：IMAGE_REL_AMD64_REL32 (0x0004)，对应 call/lea rip 的 32 位相对位移。
// 符号存储类：EXTERNAL (2)。未定义符号（外部导入）SectionNumber = 0。
// ============================================================================

import "backend" { FixupKind }
import "backend/x86" { X64CodeGenerator }
import "semantic" { align_up }

import "fs"

export class CoffWriter {
    var code: X64CodeGenerator
    var entryOffset: int = 0

    init(code: X64CodeGenerator, entry_offset: int) {
        this.code = code
        this.entryOffset = entry_offset
    }

    /* 生成目标文件；成功返回 true。 */
    writeObject(path: string): bool {
        var import_names = this.collectImportNames()
        /* ---------------- 符号表收集 ---------------- */
        var symbol_names: Vector<string> = []
        var symbol_sections: Vector<int> = []
        var symbol_values: Vector<int> = []
        var symbol_index_of: Map<string, int> = new Map<string, int>()
        /* 全局变量名（.data 节，按名字排序保证输出确定） */
        var data_names = this.sortedGlobalNames()
        /* 1) 函数符号（.text 索引 1） */
        for function_name in this.code.functionOffsets.keys() {
            this.addSymbol(function_name, 1, this.code.functionOffsets[function_name],
                           symbol_names, symbol_sections, symbol_values, symbol_index_of)
        }
        /* 2) 字符串数据符号（.rdata 索引 2） */
        for label_name in this.code.dataEmitter.labels.keys() {
            this.addSymbol(label_name, 2, this.code.dataEmitter.labelOffset(label_name),
                           symbol_names, symbol_sections, symbol_values, symbol_index_of)
        }
        /* 3) 全局变量符号（.data 索引 3，按排序后的顺序每个 8 字节） */
        var data_index = 0
        while data_index < data_names.length {
            this.addSymbol(data_names[data_index], 3, data_index * 8,
                           symbol_names, symbol_sections, symbol_values, symbol_index_of)
            data_index += 1
        }
        /* 4) 外部导入符号（未定义） */
        for import_name in import_names {
            if !symbol_index_of.has(import_name) {
                this.addSymbol(import_name, 0, 0, symbol_names, symbol_sections,
                               symbol_values, symbol_index_of)
            }
        }
        /* ---------------- 重定位 ---------------- */
        var relocation_vas: Vector<int> = []
        var relocation_symbols: Vector<int> = []
        for fixup in this.code.emitter.fixups {
            if fixup.kind == FixupKind.FkLabel {
                continue
            }
            /* 导入槽按 "间接操作数" 语义编码：DLL 导入用 __imp_<名字>，
             * 链接器看到 __imp_ 前缀会把重定位指向 IAT 槽本身（而不是跳转桩）。 */
            var target_name = fixup.name
            if fixup.kind == FixupKind.FkImport {
                target_name = "__imp_" + fixup.name
            }
            /* 未定义的名字（extern C 函数、静态库符号、导入槽）登记成未定义符号，
             * 由链接器解析；这与常规目标文件语义一致。 */
            if !symbol_index_of.has(target_name) {
                this.addSymbol(target_name, 0, 0, symbol_names, symbol_sections,
                               symbol_values, symbol_index_of)
            }
            relocation_vas.push(fixup.position)
            relocation_symbols.push(symbol_index_of[target_name])
        }

        /* ---------------- 节尺寸与偏移 ---------------- */
        var text_size = this.code.emitter.length()
        var rdata_size = this.code.dataEmitter.length()
        /* .data：每个全局变量 8 字节（按名字排序保证输出确定，便于自举比对） */
        var data_size = data_names.length * 8
        var text_aligned = align_up(text_size, 16)
        var rdata_aligned = align_up(rdata_size, 16)
        var data_aligned = align_up(data_size, 16)
        var relocation_entry_size = 10
        var relocation_bytes = relocation_vas.length * relocation_entry_size
        var header_size = 20 + 3 * 40
        var text_file_offset = align_up(header_size, 16)
        var rdata_file_offset = text_file_offset + text_aligned
        var data_file_offset = rdata_file_offset + rdata_aligned
        var relocation_file_offset = data_file_offset + data_aligned
        /* 符号表（每项 18 字节）+ 字符串表 */
        var symbol_table_offset = relocation_file_offset + relocation_bytes
        var symbol_count = symbol_names.length
        var string_table_offset = symbol_table_offset + symbol_count * 18

        /* 字符串表内容：4 字节长度 + 以 0 结尾的字符串 */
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
        /* COFF 头 */
        out.writeU16(0x8664)
        out.writeU16(3)
        out.writeU32(0)
        out.writeU32(symbol_table_offset)
        out.writeU32(symbol_count)
        out.writeU16(0)
        out.writeU16(0)
        /* .text 节头 */
        write_coff_section(out, ".text", text_size, text_file_offset, relocation_file_offset,
                           relocation_vas.length, 0x60000020)
        /* .rdata 节头 */
        write_coff_section(out, ".rdata", rdata_size, rdata_file_offset, 0, 0, 0x40000040)
        /* .data 节头（可读可写：全局变量） */
        write_coff_section(out, ".data", data_size, data_file_offset, 0, 0, 0xC0000040)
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
        /* 重定位表 */
        out.fillTo(relocation_file_offset)
        var relocation_index = 0
        while relocation_index < relocation_vas.length {
            out.writeU32(relocation_vas[relocation_index])
            out.writeU32(relocation_symbols[relocation_index])
            out.writeU16(0x0004)
            relocation_index += 1
        }
        /* 符号表 */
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
            out.writeU32(symbol_values[symbol_index])
            out.writeU16(symbol_sections[symbol_index])
            out.writeU16(0)
            out.writeU8(2)
            out.writeU8(0)
            symbol_index += 1
        }
        /* 字符串表 */
        out.writeBytesSequence(string_table.bytes())
        fs.write_bytes(path, out.data)
        return true
    }

    /* 全局变量名按字典序排序：保证目标文件字节可重复（自举不动点比对要用）。 */
    sortedGlobalNames(): Vector<string> {
        var names: Vector<string> = []
        for global_name in this.code.globalInitials.keys() {
            names.push(global_name)
        }
        var index = 1
        while index < names.length {
            var current = names[index]
            var position = index - 1
            while position >= 0 && names[position].compareTo(current) > 0 {
                names[position + 1] = names[position]
                position -= 1
            }
            names[position + 1] = current
            index += 1
        }
        return names
    }

    collectImportNames(): Vector<string> {
        var names: Vector<string> = []
        for fixup in this.code.emitter.fixups {
            /* 运行时导入在目标文件里是 __imp_<名字>（IAT 槽）；
             * 手写汇编里的外部符号保持原名，交给链接器解析。 */
            var name = fixup.name
            if fixup.kind == FixupKind.FkImport {
                name = "__imp_" + fixup.name
            }
            if (fixup.kind == FixupKind.FkImport || fixup.kind == FixupKind.FkExternal) &&
               !names.contains(name) {
                names.push(name)
            }
        }
        return names
    }

    addSymbol(name: string, section: int, value: int, symbol_names: Vector<string>,
              symbol_sections: Vector<int>, symbol_values: Vector<int>,
              symbol_index_of: Map<string, int>) {
        if symbol_index_of.has(name) {
            return
        }
        symbol_index_of.set(name, symbol_names.length)
        symbol_names.push(name)
        symbol_sections.push(section)
        symbol_values.push(value)
    }
}

export function write_coff_section(out: PeBuffer, name: string, raw_size: int, raw_offset: int,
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
    out.writeU32(0)
    out.writeU32(0)
    out.writeU32(raw_size)
    out.writeU32(raw_offset)
    out.writeU32(relocation_offset)
    out.writeU32(0)
    out.writeU16(relocation_count)
    out.writeU16(0)
    out.writeU32(characteristics)
}
