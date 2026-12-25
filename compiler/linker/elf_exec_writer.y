// ============================================================================
// compiler / linker —— ELF64 可执行文件写出（x86-64 Linux）
//
// 与 PE 写出器的关系：
//   两者共用同一份机器码（X64CodeGenerator 的 .text/.rdata/.data），
//   只是容器格式与入口桩不同：
//     PE   → 入口 call main; mov ecx,eax; call ExitProcess（导入 kernel32）
//     ELF  → 入口 call main; mov edi,eax; mov eax,60; syscall（exit 系统调用）
//
// 布局（单 PT_LOAD，R＋W＋X，基址 0x400000）：
//   ELF 头(64) + 程序头(56) + 对齐填充 + _start 桩 + .text + .rodata + .data
//   + .shstrtab + 节头表（不加载，仅供 readelf/objdump 识别）
//
// 限制：不解析外部导入（ELF 版程序不能引用 msvcrt/kernel32 符号）；
//       需要 libc 的场景请用目标文件 + 系统链接器。
// ============================================================================

import "backend" { FixupKind }
import "backend/x86" { X64CodeGenerator }
import "semantic" { ModuleLoader, align_up }

import "fs"

export class Elf64ExecWriter {
    var code: X64CodeGenerator
    var imageBase: int = 0x400000

    init(code: X64CodeGenerator) {
        this.code = code
    }

