// ============================================================================
// compiler / driver —— YI 静态库（.yar 编译单元包）
//
// 设计：
//   YI 静态库是"编译单元包"：把多个 .y 源文件按原相对路径打进一个 .yar，
//   使用方在 y.mod 的 `ylibs` 里登记后，会把包内文件展开到
//   compiler/build/ylib/<库名>/ 下，等价于把这些源码加入 `sources`。
//   （规范第 11.2 节：`ylibs` 等价于把对应源码加入 sources。）
//
// 文件格式（小端）：
//   "YIAR" u32 版本(2) string 目标三元组 u32 文件数
//   per file: string 相对路径  u32 长度  u32 内容哈希  u32... 原始字节
// string 编码为 u32 长度 + 原始字节。
// ============================================================================

import "fs"

/* 带游标的读取器（读写都按小端） */
export class YlibReader {
    var bytes: Buffer
    var at: int = 0

    init(bytes: Buffer) {
        this.bytes = bytes
        this.at = 0
    }

    u32(): int {
        var value = this.bytes.getUint32(this.at)
        this.at += 4
        return value
    }

    text(): string {
        var length = this.u32()
        if length < 0 || this.at + length > this.bytes.length() {
            return ""
        }
        var value = this.bytes.textAt(this.at, length)
        this.at += length
        return value
    }
}

/* FNV-1a 32 位内容哈希（只用于校验包内文件） */
export function ylib_hash_bytes(bytes: Buffer): int {
    var hash = 2166136261
    var index = 0
    while index < bytes.length() {
        hash = ((hash ^ bytes.getUint8(index)) * 16777619) & 4294967295
        index += 1
    }
    return hash
}

export function ylib_write_u32(out: Buffer, value: int) {
    out.writeUint32LE(value & 4294967295)
}

export function ylib_write_text(out: Buffer, text: string) {
    ylib_write_u32(out, text.length)
    var index = 0
    while index < text.length {
        out.writeUint8(text.charCodeAt(index) & 255)
        index += 1
    }
}

/* 最后一个路径分隔符的位置（-1 表示没有） */
export function last_path_sep(text: string): int {
    var index = text.length - 1
    while index >= 0 {
        var code = text.charCodeAt(index)
        if code == '/' || code == '\\' {
            return index
        }
        index -= 1
    }
    return -1
}

/* 指定字符最后一次出现的位置（-1 表示没有） */
export function last_char_index(text: string, code: int): int {
    var index = text.length - 1
    while index >= 0 {
        if text.charCodeAt(index) == code {
            return index
        }
        index -= 1
    }
    return -1
}

/* 绝对/带目录前缀的路径 → 相对 y.mod 目录的路径 */
export function ylib_relative_path(dir: string, path: string): string {
    if dir.length == 0 {
        return path
    }
    var prefix = dir
    if !prefix.endsWith("/") && !prefix.endsWith("\\") {
        prefix = prefix + "/"
    }
    if path.startsWith(prefix) {
        return path.substring(prefix.length, path.length - prefix.length)
    }
    return path
}

/* 写出一个 .yar 包；成功返回 true。 */
export function ylib_write(path: string, target: string, dir: string, sources: Vector<string>): bool {
    var out = new Buffer()
    out.writeUint8(89)
    out.writeUint8(73)
    out.writeUint8(65)
    out.writeUint8(82)
    ylib_write_u32(out, 2)
    ylib_write_text(out, target)
    ylib_write_u32(out, sources.length)
    for source in sources {
        var content = fs.read_bytes(source)
        if content == nil {
            return false
        }
        ylib_write_text(out, ylib_relative_path(dir, source))
        ylib_write_u32(out, content.length())
        ylib_write_u32(out, ylib_hash_bytes(content))
        out.appendBytes(content, 0, content.length())
    }
    fs.write_bytes(path, out)
    return true
}

/* 展开 .yar 到 base_dir 下，返回展开后的源文件路径列表（失败返回空表）。 */
export function ylib_extract(path: string, base_dir: string): Vector<string> {
    var out: Vector<string> = []
    var bytes = fs.read_bytes(path)
    if bytes == nil || bytes.length() < 8 {
        return out
    }
    if bytes.textAt(0, 4) != "YIAR" {
        return out
    }
    var reader = new YlibReader(bytes)
    reader.at = 4
    if reader.u32() != 2 {
        return out
    }
    /* 目标三元组：当前不做硬性校验，跨目标使用会在编译期暴露 */
    reader.text()
    var count = reader.u32()
    fs.ensure_dir(base_dir)
    var index = 0
    while index < count {
        var relative = reader.text()
        var length = reader.u32()
        reader.u32()
        if relative.length == 0 || length <= 0 || reader.at + length > bytes.length() {
            return []
        }
        var content = new Buffer()
        content.appendBytes(bytes, reader.at, length)
        reader.at += length
        var full_path = base_dir + "/" + relative
        var slash = last_path_sep(full_path)
        if slash > 0 {
            fs.ensure_dir(full_path.substring(0, slash))
        }
        fs.write_bytes(full_path, content)
        out.push(full_path)
        index += 1
    }
    return out
}
