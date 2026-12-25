// ============================================================================
// compiler / semantic —— 路径与命名工具
//
// 集中处理"源文件路径 → 包名"、"import 路径 → 模块前缀"、"包名 + 名字 → 限定名"
// 这类纯字符串规则，避免在收集器、检查器、后端各写一份。
// ============================================================================

import "fs"

/* 工程子目录隔离（y.mod 的 `isolate: subdirs`）：
 *   * 关闭时（默认）工程内所有文件同属一个包，包名为空串；
 *   * 打开时 `<工程根>/a/b/x.y` 的包名是 "a/b"，工程根目录下的文件包名仍是空串；
 *   * 子模块之间必须 `import "<子模块目录>"` 才能互相访问。
 * 由驱动在编译前设置。 */
export var g_isolate_on: bool = false
export var g_isolate_root: string = ""
/* 基础库目录前缀（rootPrefix + "modules/"），用于区分基础库与工程子模块 */
export var g_modules_prefix: string = "modules/"

export function set_package_isolation(root: string, enabled: bool) {
    g_isolate_root = root
    g_isolate_on = enabled
}

export function set_modules_prefix(prefix: string) {
    g_modules_prefix = prefix
}

/* 隔离模式下路径所在的子模块目录；顶层文件返回空串。
 * 不在工程根内的文件（例如展开出来的 ylib 源码）按顶层处理。 */
export function isolated_package_of(path: string): string {
    var relative = path
    if g_isolate_root.length > 0 {
        if !path.startsWith(g_isolate_root) {
            return ""
        }
        relative = path.substring(g_isolate_root.length, path.length - g_isolate_root.length)
    }
    var cut = -1
    var index = 0
    while index < relative.length {
        var code = relative.charCodeAt(index)
        if code == '/' || code == '\\' {
            cut = index
        }
        index += 1
    }
    if cut <= 0 {
        return ""
    }
    return relative.substring(0, cut)
}

/* 包名 = 路径中 modules 段之后的第一段目录。
 *   modules/runtime/core.y      → runtime
 *   modules/fs/fs_windows.y     → fs
 *   modules/net/http/client.y   → net
 * 基础库（modules/ 下）永远按首段取包名，不受子目录隔离影响；
 * 非 modules 下的文件：隔离关闭时包名为空串，打开后按所在子目录取名。 */
export function package_of_path(path: string): string {
    var base_package = modules_package_of_path(path)
    if base_package.length > 0 {
        return base_package
    }
    if g_isolate_on {
        return isolated_package_of(path)
    }
    return ""
}

/* 路径里 "modules" 段之后的第一段目录；不在 modules 下时返回空串。 */
export function modules_package_of_path(path: string): string {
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

/* 目录是否存在（fs.exists 只保证文件；目录用一次列举判断）。 */
export function directory_exists(path: string): bool {
    return fs.list(path).length > 0
}

/* import "net/http" 的模块前缀是末段 "http"；import "fs" 是 "fs"。 */
export function module_alias_of(import_path: string): string {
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

/* import "net/http" 的包名是首段 "net"（与 modules 目录规则一致）。
 * 打开子目录隔离后：首段不是基础库（modules/<首段> 不存在）时，
 * 整条 import 路径就是工程子模块的包名（import "src/util" → "src/util"）。 */
export function package_of_import(import_path: string): string {
    var index = 0
    while index < import_path.length {
        var code = import_path.charCodeAt(index)
        if code == '/' || code == '\\' {
            var first = import_path.substring(0, index)
            if g_isolate_on && !directory_exists(g_modules_prefix + first) {
                return import_path
            }
            return first
        }
        index += 1
    }
    return import_path
}

/* 包名 + 名字 → 限定名（空包不加前缀）。 */
export function qualify_name(package_name: string, name: string): string {
    if package_name.length == 0 {
        return name
    }
    return package_name + "." + name
}

/* 包名 + 名字 → 汇编符号片段（包名里的分隔符替换为下划线）。 */
export function symbol_segment(package_name: string, name: string): string {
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
export function sanitize_path_for_symbol(path: string): string {
    var out = ""
    var index = 0
    while index < path.length {
        var code = path.charCodeAt(index)
        if (code >= '0' && code <= '9') || (code >= 'A' && code <= 'Z') ||
           (code >= 'a' && code <= 'z') {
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
export function init_symbol_segment(package_name: string, name: string, source_path: string): string {
    return symbol_segment(package_name, name) + "_" + sanitize_path_for_symbol(source_path)
}
