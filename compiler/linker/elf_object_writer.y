// ============================================================================
// compiler / linker —— ELF64 可重定位目标文件写出（ET_REL，x86-64）
//
// 为什么需要：
//   `--emit=obj` 在 Linux 目标上必须产出标准目标文件（.o），才能交给系统
//   链接器（ld/gcc）与 libc 一起链接。之前该模式一律走 COFF 写出器，
//   结果是一个 magic 错误的文件（readelf 直接报 Not an ELF file）。
//
// 节布局（与 readelf 的默认顺序一致）：
//   NULL / .text / .rela.text / .rodata / .data / .symtab / .strtab / .shstrtab
//
// 重定位：
//   全部使用 R_X86_64_PC32（=2，32 位 PC 相对位移），addend 恒为 -4，
//   因为 call rel32 与 `lea reg,[rip+disp32]` 的位移字段后面正好没有字节，
//   与 GNU as 对同一指令的编码一致。
//
// 符号：
//   函数 → .text（STT_FUNC）；字符串常量 → .rodata；全局变量 → .data
//   （都是 STT_OBJECT）；外部导入 → SHN_UNDEF。全部按 GLOBAL 绑定。
//   为输出可重复（自举不动点比对），全局变量按名字排序后再分配偏移。
// ============================================================================

import "backend" { FixupKind }
import "backend/x86" { X64CodeGenerator }
import "semantic" { ModuleLoader, align_up }

import "fs"

/* 节索引：与 shstrtab 里的顺序一一对应 */
export const ELF_OBJ_TEXT: int = 1
export const ELF_OBJ_RELA_TEXT: int = 2
export const ELF_OBJ_RODATA: int = 3
export const ELF_OBJ_DATA: int = 4
export const ELF_OBJ_SYMTAB: int = 5
export const ELF_OBJ_STRTAB: int = 6
export const ELF_OBJ_SHSTRTAB: int = 7

/* 符号绑定/类型：STB_GLOBAL=1，STT_OBJECT=1，STT_FUNC=2 */
export const ELF_BIND_GLOBAL: int = 1
export const ELF_TYPE_OBJECT: int = 1
export const ELF_TYPE_FUNC: int = 2

export class Elf64ObjectWriter {
    var code: X64CodeGenerator

    init(code: X64CodeGenerator) {
        this.code = code
    }

    /* 生成 ELF 目标文件；成功返回 true。 */
    write(path: string): bool {
        /* ---------------- 1) 全局变量布局（按名字排序，每个 8 字节） ---------------- */
        var global_names: Vector<string> = []
        for global_name in this.code.globalInitials.keys() {
            global_names.push(global_name)
        }
        ModuleLoader.sortStrings(global_names)
        var global_offsets: Map<string, int> = new Map<string, int>()
        var global_index = 0
        while global_index < global_names.length {
            global_offsets.set(global_names[global_index], global_index * 8)
            global_index += 1
        }
        var data_size = global_names.length * 8

        /* ---------------- 2) 符号收集 ---------------- */
        var symbol_names: Vector<string> = []
        var symbol_sections: Vector<int> = []
        var symbol_types: Vector<int> = []
        var symbol_values: Vector<int> = []
        var symbol_index_of: Map<string, int> = new Map<string, int>()
        /* 符号 0 是 ELF 规定的空符号 */
        symbol_names.push("")
        symbol_sections.push(0)
        symbol_types.push(0)
        symbol_values.push(0)
        symbol_index_of.set("", 0)
        for function_name in this.code.functionOffsets.keys() {
            this.addSymbol(function_name, ELF_OBJ_TEXT, ELF_TYPE_FUNC,
                           this.code.functionOffsets[function_name],
                           symbol_names, symbol_sections, symbol_types, symbol_values,
                           symbol_index_of)
        }
        for label_name in this.code.dataEmitter.labels.keys() {
            this.addSymbol(label_name, ELF_OBJ_RODATA, ELF_TYPE_OBJECT,
                           this.code.dataEmitter.labelOffset(label_name),
                           symbol_names, symbol_sections, symbol_types, symbol_values,
                           symbol_index_of)
        }
        var data_index = 0
        while data_index < global_names.length {
            this.addSymbol(global_names[data_index], ELF_OBJ_DATA, ELF_TYPE_OBJECT,
                           global_offsets[global_names[data_index]],
                           symbol_names, symbol_sections, symbol_types, symbol_values,
                           symbol_index_of)
            data_index += 1
        }

        /* ---------------- 3) 重定位（function/data/global/import 各自的符号） ---------------- */
        var relocation_offsets: Vector<int> = []
        var relocation_symbols: Vector<int> = []
        for fixup in this.code.emitter.fixups {
            if fixup.kind == FixupKind.FkLabel {
                continue
            }
            var target_name = fixup.name
            /* 外部符号（手写汇编里的 call printf / 别处定义的全局）登记成
             * SHN_UNDEF，重定位保持 PC32，由链接器最终定址。 */
            var undefined_kind = fixup.kind == FixupKind.FkImport ||
                                 fixup.kind == FixupKind.FkExternal
            if undefined_kind && !symbol_index_of.has(target_name) {
                this.addSymbol(target_name, 0, 0, 0,
                               symbol_names, symbol_sections, symbol_types, symbol_values,
                               symbol_index_of)
            }
            if !symbol_index_of.has(target_name) {
                this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                            "L0010", "目标文件缺少符号 '" + target_name + "'")
                return false
            }
            relocation_offsets.push(fixup.position)
            relocation_symbols.push(symbol_index_of[target_name])
        }

