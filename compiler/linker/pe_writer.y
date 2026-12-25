// ============================================================================
// compiler / linker —— PE32+ 可执行文件写出
//
// 直接生成 Windows x64 控制台可执行文件（固定基址 0x140000000，无重定位）：
//   .text   代码（函数 + 入口桩）
//   .rdata  字符串常量
//   .idata  导入表（ILT / IAT / hint-name / DLL 名）
//
// 不经过"COFF 目标文件 + 链接器"两步，是因为第一版只做单文件可执行；
// 后续加入多单元与静态库时会复用同一套节布局与导入表构造逻辑。
//
// 关键点：
//   * 所有跨节引用（call 函数 / lea 数据 / call IAT）都在布局完成后回填 rel32；
//   * 导入项按 DLL 分组，组内保持源码引用顺序，保证产物可复现。
// ============================================================================

import "backend" { FixupKind }
import "backend/x86" { ImportTable, X64CodeGenerator }
import "semantic" { ModuleLoader, align_up }

import "fs"

/* 小端写入辅助（Buffer 只提供大端写接口） */
export class PeBuffer {
    var data: Buffer
    var position: int = 0

    init() {
        this.data = new Buffer()
        this.position = 0
    }

    writeU8(value: int) {
        this.data.writeUint8(value & 255)
        this.position += 1
    }

    writeU16(value: int) {
        this.writeU8(value & 255)
        this.writeU8((value >> 8) & 255)
    }

    writeU32(value: int) {
        this.writeU8(value & 255)
        this.writeU8((value >> 8) & 255)
        this.writeU8((value >> 16) & 255)
        this.writeU8((value >> 24) & 255)
    }

    writeU64(value: int) {
        this.writeU32(value & 0xFFFFFFFF)
        this.writeU32((value >> 32) & 0xFFFFFFFF)
    }

    writeZeros(count: int) {
        var index = 0
        while index < count {
            this.writeU8(0)
            index += 1
        }
    }

    writeBytesSequence(bytes: byte[]) {
        var index = 0
        while index < bytes.length {
            this.writeU8(bytes[index])
            index += 1
        }
    }

    writeAscii(text: string) {
        var index = 0
        while index < text.length {
            this.writeU8(text.charCodeAt(index))
            index += 1
        }
    }

    writeAsciiZ(text: string) {
        this.writeAscii(text)
        this.writeU8(0)
    }

    alignTo(alignment: int) {
        while this.position % alignment != 0 {
            this.writeU8(0)
        }
    }

    /* 补齐到绝对位置：各节的文件偏移必须与节表声明严格一致，
     * 否则（例如空 .rdata）后续节的数据会写到错误的偏移上，加载器直接拒绝。 */
    fillTo(target: int) {
        while this.position < target {
            this.writeU8(0)
        }
    }

    size(): int {
        return this.position
    }
}

export class PeWriter {
    var code: X64CodeGenerator
    var entryOffset: int = 0
    var imageBase: int = 0x140000000
    var sectionAlignment: int = 0x1000
    var fileAlignment: int = 0x200

    init(code: X64CodeGenerator, entry_offset: int) {
        this.code = code
        this.entryOffset = entry_offset
    }

    /* 收集导入名（按首次引用顺序去重）。
     * 用 Map 去重而不是 Vector.contains：Vector 的 contains 走泛型擦除比较，
     * 对字符串是"比指针"，同一 DLL 名会被重复收录，导入表会膨胀成几千项。 */
    collectImports(): Vector<string> {
        var names: Vector<string> = []
        var seen: Map<string, bool> = new Map<string, bool>()
        for fixup in this.code.emitter.fixups {
            if fixup.kind != FixupKind.FkImport {
                continue
            }
            if !seen.has(fixup.name) {
                seen.set(fixup.name, true)
                names.push(fixup.name)
            }
        }
        return names
    }

    collectDlls(import_names: Vector<string>): Vector<string> {
        var dlls: Vector<string> = []
        var seen: Map<string, bool> = new Map<string, bool>()
        for name in import_names {
            var dll = ImportTable.dllOf(name)
            if dll.length > 0 && !seen.has(dll) {
                seen.set(dll, true)
                dlls.push(dll)
            }
        }
        return dlls
    }

