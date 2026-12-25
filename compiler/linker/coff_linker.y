// ============================================================================
// compiler / linker —— COFF 目标文件读取 + 静态库链接（x86-64）
//
// 为什么需要：
//   语言允许 `extern function` 声明 C 函数，并允许 y.mod 通过 `clibs` 指定
//   C 静态库（.a / .lib / .o）。可执行文件路径原本是"单模块直接生成 PE"，
//   无法解析这类外部符号；这里补上真正的目标文件链接：
//     * 读入编译器自己产出的目标文件（CoffWriter）与外部 C 目标文件/静态库；
//     * 按 .text / .rdata / .data 分桶布局，解析全局符号；
//     * 应用 x86-64 重定位（REL32 / ADDR64 / ADDR32 / ADDR32NB / SECREL）；
//     * 系统 DLL 导入仍然走 ImportTable，需要间接调用的符号生成跳转桩；
//     * 最后写 PE32+ 可执行文件。
//
// 载入策略：静态库按"需要才拉成员"处理（与常规链接器一致），
// 避免把没用到的成员拉进来后又要求解析它们引用的符号。
// ============================================================================

import "backend/x86" { ImportTable }
import "common" { DiagnosticSink }
import "semantic" { align_up }

import "fs"

/* ---------------------------------------------------------------- 数据结构 */

export class LinkRelocation {
    /* 重定位位置（相对所在节起始） */
    var offset: int = 0
    /* 符号表下标（含辅助符号，与 COFF 一致） */
    var symbolIndex: int = 0
    /* IMAGE_REL_AMD64_* 类型 */
    var relType: int = 0

    init() {
        this.offset = 0
        this.symbolIndex = 0
        this.relType = 0
    }
}

export class LinkSection {
    var name: string = ""
    var characteristics: int = 0
    var data: Buffer
    var relocations: Vector<LinkRelocation> = []
    /* 目标节大小（未初始化节只用 virtualSize） */
    var rawSize: int = 0
    var virtualSize: int = 0
    /* 分桶：0=.text 1=.rdata 2=.data -1=不参与 */
    var bucket: int = -1
    /* 节在桶内的偏移 */
    var bucketOffset: int = 0
    /* 最终 RVA */
    var rva: int = 0

    init() {
        this.name = ""
        this.characteristics = 0
        this.data = nil
        this.relocations = []
        this.rawSize = 0
        this.virtualSize = 0
        this.bucket = -1
        this.bucketOffset = 0
        this.rva = 0
    }

    /* 节的字节数：已初始化节看 rawSize，未初始化节（.bss）看 virtualSize */
    bytes(): int {
        if this.rawSize > 0 {
            return this.rawSize
        }
        return this.virtualSize
    }
}

export class LinkSymbol {
    var name: string = ""
    var value: int = 0
    /* 1 起的节号；0=未定义；-1=绝对值 */
    var sectionNumber: int = 0
    var storageClass: int = 0

    init() {
        this.name = ""
        this.value = 0
        this.sectionNumber = 0
        this.storageClass = 0
    }
}

export class LinkImage {
    var path: string = ""
    var sections: Vector<LinkSection> = []
    var symbols: Vector<LinkSymbol> = []
    /* 归档成员被"按需"拉起时为 true */
    var included: bool = false

    init(image_path: string) {
        this.path = image_path
        this.sections = []
        this.symbols = []
        this.included = false
    }
}

/* ---------------------------------------------------------------- 小工具 */

/* COFF 里的节号是 i16：负值表示绝对/调试符号。 */
export function link_signed16(value: int): int {
    if value >= 0x8000 {
        return value - 0x10000
    }
    return value
}

/* 去掉首尾空白的十进制解析（归档头里的长度字段）。 */
export function link_parse_dec(text: string): int {
    var out = 0
    var index = 0
    while index < text.length {
        var code = text.charCodeAt(index)
        if code >= '0' && code <= '9' {
            out = out * 10 + (code - 48)
        } else if out > 0 {
            break
        }
        index += 1
    }
    return out
}

/* 节名：8 字节内联；以 '/' 开头时后 7 字节是字符串表偏移。 */
export function link_section_name(bytes: Buffer, header_offset: int, string_table: int): string {
    var first = bytes.getUint8(header_offset)
    if first == '/' {
        var offset = link_parse_dec(bytes.textAt(header_offset + 1, 7))
        if string_table > 0 && string_table + offset < bytes.length() {
            return link_cstring(bytes, string_table + offset)
        }
        return ""
    }
    var length = 0
    while length < 8 {
        if bytes.getUint8(header_offset + length) == 0 {
            break
        }
        length += 1
    }
    if length == 0 {
        return ""
    }
    return bytes.textAt(header_offset, length)
}