        /* ---------------- 4) 字符串表（.strtab） ---------------- */
        var strtab = new Buffer()
        strtab.writeUint8(0)
        var name_offsets: Vector<int> = []
        var cursor = 1
        var name_index = 0
        while name_index < symbol_names.length {
            name_offsets.push(cursor)
            var symbol_name = symbol_names[name_index]
            strtab.writeString(symbol_name)
            strtab.writeUint8(0)
            cursor += symbol_name.length + 1
            name_index += 1
        }
        var strtab_size = cursor

        /* ---------------- 5) 节名字符串表（.shstrtab） ---------------- */
        var shstrtab = new Buffer()
        shstrtab.writeUint8(0)
        var text_name = 1
        shstrtab.writeString(".text")
        shstrtab.writeUint8(0)
        var rela_name = text_name + 6
        shstrtab.writeString(".rela.text")
        shstrtab.writeUint8(0)
        var rodata_name = rela_name + 11
        shstrtab.writeString(".rodata")
        shstrtab.writeUint8(0)
        var data_name = rodata_name + 8
        shstrtab.writeString(".data")
        shstrtab.writeUint8(0)
        var symtab_name = data_name + 6
        shstrtab.writeString(".symtab")
        shstrtab.writeUint8(0)
        var strtab_name = symtab_name + 8
        shstrtab.writeString(".strtab")
        shstrtab.writeUint8(0)
        var shstrtab_name = strtab_name + 8
        shstrtab.writeString(".shstrtab")
        shstrtab.writeUint8(0)
        var shstrtab_size = shstrtab.length()

        /* ---------------- 6) 文件布局 ---------------- */
        var text_size = this.code.emitter.length()
        var rodata_size = this.code.dataEmitter.length()
        var rela_size = relocation_offsets.length * 24
        var symtab_size = symbol_names.length * 24
        var text_offset = 64
        var rela_offset = text_offset + align_up(text_size, 16)
        var rodata_offset = rela_offset + rela_size
        var data_offset = rodata_offset + align_up(rodata_size, 16)
        var symtab_offset = data_offset + data_size
        var strtab_offset = symtab_offset + symtab_size
        var shstrtab_offset = strtab_offset + strtab_size
        var section_header_offset = align_up(shstrtab_offset + shstrtab_size, 8)
        var file_total = section_header_offset + 8 * 64

        /* ---------------- 7) 写文件 ---------------- */
        var out = new PeBuffer()
        /* ELF 头 */
        out.writeU8(0x7F)
        out.writeU8(0x45)
        out.writeU8(0x4C)
        out.writeU8(0x46)
        out.writeU8(2)
        out.writeU8(1)
        out.writeU8(1)
        out.writeZeros(9)
        out.writeU16(1)                  /* e_type = ET_REL */
        out.writeU16(62)                 /* e_machine = EM_X86_64 */
        out.writeU32(1)                  /* e_version */
        out.writeU64(0)                  /* e_entry：目标文件恒为 0 */
        out.writeU64(0)                  /* e_phoff：没有程序头 */
        out.writeU64(section_header_offset)
        out.writeU32(0)                  /* e_flags */
        out.writeU16(64)                 /* e_ehsize */
        out.writeU16(0)                  /* e_phentsize */
        out.writeU16(0)                  /* e_phnum */
        out.writeU16(64)                 /* e_shentsize */
        out.writeU16(8)                  /* e_shnum：NULL + 7 个节 */
        out.writeU16(ELF_OBJ_SHSTRTAB)   /* e_shstrndx */