    /* 生成可执行文件；成功返回 true。 */
    write(path: string): bool {
        /* 1) 全局变量布局（与 PE 相同规则：按名字排序，每个 8 字节） */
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

        /* 2) 段布局 */
        var header_size = 64 + 56
        var start_offset = align_up(header_size, 16)
        var start_size = 16
        var text_offset = start_offset + start_size
        var text_size = this.code.emitter.length()
        var rodata_offset = text_offset + text_size
        var rodata_size = this.code.dataEmitter.length()
        var data_offset = rodata_offset + rodata_size
        var load_end = data_offset + data_size
        var image_size = align_up(load_end, 0x1000)

        /* 节名字符串表：用 Buffer 逐字节构造（旧编译器的字符串转义不支持 \0，
         * 直接写 \0 会变成字符 '0'，导致节名错乱）。 */
        var section_names = new Buffer()
        section_names.writeUint8(0)
        section_names.writeString(".text")
        section_names.writeUint8(0)
        section_names.writeString(".rodata")
        section_names.writeUint8(0)
        section_names.writeString(".data")
        section_names.writeUint8(0)
        section_names.writeString(".shstrtab")
        section_names.writeUint8(0)
        var shstrtab_offset = load_end
        var shstrtab_size = section_names.length()
        var section_header_offset = align_up(shstrtab_offset + shstrtab_size, 8)
        var section_header_size = 5 * 64
        var file_total = section_header_offset + section_header_size

        /* 3) 回填 rel32：目标 = 段内地址 + 基址 */
        for fixup in this.code.emitter.fixups {
            var target = 0
            if fixup.kind == FixupKind.FkFunction {
                if !this.code.functionOffsets.has(fixup.name) {
                    this.fail("未定义的函数符号 '" + fixup.name + "'")
                    return false
                }
                target = this.imageBase + text_offset + this.code.functionOffsets[fixup.name]
            } else if fixup.kind == FixupKind.FkData {
                var label_offset = this.code.dataEmitter.labelOffset(fixup.name)
                if label_offset < 0 {
                    this.fail("未定义的数据标签 '" + fixup.name + "'")
                    return false
                }
                target = this.imageBase + rodata_offset + label_offset
            } else if fixup.kind == FixupKind.FkGlobal {
                if !global_offsets.has(fixup.name) {
                    this.fail("未登记的全局变量 '" + fixup.name + "'")
                    return false
                }
                target = this.imageBase + data_offset + global_offsets[fixup.name]
            } else if fixup.kind == FixupKind.FkImport {
                this.fail("ELF 可执行不支持外部导入 '" + fixup.name + "'（请改用 --emit=obj）")
                return false
            } else if fixup.kind == FixupKind.FkExternal {
                this.fail("外部符号 '" + fixup.name + "' 需要链接器解析（请改用 --emit=obj）")
                return false
            } else {
                continue
            }
            var field_address = this.imageBase + text_offset + fixup.position
            this.code.emitter.patchInt32(fixup.position, target - (field_address + 4))
        }

        /* 4) 入口桩：call main; mov edi,eax; mov eax,60; syscall */
        if !this.code.functionOffsets.has("_YI_F_main") {
            this.fail("找不到入口函数 _YI_F_main")
            return false
        }
        var start = new Buffer()
        start.resize(start_size)
        var main_address = this.imageBase + text_offset + this.code.functionOffsets["_YI_F_main"]
        var call_relative = main_address - (this.imageBase + start_offset + 5)
        start.setUint8(0, 0xE8)
        write_u32le(start, 1, call_relative)
        start.setUint8(5, 0x89)
        start.setUint8(6, 0xC7)
        start.setUint8(7, 0xB8)
        write_u32le(start, 8, 60)
        start.setUint8(12, 0x0F)
        start.setUint8(13, 0x05)

        /* 5) 写文件 */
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
        out.writeU16(2)
        out.writeU16(62)
        out.writeU32(1)
        out.writeU64(this.imageBase + start_offset)
        out.writeU64(64)
        out.writeU64(section_header_offset)
        out.writeU32(0)
        out.writeU16(64)
        out.writeU16(56)
        out.writeU16(1)
        out.writeU16(64)
        out.writeU16(5)
        out.writeU16(4)
        /* 程序头：单 PT_LOAD */
        out.writeU32(1)
        out.writeU32(7)
        out.writeU64(0)
        out.writeU64(this.imageBase)
        out.writeU64(this.imageBase)
        out.writeU64(load_end)
        out.writeU64(image_size)
        out.writeU64(0x1000)
        /* 各段 */
        out.fillTo(start_offset)
        out.writeBytesSequence(start.bytes())
        out.writeBytesSequence(this.code.emitter.bytes())
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        var data = new Buffer()
        data.resize(data_size)
        var data_index = 0
        while data_index < global_names.length {
            var initial_value = 0
            if this.code.globalInitials.has(global_names[data_index]) {
                initial_value = this.code.globalInitials[global_names[data_index]]
            }
            write_u64le(data, data_index * 8, initial_value)
            data_index += 1
        }
        out.writeBytesSequence(data.bytes())
        /* 节名字符串表 */
        out.fillTo(shstrtab_offset)
        out.writeBytesSequence(section_names.bytes())
        /* 节头表 */
        out.fillTo(section_header_offset)
        this.write_null_section(out)
        this.write_section(out, 1, 1, 6, this.imageBase + start_offset, start_offset,
                           start_size + text_size, 0, 0, 16, 0)
        this.write_section(out, 7, 1, 2, this.imageBase + rodata_offset, rodata_offset,
                           rodata_size, 0, 0, 16, 0)
        this.write_section(out, 15, 1, 3, this.imageBase + data_offset, data_offset,
                           data_size, 0, 0, 8, 0)
        this.write_section(out, 21, 3, 0, 0, shstrtab_offset, shstrtab_size, 0, 0, 1, 0)
        out.fillTo(file_total)
        fs.write_bytes(path, out.data)
        return true
    }

    write_null_section(out: PeBuffer) {
        out.writeZeros(64)
    }

    /* ELF64 节头：name/type/flags/addr/offset/size/link/info/align/entsize */
    write_section(out: PeBuffer, name_offset: int, section_type: int, flags: int,
                  address: int, offset: int, size: int, link: int, info: int,
                  alignment: int, entry_size: int) {
        out.writeU32(name_offset)
        out.writeU32(section_type)
        out.writeU64(flags)
        out.writeU64(address)
        out.writeU64(offset)
        out.writeU64(size)
        out.writeU32(link)
        out.writeU32(info)
        out.writeU64(alignment)
        out.writeU64(entry_size)
    }

    fail(message: string) {
        this.code.context.bag.error(this.code.context.currentSource, 0, 0, "L0020", message)
    }
}
