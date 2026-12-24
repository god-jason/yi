// ============================================================================
// YI 标准库 —— fs/path
// 路径工具：平台无关部分；分隔符与绝对路径判断由平台文件提供：
//   path_windows.y  -> path_sep() / path_is_abs()
//   path_linux.y    -> path_sep() / path_is_abs()
// 编译时按目标平台自动选择（Go 风格后缀）。
// ============================================================================

export function path_last_sep(p: string): int {
    var last = -1
    var i = 0
    while i < p.length {
        var c = p.charCodeAt(i)
        if c == '/' || c == '\\' {
            last = i
        }
        i += 1
    }
    return last
}

export function path_join(a: string, b: string): string {
    if a.length == 0 {
        return b
    }
    if b.length == 0 {
        return a
    }
    var sep = path_sep()
    var lastc = a.charCodeAt(a.length - 1)
    var firstc = b.charCodeAt(0)
    var a_has = lastc == '/' || lastc == '\\'
    var b_has = firstc == '/' || firstc == '\\'
    if a_has && b_has {
        return a.substring(0, a.length - 1) + b
    }
    if a_has || b_has {
        return a + b
    }
    return a + sep + b
}

export function path_dir(p: string): string {
    var last = path_last_sep(p)
    if last < 0 {
        return ""
    }
    return p.substring(0, last)
}

export function path_base(p: string): string {
    var last = path_last_sep(p)
    return p.substring(last + 1, p.length - last - 1)
}

export function path_ext(p: string): string {
    var base = path_base(p)
    var dot = base.indexOf(".")
    if dot < 0 {
        return ""
    }
    return base.substring(dot, base.length - dot)
}

export function path_stem(p: string): string {
    var base = path_base(p)
    var dot = base.indexOf(".")
    if dot < 0 {
        return base
    }
    return base.substring(0, dot)
}

export function path_is_rooted(p: string): bool {
    return path_is_abs(p)
}

/* 扩展名（不含点）：path_ext_name("a/b.c") == "c" */
export function path_ext_name(p: string): string {
    var e = path_ext(p)
    if e.length > 0 && e.charCodeAt(0) == '.' {
        return e.substring(1, e.length - 1)
    }
    return e
}

/* 替换扩展名：path_with_ext("a/b.txt", "md") == "a/b.md" */
export function path_with_ext(p: string, ext: string): string {
    var base = path_base(p)
    var dir = path_dir(p)
    var dot = base.indexOf(".")
    var stem = base
    if dot >= 0 {
        stem = base.substring(0, dot)
    }
    var name = stem
    if ext.length > 0 {
        name = stem + "." + ext
    }
    if dir.length == 0 {
        return name
    }
    return path_join(dir, name)
}

/* 去掉扩展名：path_remove_ext("a/b.txt") == "a/b" */
export function path_remove_ext(p: string): string {
    return path_with_ext(p, "")
}

/* 父目录（与 path_dir 同义，语义更直观） */
export function path_parent(p: string): string {
    return path_dir(p)
}

/* 拆分：返回 [目录, 文件名] */
export function path_split(p: string): Vector<string> {
    var out: Vector<string> = []
    out.push(path_dir(p))
    out.push(path_base(p))
    return out
}

/* 逐级拼接（自动少一个分隔符） */
export function path_join_all(parts: Vector<string>): string {
    var out = ""
    for p in parts {
        out = path_join(out, p)
    }
    return out
}