export function link_cstring(bytes: Buffer, offset: int): string {
    var length = 0
    while offset + length < bytes.length() {
        if bytes.getUint8(offset + length) == 0 {
            break
        }
        length += 1
    }
    if length == 0 {
        return ""
    }
    return bytes.textAt(offset, length)
}

/* 符号名：前 4 字节为 0 表示长名（后 4 字节是字符串表偏移）。 */
export function link_symbol_name(bytes: Buffer, symbol_offset: int, string_table: int): string {
    if bytes.getUint32(symbol_offset) == 0 {
        var offset = bytes.getUint32(symbol_offset + 4)
        if string_table > 0 && string_table + offset < bytes.length() {
            return link_cstring(bytes, string_table + offset)
        }
        return ""
    }
    var length = 0
    while length < 8 {
        if bytes.getUint8(symbol_offset + length) == 0 {
            break
        }
        length += 1
    }
    if length == 0 {
        return ""
    }
    return bytes.textAt(symbol_offset, length)
}

/* ---------------------------------------------------------------- 读取目标文件 */

/* 从 bytes 的 base 处解析一个 COFF 目标文件（归档成员用 base>0）。 */
export function link_parse_coff(bytes: Buffer, base: int, image_path: string): LinkImage {
    if bytes == nil || base + 20 > bytes.length() {
        return nil
    }
    if bytes.getUint16(base) != 0x8664 {
        return nil
    }
    var image = new LinkImage(image_path)
    var section_count = bytes.getUint16(base + 2)
    var symbol_pointer = bytes.getUint32(base + 8)
    var symbol_count = bytes.getUint32(base + 12)
    var optional_size = bytes.getUint16(base + 16)
    var string_table = 0
    if symbol_pointer > 0 && symbol_count > 0 {
        string_table = base + symbol_pointer + symbol_count * 18
    }
    /* 符号表（辅助符号用空壳占位，保持重定位里的下标对齐） */
    var index = 0
    while index < symbol_count {
        var offset = base + symbol_pointer + index * 18
        var symbol = new LinkSymbol()
        var aux = 0
        if offset + 18 <= bytes.length() {
            symbol.name = link_symbol_name(bytes, offset, string_table)
            symbol.value = bytes.getUint32(offset + 8)
            symbol.sectionNumber = link_signed16(bytes.getUint16(offset + 12))
            symbol.storageClass = bytes.getUint8(offset + 16)
            aux = bytes.getUint8(offset + 17)
        }
        image.symbols.push(symbol)
        /* 辅助符号占位：重定位里的下标是按原始符号表（含辅助项）计数的 */
        var extra = 0
        while extra < aux {
            image.symbols.push(new LinkSymbol())
            extra += 1
        }
        index += 1 + aux
    }
    /* 节表 */
    var section_index = 1
    while section_index <= section_count {
        var header = base + 20 + optional_size + (section_index - 1) * 40
        if header + 40 > bytes.length() {
            break
        }
        var section = new LinkSection()
        section.name = link_section_name(bytes, header, string_table)
        section.virtualSize = bytes.getUint32(header + 8)
        section.rawSize = bytes.getUint32(header + 16)
        var raw_pointer = bytes.getUint32(header + 20)
        var relocation_pointer = bytes.getUint32(header + 24)
        var relocation_count = bytes.getUint16(header + 32)
        section.characteristics = bytes.getUint32(header + 36)
        if section.rawSize > 0 && raw_pointer > 0 &&
           base + raw_pointer + section.rawSize <= bytes.length() {
            var data = new Buffer()
            data.appendBytes(bytes, base + raw_pointer, section.rawSize)
            section.data = data
        }
        var relocation_index = 0
        while relocation_index < relocation_count && relocation_pointer > 0 {
            var offset = base + relocation_pointer + relocation_index * 10
            if offset + 10 > bytes.length() {
                break
            }
            var relocation = new LinkRelocation()
            relocation.offset = bytes.getUint32(offset)
            relocation.symbolIndex = bytes.getUint32(offset + 4)
            relocation.relType = bytes.getUint16(offset + 8)
            section.relocations.push(relocation)
            relocation_index += 1
        }
        image.sections.push(section)
        section_index += 1
    }
    return image
}

