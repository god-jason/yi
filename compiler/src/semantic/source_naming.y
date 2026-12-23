// ============================================================================
// compiler / semantic —— 路径与命名工具
//
// 集中处理"源文件路径 → 包名"、"import 路径 → 模块前缀"、"包名 + 名字 → 限定名"
// 这类纯字符串规则，避免在收集器、检查器、后端各写一份。
// ============================================================================

/* 包名 = 路径中 modules 段之后的第一段目录。
 *   modules/runtime/core.y      → runtime
 *   modules/fs/fs_windows.y     → fs
 *   modules/net/http/client.y   → net
 * 非 modules 下的文件（工程代码、compiler 自身）包名为空串。 */
function package_of_path(path: string): string {
    var index = 0
    var segment_start = 0
    while index <= path.length {
        var is_separator = index == path.length
        if !is_separator {
            var code = path.charCodeAt(index)
            is_separator = code == '/' || code == '\\'
        }
        if is_separator {
            var segment = path.substring(segment_start, index - segment_start)
            if segment == "modules" && index < path.length {
                var start = index + 1
                var end = start
                while end < path.length {
                    var inner = path.charCodeAt(end)
                    if inner == '/' || inner == '\\' {
                        break
                    }
                    end += 1
                }
                return path.substring(start, end - start)
            }
            segment_start = index + 1
        }
        index += 1
    }
    return ""
}

/* import "net/http" 的模块前缀是末段 "http"；import "fs" 是 "fs"。 */
function module_alias_of(import_path: string): string {
    var last = import_path.length - 1
    while last >= 0 {
        var code = import_path.charCodeAt(last)
        if code == '/' || code == '\\' {
            break
        }
        last -= 1
    }
    return import_path.substring(last + 1, import_path.length - last - 1)
}

/* import "net/http" 的包名是首段 "net"（与 modules 目录规则一致）。 */
function package_of_import(import_path: string): string {
    var index = 0
    while index < import_path.length {
        var code = import_path.charCodeAt(index)
        if code == '/' || code == '\\' {
            return import_path.substring(0, index)
        }
        index += 1
    }
    return import_path
}

/* 包名 + 名字 → 限定名（空包不加前缀）。 */
function qualify_name(package_name: string, name: string): string {
    if package_name.length == 0 {
        return name
    }
    return package_name + "." + name
}

/* 包名 + 名字 → 汇编符号片段（包名里的分隔符替换为下划线）。 */
function symbol_segment(package_name: string, name: string): string {
    if package_name.length == 0 {
        return name
    }
    var out = ""
    var index = 0
    while index < package_name.length {
        var code = package_name.charCodeAt(index)
        if code == '/' || code == '\\' {
            out = out + "_"
        } else {
            out = out + package_name.substring(index, 1)
        }
        index += 1
    }
    return out + "_" + name
}

/* 把源文件路径里的非 [A-Za-z0-9] 字符替换成下划线，得到可作符号后缀的串。
 * 用于唯一化同包下多个文件里的同名 init（默认包下各文件都叫 init）。 */
function sanitize_path_for_symbol(path: string): string {
    var out = ""
    var index = 0
    while index < path.length {
        var code = path.charCodeAt(index)
        if (code >= 48 && code <= 57) || (code >= 65 && code <= 90) ||
           (code >= 97 && code <= 122) {
            out = out + path.substring(index, 1)
        } else {
            out = out + "_"
        }
        index += 1
    }
    return out
}

/* 模块级 init 函数的符号片段：在 <包>_init 后追加源文件路径哈希，
 * 保证同包不同文件的 init 不共用同一符号（否则链接时只留一个，
 * 其余文件的寄存器常量等全局永远是 0）。函数定义与入口桩调用共用此规则。 */
function init_symbol_segment(package_name: string, name: string, source_path: string): string {
    return symbol_segment(package_name, name) + "_" + sanitize_path_for_symbol(source_path)
}
