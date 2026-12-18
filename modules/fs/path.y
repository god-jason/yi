// ============================================================================
// YI 标准库 —— fs/path
// 路径工具：平台无关部分；分隔符与绝对路径判断由平台文件提供：
//   path_windows.y  -> path_sep() / path_isAbs()
//   path_linux.y    -> path_sep() / path_isAbs()
// 编译时按目标平台自动选择（Go 风格后缀）。
// ============================================================================

function path_lastSep(p: string): int {
    var last = -1
    var i = 0
    while i < p.length {
        var c = p.charCodeAt(i)
        if c == 47 || c == 92 {
            last = i
        }
        i += 1
    }
    return last
}

function path_join(a: string, b: string): string {
    if a.length == 0 {
        return b
    }
    if b.length == 0 {
        return a
    }
    var sep = path_sep()
    var lastc = a.charCodeAt(a.length - 1)
    var firstc = b.charCodeAt(0)
    var a_has = lastc == 47 || lastc == 92
    var b_has = firstc == 47 || firstc == 92
    if a_has && b_has {
        return a.substring(0, a.length - 1) + b
    }
    if a_has || b_has {
        return a + b
    }
    return a + sep + b
}

function path_dir(p: string): string {
    var last = path_lastSep(p)
    if last < 0 {
        return ""
    }
    return p.substring(0, last)
}

function path_base(p: string): string {
    var last = path_lastSep(p)
    return p.substring(last + 1, p.length - last - 1)
}

function path_ext(p: string): string {
    var base = path_base(p)
    var dot = base.indexOf(".")
    if dot < 0 {
        return ""
    }
    return base.substring(dot, base.length - dot)
}

function path_stem(p: string): string {
    var base = path_base(p)
    var dot = base.indexOf(".")
    if dot < 0 {
        return base
    }
    return base.substring(0, dot)
}

function path_isRooted(p: string): bool {
    return path_isAbs(p)
}