export function link_read_object(path: string): LinkImage {
    var bytes = fs.read_bytes(path)
    if bytes == nil {
        return nil
    }
    var image = link_parse_coff(bytes, 0, path)
    return image
}

/* 归档（.a / .lib）：返回全部成员镜像；符号表成员（"/"、"//"）跳过。 */
export function link_read_archive(path: string): Vector<LinkImage> {
    var out: Vector<LinkImage> = []
    var bytes = fs.read_bytes(path)
    if bytes == nil || bytes.length() < 8 {
        return out
    }
    if bytes.textAt(0, 7) != "!<arch>" {
        return out
    }
    var at = 8
    while at + 60 <= bytes.length() {
        var header = bytes.textAt(at, 60)
        var member_name = header.substring(0, 16).trim()
        var member_size = link_parse_dec(header.substring(48, 10))
        var data_at = at + 60
        if member_name.endsWith("/") && member_name.length > 1 {
            member_name = member_name.substring(0, member_name.length - 1)
        }
        /* 符号索引成员与长名表：不参与链接 */
        if member_name.length > 0 && member_name != "/" && member_name != "//" &&
           member_size > 0 && data_at + member_size <= bytes.length() {
            /* 导入库成员（xxx.dll）需要解析 .idata$ 节，当前不支持 */
            if !member_name.endsWith(".dll") {
                var member = link_parse_coff(bytes, data_at, path + "(" + member_name + ")")
                if member != nil && member.sections.length > 0 {
                    out.push(member)
                }
            }
        }
        at = data_at + member_size
        if member_size % 2 != 0 {
            at += 1
        }
    }
    return out
}

/* ---------------------------------------------------------------- 链接器 */

export class CoffLinker {
    var bag: DiagnosticSink
    var verbose: bool = false
    /* 参与布局的镜像；第 0 个必须是编译器自己产出的程序目标文件 */
    var images: Vector<LinkImage> = []
    /* 程序目标文件里入口桩的节内偏移 */
    var entryOffset: int = 0
    var imageBase: int = 0x140000000
    var sectionAlignment: int = 0x1000
    var fileAlignment: int = 0x200
    /* 导入名（按首次引用顺序）与间接调用桩 */
    var importNames: Vector<string> = []
    var thunkNames: Vector<string> = []
    var errors: int = 0
    /* 布局结果 */
    var textSize: int = 0
    var rdataSize: int = 0
    var dataSize: int = 0
    var textRva: int = 0
    var rdataRva: int = 0
    var dataRva: int = 0
    var idataRva: int = 0
    var thunkRva: int = 0
    /* 已定义的全局符号 → RVA */
    var globalRvas: Map<string, int> = new Map<string, int>()

    init(bag: DiagnosticSink) {
        this.bag = bag
        this.images = []
        this.importNames = []
        this.thunkNames = []
        this.globalRvas = new Map<string, int>()
    }

    error(message: string) {
        this.errors += 1
        this.bag.error("<link>", 1, 1, "C0009", message)
    }

    /* 程序目标文件（编译器自己产出的 .o） */
    addProgramObject(path: string, entry_offset: int): bool {
        var image = link_read_object(path)
        if image == nil {
            this.error("无法读取目标文件 " + path)
            return false
        }
        image.included = true
        this.images.push(image)
        this.entryOffset = entry_offset
        return true
    }

    /* 静态库：按"被引用的符号"逐个拉起成员 */
    addLibrary(path: string): bool {
        if !fs.exists(path) {
            this.error("找不到静态库 " + path)
            return false
        }
        var members = link_read_archive(path)
        if members.length == 0 {
            /* 不是归档：当作单个目标文件（.o/.obj） */
            var single = link_read_object(path)
            if single == nil {
                this.error("无法识别目标文件/静态库 " + path)
                return false
            }
            single.included = true
            this.images.push(single)
            return true
        }
        /* 反复扫描：只要成员定义了当前缺失的符号就拉进来 */
        var pending: Vector<LinkImage> = []
        for member in members {
            pending.push(member)
        }
        var changed = true
        while changed {
            changed = false
            var needed = this.neededSymbols()
            var still: Vector<LinkImage> = []
            for member in pending {
                if this.definesAny(member, needed) {
                    member.included = true
                    this.images.push(member)
                    changed = true
                } else {
                    still.push(member)
                }
            }
            pending = still
        }
        return true
    }

