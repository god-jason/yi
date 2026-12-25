// ============================================================================
// compiler / driver —— YI 静态库（.yar，内部为 ZIP 归档的 MIR 编译产物）
//
// 设计：
//   YI 静态库是"编译产物包"：`y2 build --lib` 把工程的源码编译成 MIR，
//   序列化为 .mir 文本并打成标准 ZIP（内部条目名为 <库名>.mir）。
//   使用方在 y.mod 的 `ylibs` 里登记后，编译器读取 ZIP 里的 .mir：
//     1) 用 decl 接口行合成 extern 声明，参与语义检查（符号可见性不变）；
//     2) 把 MIR 函数并入代码生成，不再重新编译库源码。
//
// .yar 就是普通 ZIP，可用任何 unzip 工具查看/校验。
// ============================================================================

import "fs"
import "bytes"
import "compress"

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

/* 读取后的归档内容：names 与 texts 一一对应。 */
export class YlibArchive {
    var ok: bool = false
    var error: string = ""
    var names: Vector<string> = []
    var texts: Vector<string> = []
}

/* 解包 .yar（ZIP）：把每个条目解压成文本。失败时 ok=false 并填写 error。 */
export function ylib_archive_read(path: string): YlibArchive {
    var archive = new YlibArchive()
    var raw = fs.read_bytes(path)
    if raw == nil || raw.length() < 4 {
        archive.error = "无法读取文件"
        return archive
    }
    var data = raw.bytes()
    var entries = compress.zip_entries(data)
    if entries.length == 0 {
        archive.error = "不是有效的 ZIP 归档（缺少中央目录或文件损坏）"
        return archive
    }
    var index = 0
    while index < entries.length {
        var entry_name = entries[index]
        var content = compress.zip_read(data, entry_name)
        if content.length == 0 && compress.zip_has(data, entry_name) == false {
            archive.error = "无法解压归档条目 '" + entry_name + "'"
            return archive
        }
        archive.names.push(entry_name)
        archive.texts.push(bytes.to_string(content))
        index += 1
    }
    archive.ok = true
    return archive
}

/* 写出 .yar（ZIP 内含单个条目）；成功返回 true。 */
export function ylib_archive_write(path: string, entry_name: string, content: string): bool {
    var writer = new compress.ZipWriter()
    writer.push(entry_name, bytes.from_string(content))
    var archive_bytes = writer.bytes()
    if archive_bytes.length == 0 {
        return false
    }
    fs.write_bytes(path, archive_bytes)
    return true
}