        /* .text */
        out.fillTo(text_offset)
        out.writeBytesSequence(this.code.emitter.bytes())
        /* .rela.text */
        out.fillTo(rela_offset)
        var rela_index = 0
        while rela_index < relocation_offsets.length {
            out.writeU64(relocation_offsets[rela_index])
            out.writeU64((relocation_symbols[rela_index] << 32) | 2)
            out.writeU64(-4)
            rela_index += 1
        }
        /* .rodata */
        out.fillTo(rodata_offset)
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        /* .data */
        out.fillTo(data_offset)
        data_index = 0
        while data_index < global_names.length {
            out.writeU64(this.code.globalInitials[global_names[data_index]])
            data_index += 1
        }
        /* .symtab */
        out.fillTo(symtab_offset)
        var symbol_index = 0
        while symbol_index < symbol_names.length {
            out.writeU32(name_offsets[symbol_index])
            out.writeU8((ELF_BIND_GLOBAL << 4) | symbol_types[symbol_index])
            out.writeU8(0)
            out.writeU16(symbol_sections[symbol_index])
            out.writeU64(symbol_values[symbol_index])
            out.writeU64(0)
            symbol_index += 1
        }
        /* .strtab / .shstrtab */
        out.fillTo(strtab_offset)
        out.writeBytesSequence(strtab.bytes())
        out.fillTo(shstrtab_offset)
        out.writeBytesSequence(shstrtab.bytes())

        /* 节头表：第 0 项为全 0 的 NULL 节 */
        out.fillTo(section_header_offset)
        write_elf_object_section(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        write_elf_object_section(out, text_name, 1, 0x6, text_offset, text_size,
                                 0, 0, 16, 0)
        write_elf_object_section(out, rela_name, 4, 0, rela_offset, rela_size,
                                 ELF_OBJ_SYMTAB, ELF_OBJ_TEXT, 8, 24)
        write_elf_object_section(out, rodata_name, 1, 0x2, rodata_offset, rodata_size,
                                 0, 0, 16, 0)
        write_elf_object_section(out, data_name, 1, 0x3, data_offset, data_size,
                                 0, 0, 16, 0)
        write_elf_object_section(out, symtab_name, 2, 0, symtab_offset, symtab_size,
                                 ELF_OBJ_STRTAB, 1, 8, 24)
        write_elf_object_section(out, strtab_name, 3, 0, strtab_offset, strtab_size,
                                 0, 0, 1, 0)
        write_elf_object_section(out, shstrtab_name, 3, 0, shstrtab_offset, shstrtab_size,
                                 0, 0, 1, 0)
        out.fillTo(file_total)

        fs.write_bytes(path, out.data)
        return true
    }

    /* 登记一个符号（同名只登记一次）。 */
    addSymbol(name: string, section: int, symbol_type: int, value: int,
              symbol_names: Vector<string>, symbol_sections: Vector<int>,
              symbol_types: Vector<int>, symbol_values: Vector<int>,
              symbol_index_of: Map<string, int>) {
        if symbol_index_of.has(name) {
            return
        }
        symbol_index_of.set(name, symbol_names.length)
        symbol_names.push(name)
        symbol_sections.push(section)
        symbol_types.push(symbol_type)
        symbol_values.push(value)
    }
}

/* ELF64 节头（64 字节）。 */
export function write_elf_object_section(out: PeBuffer, name_offset: int, section_type: int,
                                  flags: int, offset: int, size: int,
                                  link: int, info: int, addralign: int,
                                  entsize: int) {
    out.writeU32(name_offset)
    out.writeU32(section_type)
    out.writeU64(flags)
    out.writeU64(0)
    out.writeU64(offset)
    out.writeU64(size)
    out.writeU32(link)
    out.writeU32(info)
    out.writeU64(addralign)
    out.writeU64(entsize)
}