    /* 当前仍缺失（未定义）的外部符号名集合 */
    neededSymbols(): Map<string, bool> {
        var defined = this.definedNames()
        var needed: Map<string, bool> = new Map<string, bool>()
        for image in this.images {
            for symbol in image.symbols {
                if symbol.sectionNumber != 0 || symbol.name.length == 0 {
                    continue
                }
                if symbol.storageClass != 2 {
                    continue
                }
                if !defined.has(symbol.name) {
                    needed.set(symbol.name, true)
                }
            }
        }
        return needed
    }

    definesAny(image: LinkImage, needed: Map<string, bool>): bool {
        for symbol in image.symbols {
            if symbol.sectionNumber > 0 && symbol.storageClass == 2 &&
               needed.has(symbol.name) {
                return true
            }
        }
        return false
    }

    definedNames(): Map<string, bool> {
        var out: Map<string, bool> = new Map<string, bool>()
        for image in this.images {
            for symbol in image.symbols {
                if symbol.sectionNumber > 0 && symbol.storageClass == 2 &&
                   symbol.name.length > 0 {
                    out.set(symbol.name, true)
                }
            }
        }
        return out
    }

    /* 节分桶：0=代码 1=只读数据 2=可写数据 -1=忽略 */
    bucketOf(section: LinkSection): int {
        var name = section.name
        if name.startsWith(".debug") || name.startsWith(".comment") ||
           name.startsWith(".note") || name.startsWith(".drectve") ||
           name.startsWith(".llvm") {
            return -1
        }
        var flags = section.characteristics
        var is_code = (flags & 0x20) != 0
        var is_uninit = (flags & 0x80) != 0
        var is_write = (flags & 0x80000000) != 0
        if is_code {
            return 0
        }
        if is_uninit || is_write {
            return 2
        }
        if section.bytes() == 0 {
            return -1
        }
        return 1
    }

    /* ---------------- 第一步：布局 ---------------- */

    layoutSections() {
        var code_size = 0
        var data_size = 0
        var readonly_size = 0
        for image in this.images {
            for section in image.sections {
                section.bucket = this.bucketOf(section)
                if section.bucket < 0 {
                    continue
                }
                var alignment = this.sectionAlignmentOf(section)
                var start = 0
                var size = section.bytes()
                if section.bucket == 0 {
                    start = align_up(code_size, alignment)
                    section.bucketOffset = start
                    code_size = start + size
                } else if section.bucket == 1 {
                    start = align_up(readonly_size, alignment)
                    section.bucketOffset = start
                    readonly_size = start + size
                } else {
                    start = align_up(data_size, alignment)
                    section.bucketOffset = start
                    data_size = start + size
                }
            }
        }
        this.textSize = code_size
        this.rdataSize = readonly_size
        this.dataSize = data_size
    }

    /* 节的字节对齐：COFF 用 characteristics 的 20..23 位编码（IMAGE_SCN_ALIGN_*），
     * 例如 0x00500000 = 16 字节、0x00600000 = 32 字节；没有编码时按 16。 */
    sectionAlignmentOf(section: LinkSection): int {
        var coded = (section.characteristics >> 20) & 15
        if coded <= 0 {
            return 16
        }
        var alignment = 1
        var index = 1
        while index < coded {
            alignment = alignment * 2
            index += 1
        }
        if alignment > 4096 {
            return 4096
        }
        return alignment
    }

    /* 解析某个镜像里的符号地址（定义在其中某节时返回 1，并把 RVA 写进 out） */
    resolveInImage(image: LinkImage, symbol_index: int): int {
        if symbol_index < 0 || symbol_index >= image.symbols.length {
            return -1
        }
        var symbol = image.symbols[symbol_index]
        if symbol.sectionNumber <= 0 {
            return -1
        }
        var section_index = symbol.sectionNumber - 1
        if section_index >= image.sections.length {
            return -1
        }
        var section = image.sections[section_index]
        if section.bucket < 0 {
            return -1
        }
        return section.rva + symbol.value
    }

    symbolNameOf(image: LinkImage, symbol_index: int): string {
        if symbol_index < 0 || symbol_index >= image.symbols.length {
            return ""
        }
        return image.symbols[symbol_index].name
    }

