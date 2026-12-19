// ============================================================================
// YI 标准库 —— fs/file_ext
// 文件工具（Windows 优先）：行数、按行读写、复制、目录创建。
// ============================================================================

function file_readOr(path: string, fallback: string): string {
    if !File.exists(path) {
        return fallback
    }
    return File.readAll(path)
}

/* 文本行数：末尾换行不计入空行 */
function file_lineCount(path: string): int {
    var text = File.readAll(path)
    if text.length == 0 {
        return 0
    }
    var n = 1
    var i = 0
    while i < text.length {
        if text.charCodeAt(i) == 10 {
            n += 1
        }
        i += 1
    }
    if text.charCodeAt(text.length - 1) == 10 {
        n -= 1
    }
    return n
}

function file_readLines(path: string): Array<string> {
    var out: Array<string> = []
    var text = File.readAll(path)
    var start = 0
    var i = 0
    while i < text.length {
        if text.charCodeAt(i) == 10 {
            var line = text.substring(start, i - start)
            if line.endsWith("\r") {
                line = line.substring(0, line.length - 1)
            }
            out.add(line)
            start = i + 1
        }
        i += 1
    }
    if start < text.length {
        var tail = text.substring(start, text.length - start)
        if tail.endsWith("\r") {
            tail = tail.substring(0, tail.length - 1)
        }
        out.add(tail)
    }
    return out
}

function file_writeLines(path: string, lines: Array<string>): void {
    var text = ""
    var i = 0
    while i < lines.length {
        text = text + lines[i]
        if i + 1 < lines.length {
            text = text + "\n"
        }
        i += 1
    }
    File.writeText(path, text)
}

function file_copy(src: string, dst: string): bool {
    if !File.exists(src) {
        return false
    }
    File.writeText(dst, File.readAll(src))
    return true
}

/* 创建目录（逐级），已存在视为成功 */
function file_ensureDir(path: string): bool {
    if path.length == 0 {
        return false
    }
    if File.exists(path) {
        return true
    }
    var cur = ""
    var i = 0
    while i < path.length {
        var c = path.charCodeAt(i)
        cur = cur + path.substring(i, 1)
        var isSep = c == 47 || c == 92
        if isSep && cur.length > 1 {
            if !File.exists(cur) {
                os.mkdir(cur)
            }
        }
        i += 1
    }
    if !File.exists(path) {
        os.mkdir(path)
    }
    return File.exists(path)
}

/* 追加一行（自动补换行） */
function file_appendLine(path: string, line: string): void {
    File.appendText(path, line + "\n")
}

/* 文本读写别名（更贴近常用命名） */
function file_readText(path: string): string {
    return File.readAll(path)
}

function file_writeText(path: string, text: string): void {
    File.writeText(path, text)
}

function file_size(path: string): int {
    if !File.exists(path) {
        return 0
    }
    return File.size(path)
}

/* 移动文件：复制后删除源 */
function file_move(src: string, dst: string): bool {
    if !file_copy(src, dst) {
        return false
    }
    return File.remove(src)
}

/* 只保留前 n 行重写文件 */
function file_head(path: string, n: int): int {
    var lines = file_readLines(path)
    var out: Array<string> = []
    var i = 0
    while i < lines.length && i < n {
        out.add(lines[i])
        i += 1
    }
    file_writeLines(path, out)
    return out.length
}

/* 统计文件中某子串出现次数 */
function file_countIn(path: string, needle: string): int {
    var text = file_readOr(path, "")
    if text.length == 0 || needle.length == 0 {
        return 0
    }
    var n = 0
    var i = 0
    while i + needle.length <= text.length {
        if text.substring(i, needle.length) == needle {
            n += 1
            i += needle.length
        } else {
            i += 1
        }
    }
    return n
}

