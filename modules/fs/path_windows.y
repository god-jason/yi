// ============================================================================
// YI 标准库 —— fs/path 的 Windows 实现
// 目标为 windows 时自动参与编译（Go 风格后缀）。
// ============================================================================

import "os"
/* 路径分隔符（Windows） */
export const PATH_SEP: string = "\\"

export function path_sep(): string {
    return PATH_SEP
}

/* Windows 绝对路径：C:\... 或 \\server\share，或 / 开头 */
export function path_is_abs(p: string): bool {
    if p.length == 0 {
        return false
    }
    var c0 = p.charCodeAt(0)
    if c0 == '\\' || c0 == '/' {
        return true
    }
    if p.length >= 2 {
        var c1 = p.charCodeAt(1)
        if c1 == ':' {
            return true
        }
    }
    return false
}

/* Windows 用户主目录 */
export function path_home(): string {
    var h = os.getenv("USERPROFILE")
    if h.length == 0 {
        h = os.getenv("HOMEDRIVE") + os.getenv("HOMEPATH")
    }
    return h
}

/* 规范化分隔符为反斜杠 */
export function path_normalize(p: string): string {
    var out = ""
    var i = 0
    while i < p.length {
        if p.charCodeAt(i) == '/' {
            out = out + "\\"
        } else {
            out = out + p.substring(i, 1)
        }
        i += 1
    }
    return out
}