    /* 全局符号表 → RVA（程序目标文件优先） */
    buildGlobalSymbols() {
        this.globalRvas = new Map<string, int>()
        for image in this.images {
            for symbol in image.symbols {
                if symbol.sectionNumber <= 0 || symbol.storageClass != 2 ||
                   symbol.name.length == 0 {
                    continue
                }
                var index = symbol.sectionNumber - 1
                if index >= image.sections.length {
                    continue
                }
                var section = image.sections[index]
                if section.bucket < 0 {
                    continue
                }
                if !this.globalRvas.has(symbol.name) {
                    this.globalRvas.set(symbol.name, section.rva + symbol.value)
                }
            }
        }
    }

    /* 外部符号 → 导入名（含 c_ 前缀剥离规则） */
    importNameOf(name: string): string {
        var resolved = ImportTable.resolveName(name)
        if ImportTable.isImport(resolved) {
            return resolved
        }
        if ImportTable.isImport(name) {
            return name
        }
        return ""
    }

    importIndexOf(name: string): int {
        var index = 0
        while index < this.importNames.length {
            if this.importNames[index] == name {
                return index
            }
            index += 1
        }
        return -1
    }

    thunkIndexOf(name: string): int {
        var index = 0
        while index < this.thunkNames.length {
            if this.thunkNames[index] == name {
                return index
            }
            index += 1
        }
        return -1
    }

    /* 该符号最终落到哪个 RVA（导入则记录 IAT 槽/桩，返回 -1 表示失败） */
    targetRvaOf(name: string, global_name: string, want_thunk: bool): int {
        if this.globalRvas.has(global_name) {
            return this.globalRvas[global_name]
        }
        var import_name = this.importNameOf(name)
        if import_name.length == 0 {
            /* 真正的报错留给 applyOne（那里能给出所在节与符号信息） */
            return -1
        }
        if this.importIndexOf(import_name) < 0 {
            this.importNames.push(import_name)
        }
        if !want_thunk {
            return -1
        }
        if this.thunkIndexOf(import_name) < 0 {
            this.thunkNames.push(import_name)
        }
        return -1
    }

    /* 扫描一遍重定位：确定导入名与跳转桩 */
    collectImports() {
        this.importNames = []
        this.thunkNames = []
        for image in this.images {
            for section in image.sections {
                if section.bucket < 0 {
                    continue
                }
                for relocation in section.relocations {
                    var name = this.symbolNameOf(image, relocation.symbolIndex)
                    if name.length == 0 {
                        continue
                    }
                    var defined = this.globalRvas.has(name)
                    if defined {
                        continue
                    }
                    /* 同一镜像内的节符号/静态符号（.text/.rdata/局部名）可直接解析，
                     * 不是外部符号，不能当导入去查 DLL。 */
                    if this.resolveInImage(image, relocation.symbolIndex) >= 0 {
                        continue
                    }
                    /* __imp_xxx：直接引用 IAT 槽地址，不需要桩 */
                    if name.startsWith("__imp_") {
                        this.targetRvaOf(name.substring(6, name.length - 6), name, false)
                        continue
                    }
                    /* REL32 的 call 需要一个 jmp 桩；数据引用走地址直通 */
                    var wants_thunk = relocation.relType == 4 || relocation.relType == 2 ||
                                      relocation.relType == 3 || relocation.relType == 1
                    this.targetRvaOf(name, name, wants_thunk)
                }
            }
        }
    }

    computeAddresses() {
        var thunk_bytes = this.thunkNames.length * 16
        var text_total = align_up(this.textSize + thunk_bytes, 16)
        var headers_size = align_up(0x80 + 4 + 20 + 240 + 4 * 40, this.fileAlignment)
        this.textRva = align_up(headers_size, this.sectionAlignment)
        var text_raw = align_up(text_total, this.fileAlignment)
        this.rdataRva = align_up(this.textRva + text_raw, this.sectionAlignment)
        var rdata_raw = align_up(this.rdataSize, this.fileAlignment)
        if rdata_raw == 0 {
            rdata_raw = this.fileAlignment
        }
        this.dataRva = align_up(this.rdataRva + rdata_raw, this.sectionAlignment)
        var data_raw = align_up(this.dataSize, this.fileAlignment)
        if data_raw == 0 {
            data_raw = this.fileAlignment
        }
        this.idataRva = align_up(this.dataRva + data_raw, this.sectionAlignment)
        this.thunkRva = this.textRva + align_up(this.textSize, 16)
        /* 各节最终 RVA */
        for image in this.images {
            for section in image.sections {
                if section.bucket == 0 {
                    section.rva = this.textRva + section.bucketOffset
                } else if section.bucket == 1 {
                    section.rva = this.rdataRva + section.bucketOffset
                } else if section.bucket == 2 {
                    section.rva = this.dataRva + section.bucketOffset
                }
            }
        }
    }