    countImportsOfDll(import_names: Vector<string>, dll: string): int {
        var count = 0
        for name in import_names {
            if ImportTable.dllOf(name) == dll {
                count += 1
            }
        }
        return count
    }

    /* 生成可执行文件；成功返回 true。 */
    writeExecutable(path: string): bool {
        var import_names = this.collectImports()
        var dlls = this.collectDlls(import_names)

        /* ---------------- 1) .idata 内部布局 ---------------- */
        var descriptor_bytes = (dlls.length + 1) * 20
        var cursor = descriptor_bytes
        var ilt_offsets: Vector<int> = []
        var iat_offsets: Vector<int> = []
        var iat_item_offsets: Map<string, int> = new Map<string, int>()
        var hint_name_offsets: Map<string, int> = new Map<string, int>()
        var dll_index = 0
        while dll_index < dlls.length {
            var dll = dlls[dll_index]
            var count = this.countImportsOfDll(import_names, dll)
            ilt_offsets.push(cursor)
            cursor += (count + 1) * 8
            iat_offsets.push(cursor)
            var iat_base = cursor
            cursor += (count + 1) * 8
            var index_in_dll = 0
            for name in import_names {
                if ImportTable.dllOf(name) != dll {
                    continue
                }
                iat_item_offsets.set(name, iat_base + index_in_dll * 8)
                hint_name_offsets.set(name, cursor)
                cursor += 2 + name.length + 1
                index_in_dll += 1
            }
            dll_index += 1
        }
        var dll_name_offsets: Vector<int> = []
        dll_index = 0
        while dll_index < dlls.length {
            dll_name_offsets.push(cursor)
            cursor += dlls[dll_index].length + 1
            dll_index += 1
        }
        var idata_size = align_up(cursor, 8)

        /* ---------------- 1.5) 全局变量 .data 布局 ---------------- */
        /* 按名字排序分配偏移，保证产物可复现；每个全局占 8 字节。 */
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

        /* ---------------- 2) 节大小与 RVA ---------------- */
        var text_size = this.code.emitter.length()
        var rdata_size = this.code.dataEmitter.length()
        var headers_size = align_up(0x80 + 4 + 20 + 240 + 4 * 40, this.fileAlignment)
        var text_rva = align_up(headers_size, this.sectionAlignment)
        var text_raw_size = align_up(text_size, this.fileAlignment)
        var rdata_rva = align_up(text_rva + text_raw_size, this.sectionAlignment)
        var rdata_raw_size = align_up(rdata_size, this.fileAlignment)
        /* 空 .rdata 也要占一个文件对齐块：否则它的 PointerToRawData 会与 .idata
         * 重叠，Windows 加载器会以"格式无效"拒绝整个映像。 */
        if rdata_raw_size == 0 {
            rdata_raw_size = this.fileAlignment
        }
        /* 每个节至少要占一个 SectionAlignment：否则空 .rdata 会让 .idata 与它
         * 落在同一个 RVA（加载器会以"格式无效"拒绝整个映像）。 */
        var data_rva = align_up(rdata_rva + rdata_raw_size, this.sectionAlignment)
        var data_raw_size = align_up(data_size, this.fileAlignment)
        if data_raw_size == 0 {
            data_raw_size = this.fileAlignment
        }
        var idata_rva = align_up(data_rva + data_raw_size, this.sectionAlignment)
        if idata_rva <= data_rva {
            idata_rva = data_rva + this.sectionAlignment
        }
        var idata_raw_size = align_up(idata_size, this.fileAlignment)
        var image_size = align_up(idata_rva + idata_raw_size, this.sectionAlignment)
        var text_file_offset = headers_size
        var rdata_file_offset = text_file_offset + text_raw_size
        var data_file_offset = rdata_file_offset + rdata_raw_size
        var idata_file_offset = data_file_offset + data_raw_size

        /* ---------------- 3) 回填跨节引用 ---------------- */
        for fixup in this.code.emitter.fixups {
            var target = 0
            if fixup.kind == FixupKind.FkFunction {
                if !this.code.functionOffsets.has(fixup.name) {
                    this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                                 "L0001", "未定义的函数符号 '" + fixup.name + "'")
                    return false
                }
                target = text_rva + this.code.functionOffsets[fixup.name]
            } else if fixup.kind == FixupKind.FkData {
                var data_offset = this.code.dataEmitter.labelOffset(fixup.name)
                if data_offset < 0 {
                    this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                                 "L0002", "未定义的数据标签 '" + fixup.name + "'")
                    return false
                }
                target = rdata_rva + data_offset
            } else if fixup.kind == FixupKind.FkGlobal {
                if !global_offsets.has(fixup.name) {
                    this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                                 "L0004", "未登记的全局变量 '" + fixup.name + "'")
                    return false
                }
                target = data_rva + global_offsets[fixup.name]
            } else if fixup.kind == FixupKind.FkImport {
                if !iat_item_offsets.has(fixup.name) {
                    this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                                 "L0003", "未配置的导入 '" + fixup.name + "'")
                    return false
                }
                target = idata_rva + iat_item_offsets[fixup.name]
            } else if fixup.kind == FixupKind.FkExternal {
                this.code.context.bag.error(this.code.context.currentSource, 0, 0,
                                             "L0005", "外部符号 '" + fixup.name +
                                             "' 需要链接器解析（请改用 --emit=obj）")
                return false
            } else {
                continue
            }
            var absolute = text_rva + fixup.position
            var relative = target - (absolute + 4)
            this.code.emitter.patchInt32(fixup.position, relative)
        }

        /* ---------------- 4) 构造 .data 内容 ---------------- */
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

        /* ---------------- 4) 构造 .idata 内容 ---------------- */
        var idata = new Buffer()
        idata.resize(idata_size)
        /* 描述符 */
        dll_index = 0
        while dll_index < dlls.length {
            var dll = dlls[dll_index]
            var descriptor_offset = dll_index * 20
            write_u32le(idata, descriptor_offset + 0, idata_rva + ilt_offsets[dll_index])
            write_u32le(idata, descriptor_offset + 4, 0)
            write_u32le(idata, descriptor_offset + 8, 0)
            write_u32le(idata, descriptor_offset + 12, idata_rva + dll_name_offsets[dll_index])
            write_u32le(idata, descriptor_offset + 16, idata_rva + iat_offsets[dll_index])
            dll_index += 1
        }
        /* ILT 与 IAT */
        dll_index = 0
        while dll_index < dlls.length {
            var dll_name = dlls[dll_index]
            var index_in_dll = 0
            for name in import_names {
                if ImportTable.dllOf(name) != dll_name {
                    continue
                }
                var hint_rva = idata_rva + hint_name_offsets[name]
                write_u64le(idata, ilt_offsets[dll_index] + index_in_dll * 8, hint_rva)
                write_u64le(idata, iat_offsets[dll_index] + index_in_dll * 8, hint_rva)
                index_in_dll += 1
            }
            dll_index += 1
        }
        /* hint/name 与 DLL 名 */
        for name in import_names {
            var hint_offset = hint_name_offsets[name]
            write_u16le(idata, hint_offset, 0)
            write_ascii_into(idata, hint_offset + 2, name)
        }
        dll_index = 0
        while dll_index < dlls.length {
            write_ascii_into(idata, dll_name_offsets[dll_index], dlls[dll_index])
            dll_index += 1
        }

        /* ---------------- 5) 写文件 ---------------- */
        var out = new PeBuffer()
        /* DOS 头 */
        out.writeU8(0x4D)
        out.writeU8(0x5A)
        out.writeZeros(0x3A)
        out.writeU32(0x80)
        out.writeZeros(0x80 - 0x40)
        /* PE 签名 */
        out.writeU8(0x50)
        out.writeU8(0x45)
        out.writeU8(0)
        out.writeU8(0)
        /* COFF 头 */
        out.writeU16(0x8664)
        out.writeU16(4)
        out.writeU32(0)
        out.writeU32(0)
        out.writeU32(0)
        out.writeU16(240)
        out.writeU16(0x0022)
        /* 可选头（PE32+） */
        out.writeU16(0x20B)
        out.writeU8(1)
        out.writeU8(0)
        out.writeU32(text_raw_size)
        out.writeU32(rdata_raw_size + data_raw_size + idata_raw_size)
        out.writeU32(0)
        out.writeU32(text_rva + this.entryOffset)
        out.writeU32(text_rva)
        out.writeU64(this.imageBase)
        out.writeU32(this.sectionAlignment)
        out.writeU32(this.fileAlignment)
        out.writeU16(6)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU16(6)
        out.writeU16(0)
        out.writeU32(0)
        out.writeU32(image_size)
        out.writeU32(headers_size)
        out.writeU32(0)
        out.writeU16(3)
        out.writeU16(0)
        out.writeU64(0x100000)
        out.writeU64(0x1000)
        out.writeU64(0x100000)
        out.writeU64(0x1000)
        out.writeU32(0)
        out.writeU32(16)
        /* 数据目录：16 项 */
        out.writeU32(0)
        out.writeU32(0)
        out.writeU32(idata_rva)
        out.writeU32(descriptor_bytes)
        var directory_index = 2
        while directory_index < 16 {
            out.writeU32(0)
            out.writeU32(0)
            directory_index += 1
        }
        /* 节表 */
        write_section_header(out, ".text", text_size, text_rva, text_raw_size,
                             text_file_offset, 0x60000020)
        write_section_header(out, ".rdata", rdata_size, rdata_rva, rdata_raw_size,
                             rdata_file_offset, 0x40000040)
        write_section_header(out, ".data", data_size, data_rva, data_raw_size,
                             data_file_offset, 0xC0000040)
        write_section_header(out, ".idata", idata_size, idata_rva, idata_raw_size,
                             idata_file_offset, 0xC0000040)
        /* 头部补齐到 headers_size，然后严格按节表偏移写各节 */
        out.fillTo(headers_size)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.fillTo(text_file_offset + text_raw_size)
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        out.fillTo(rdata_file_offset + rdata_raw_size)
        out.writeBytesSequence(data.bytes())
        out.fillTo(data_file_offset + data_raw_size)
        out.writeBytesSequence(idata.bytes())
        out.fillTo(idata_file_offset + idata_raw_size)
        fs.write_bytes(path, out.data)
        return true
    }
}