    /* ---------------- 第二步：重定位 ---------------- */

    applyRelocations(idataSlotRvaOf: Map<string, int>) {
        for image in this.images {
            for section in image.sections {
                if section.bucket < 0 {
                    continue
                }
                for relocation in section.relocations {
                    this.applyOne(image, section, relocation, idataSlotRvaOf)
                }
            }
        }
    }

    applyOne(image: LinkImage, section: LinkSection, relocation: LinkRelocation,
             idataSlotRvaOf: Map<string, int>) {
        var name = this.symbolNameOf(image, relocation.symbolIndex)
        if name.length == 0 {
            this.error("重定位缺少符号（节 '" + section.name + "'）")
            return
        }
        var target = this.resolveInImage(image, relocation.symbolIndex)
        if target < 0 {
            if this.globalRvas.has(name) {
                target = this.globalRvas[name]
            } else if name.startsWith("__imp_") {
                var real_name = name.substring(6, name.length - 6)
                var resolved = this.importNameOf(real_name)
                if resolved.length == 0 || !idataSlotRvaOf.has(resolved) {
                    this.error("未解析的导入符号 '" + name + "'")
                    return
                }
                target = idataSlotRvaOf[resolved]
            } else {
                var import_name = this.importNameOf(name)
                if import_name.length == 0 || !idataSlotRvaOf.has(import_name) {
                    if this.verbose {
                        var debug_symbol = image.symbols[relocation.symbolIndex]
                        print("[link] 未解析 " + name + " 于 " + image.path + " 节=" +
                              section.name + " 符号节号=" +
                              (string)debug_symbol.sectionNumber + " 节数=" +
                              (string)image.sections.length)
                    }
                    this.error("未解析的外部符号 '" + name + "'（检查 clibs 是否提供了它）")
                    return
                }
                var thunk_index = this.thunkIndexOf(import_name)
                if thunk_index < 0 {
                    target = idataSlotRvaOf[import_name]
                } else {
                    target = this.thunkRva + thunk_index * 16
                }
            }
        }
        var site = section.rva + relocation.offset
        if section.data == nil {
            return
        }
        var rel_type = relocation.relType
        if rel_type == 4 || rel_type == 5 || rel_type == 6 || rel_type == 7 ||
           rel_type == 8 || rel_type == 9 {
            var extra = rel_type - 4
            var value = target - (site + 4 + extra)
            link_patch_u32(section.data, relocation.offset, value)
            return
        }
        if rel_type == 1 {
            /* ADDR64：绝对地址（含映像基址） */
            link_patch_u64(section.data, relocation.offset, this.imageBase + target)
            return
        }
        if rel_type == 2 {
            link_patch_u32(section.data, relocation.offset, this.imageBase + target)
            return
        }
        if rel_type == 3 {
            /* ADDR32NB：只写 RVA */
            link_patch_u32(section.data, relocation.offset, target)
            return
        }
        if rel_type == 10 {
            /* SECREL：符号在节内的偏移 */
            var se_rel = this.symbolOffsetInSection(image, relocation.symbolIndex)
            link_patch_u32(section.data, relocation.offset, se_rel)
            return
        }
        if rel_type == 11 {
            /* SECTION：节号（1 起） */
            var symbol = image.symbols[relocation.symbolIndex]
            link_patch_u16(section.data, relocation.offset, symbol.sectionNumber - 1)
            return
        }
        this.error("不支持的 x86-64 重定位类型 0x" + link_hex(rel_type) +
                   "（符号 '" + name + "'）")
    }

    symbolOffsetInSection(image: LinkImage, symbol_index: int): int {
        if symbol_index < 0 || symbol_index >= image.symbols.length {
            return 0
        }
        return image.symbols[symbol_index].value
    }

    /* ---------------- 第三步：写 PE ---------------- */

    writeExecutable(path: string): bool {
        this.layoutSections()
        this.computeAddresses()
        this.buildGlobalSymbols()
        this.collectImports()
        this.computeAddresses()
        this.buildGlobalSymbols()

        /* .idata 布局（与单模块 PE 路径一致：描述符 / ILT / IAT / hint-name / DLL 名） */
        var dlls = this.collectDlls()
        var descriptor_bytes = (dlls.length + 1) * 20
        var cursor = descriptor_bytes
        var ilt_offsets: Vector<int> = []
        var iat_offsets: Vector<int> = []
        var slot_offsets: Map<string, int> = new Map<string, int>()
        var hint_offsets: Map<string, int> = new Map<string, int>()
        var dll_index = 0
        while dll_index < dlls.length {
            var dll = dlls[dll_index]
            var count = this.countImportsOfDll(dll)
            ilt_offsets.push(cursor)
            cursor += (count + 1) * 8
            iat_offsets.push(cursor)
            var iat_base = cursor
            cursor += (count + 1) * 8
            var index_in_dll = 0
            for name in this.importNames {
                if ImportTable.dllOf(name) != dll {
                    continue
                }
                slot_offsets.set(name, iat_base + index_in_dll * 8)
                hint_offsets.set(name, cursor)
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
        /* IAT 槽的 RVA 表 */
        var slot_rvas: Map<string, int> = new Map<string, int>()
        for name in this.importNames {
            slot_rvas.set(name, this.idataRva + slot_offsets[name])
        }
        this.applyRelocations(slot_rvas)
        if this.errors > 0 {
            return false
        }

        /* 各节字节 */
        var text = new Buffer()
        text.resize(align_up(this.textSize + this.thunkNames.length * 16, 16))
        for image in this.images {
            for section in image.sections {
                if section.bucket != 0 || section.data == nil {
                    continue
                }
                link_copy_into(text, section.bucketOffset, section.data, section.bytes())
            }
        }
        /* 跳转桩：jmp [rip + rel32] → IAT 槽 */
        var thunk_index = 0
        while thunk_index < this.thunkNames.length {
            var slot = slot_rvas[this.thunkNames[thunk_index]]
            var at = align_up(this.textSize, 16) + thunk_index * 16
            text.setUint8(at, 0xFF)
            text.setUint8(at + 1, 0x25)
            var relative = slot - (this.thunkRva + thunk_index * 16 + 6)
            link_patch_u32(text, at + 2, relative)
            thunk_index += 1
        }
        var rdata = new Buffer()
        rdata.resize(this.rdataSize)
        for image in this.images {
            for section in image.sections {
                if section.bucket != 1 || section.data == nil {
                    continue
                }
                link_copy_into(rdata, section.bucketOffset, section.data, section.bytes())
            }
        }
        var data = new Buffer()
        data.resize(this.dataSize)
        for image in this.images {
            for section in image.sections {
                if section.bucket != 2 || section.data == nil {
                    continue
                }
                link_copy_into(data, section.bucketOffset, section.data, section.bytes())
            }
        }
        var idata = new Buffer()
        idata.resize(idata_size)
        dll_index = 0
        while dll_index < dlls.length {
            var descriptor = dll_index * 20
            write_u32le(idata, descriptor + 0, this.idataRva + ilt_offsets[dll_index])
            write_u32le(idata, descriptor + 12, this.idataRva + dll_name_offsets[dll_index])
            write_u32le(idata, descriptor + 16, this.idataRva + iat_offsets[dll_index])
            dll_index += 1
        }
        dll_index = 0
        while dll_index < dlls.length {
            var dll_name = dlls[dll_index]
            var index_in_dll = 0
            for name in this.importNames {
                if ImportTable.dllOf(name) != dll_name {
                    continue
                }
                var hint_rva = this.idataRva + hint_offsets[name]
                write_u64le(idata, ilt_offsets[dll_index] + index_in_dll * 8, hint_rva)
                write_u64le(idata, iat_offsets[dll_index] + index_in_dll * 8, hint_rva)
                index_in_dll += 1
            }
            dll_index += 1
        }
        for name in this.importNames {
            var hint_offset = hint_offsets[name]
            write_u16le(idata, hint_offset, 0)
            write_ascii_into(idata, hint_offset + 2, name)
        }
        dll_index = 0
        while dll_index < dlls.length {
            write_ascii_into(idata, dll_name_offsets[dll_index], dlls[dll_index])
            dll_index += 1
        }

        /* 写 PE 文件 */
        var headers_size = align_up(0x80 + 4 + 20 + 240 + 4 * 40, this.fileAlignment)
        var text_raw_size = align_up(text.length(), this.fileAlignment)
        var rdata_raw_size = align_up(this.rdataSize, this.fileAlignment)
        if rdata_raw_size == 0 {
            rdata_raw_size = this.fileAlignment
        }
        var data_raw_size = align_up(this.dataSize, this.fileAlignment)
        if data_raw_size == 0 {
            data_raw_size = this.fileAlignment
        }
        var idata_raw_size = align_up(idata_size, this.fileAlignment)
        var image_size = align_up(this.idataRva + idata_raw_size, this.sectionAlignment)
        var text_file_offset = headers_size
        var rdata_file_offset = text_file_offset + text_raw_size
        var data_file_offset = rdata_file_offset + rdata_raw_size
        var idata_file_offset = data_file_offset + data_raw_size

        var out = new PeBuffer()
        out.writeU8(0x4D)
        out.writeU8(0x5A)
        out.writeZeros(0x3A)
        out.writeU32(0x80)
        out.writeZeros(0x80 - 0x40)
        out.writeU8(0x50)
        out.writeU8(0x45)
        out.writeU8(0)
        out.writeU8(0)
        out.writeU16(0x8664)
        out.writeU16(4)
        out.writeU32(0)
        out.writeU32(0)
        out.writeU32(0)
        out.writeU16(240)
        out.writeU16(0x0022)
        out.writeU16(0x20B)
        out.writeU8(1)
        out.writeU8(0)
        out.writeU32(text_raw_size)
        out.writeU32(rdata_raw_size + data_raw_size + idata_raw_size)
        out.writeU32(0)
        out.writeU32(this.textRva + this.entryOffset)
        out.writeU32(this.textRva)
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
        out.writeU32(0)
        out.writeU32(0)
        out.writeU32(this.idataRva)
        out.writeU32(descriptor_bytes)
        var directory_index = 2
        while directory_index < 16 {
            out.writeU32(0)
            out.writeU32(0)
            directory_index += 1
        }
        write_section_header(out, ".text", text.length(), this.textRva, text_raw_size,
                             text_file_offset, 0x60000020)
        write_section_header(out, ".rdata", this.rdataSize, this.rdataRva, rdata_raw_size,
                             rdata_file_offset, 0x40000040)
        write_section_header(out, ".data", this.dataSize, this.dataRva, data_raw_size,
                             data_file_offset, 0xC0000040)
        write_section_header(out, ".idata", idata_size, this.idataRva, idata_raw_size,
                             idata_file_offset, 0xC0000040)
        out.fillTo(headers_size)
        out.writeBytesSequence(text.bytes())
        out.fillTo(text_file_offset + text_raw_size)
        out.writeBytesSequence(rdata.bytes())
        out.fillTo(rdata_file_offset + rdata_raw_size)
        out.writeBytesSequence(data.bytes())
        out.fillTo(data_file_offset + data_raw_size)
        out.writeBytesSequence(idata.bytes())
        out.fillTo(idata_file_offset + idata_raw_size)
        fs.write_bytes(path, out.data)
        return true
    }

    collectDlls(): Vector<string> {
        var dlls: Vector<string> = []
        var seen: Map<string, bool> = new Map<string, bool>()
        for name in this.importNames {
            var dll = ImportTable.dllOf(name)
            if dll.length > 0 && !seen.has(dll) {
                seen.set(dll, true)
                dlls.push(dll)
            }
        }
        return dlls
    }

    countImportsOfDll(dll: string): int {
        var count = 0
        for name in this.importNames {
            if ImportTable.dllOf(name) == dll {
                count += 1
            }
        }
        return count
    }
}

/* ---------------------------------------------------------------- 字节辅助 */

export function link_patch_u32(buffer: Buffer, offset: int, value: int) {
    buffer.setUint8(offset, value & 255)
    buffer.setUint8(offset + 1, (value >> 8) & 255)
    buffer.setUint8(offset + 2, (value >> 16) & 255)
    buffer.setUint8(offset + 3, (value >> 24) & 255)
}

export function link_patch_u16(buffer: Buffer, offset: int, value: int) {
    buffer.setUint8(offset, value & 255)
    buffer.setUint8(offset + 1, (value >> 8) & 255)
}

export function link_patch_u64(buffer: Buffer, offset: int, value: int) {
    link_patch_u32(buffer, offset, value & 0xFFFFFFFF)
    link_patch_u32(buffer, offset + 4, (value >> 32) & 0xFFFFFFFF)
}

export function link_copy_into(target: Buffer, target_offset: int, source: Buffer, count: int) {
    var index = 0
    while index < count {
        target.setUint8(target_offset + index, source.getUint8(index))
        index += 1
    }
}

export function link_hex(value: int): string {
    var digits = "0123456789abcdef"
    var out = ""
    var high = (value >> 4) & 15
    var low = value & 15
    out = out + digits.substring(high, 1) + digits.substring(low, 1)
    return out
}