export function write_section_header(out: PeBuffer, name: string, virtual_size: int,
                             virtual_address: int, raw_size: int, raw_offset: int,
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
    out.writeU32(virtual_size)
    out.writeU32(virtual_address)
    out.writeU32(raw_size)
    out.writeU32(raw_offset)
    out.writeU32(0)
    out.writeU32(0)
    out.writeU16(0)
    out.writeU16(0)
    out.writeU32(characteristics)
}

export function write_u16le(buffer: Buffer, offset: int, value: int) {
    buffer.setUint8(offset, value & 255)
    buffer.setUint8(offset + 1, (value >> 8) & 255)
}

export function write_u32le(buffer: Buffer, offset: int, value: int) {
    buffer.setUint8(offset, value & 255)
    buffer.setUint8(offset + 1, (value >> 8) & 255)
    buffer.setUint8(offset + 2, (value >> 16) & 255)
    buffer.setUint8(offset + 3, (value >> 24) & 255)
}

export function write_u64le(buffer: Buffer, offset: int, value: int) {
    write_u32le(buffer, offset, value & 0xFFFFFFFF)
    write_u32le(buffer, offset + 4, (value >> 32) & 0xFFFFFFFF)
}

export function write_ascii_into(buffer: Buffer, offset: int, text: string) {
    var index = 0
    while index < text.length {
        buffer.setUint8(offset + index, text.charCodeAt(index))
        index += 1
    }
    buffer.setUint8(offset + text.length, 0)
}
