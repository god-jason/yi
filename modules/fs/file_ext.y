// ============================================================================
// YI 标准库 —— fs/file_ext
// 文件工具（平台无关）：行数、按行读写、复制、目录创建。
//
// 本文件的所有读写都**流式**进行：通过 FileStream 按块（默认 8 KiB）读取，
// 不再把整个文件一次性读进内存；写入走流式写出/缓冲写。
// ============================================================================

/* 每次读写的块大小 */
export function file_chunk(): int {
    return 8192
}

export function file_readOr(path: string, fallback: string): string {
    if !File.exists(path) {
        return fallback
    }
    return file_stream_readText(path, file_chunk())
}

/* 文本行数：末尾换行不计入空行（流式统计 '\n'，记住最后一个字节） */
export function file_lineCount(path: string): int {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return 0
    }
    var chunk = new Buffer()
    var n = fs.read(chunk, file_chunk())
    if n <= 0 {
        fs.close()
        return 0
    }
    var count = 1
    var last = 0
    while n > 0 {
        var i = 0
        while i < n {
            var c = chunk.getUint8(i)
            if c == 10 {
                count += 1
            }
            last = c
            i += 1
        }
        n = fs.read(chunk, file_chunk())
    }
    fs.close()
    if last == 10 {
        count -= 1
    }
    return count
}

/* 按行读取（流式：跨块的半行会拼到下一块） */
export function file_readLines(path: string): Array<string> {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        var empty: Array<string> = []
        return empty
    }
    var lines = stream_lines(fs, file_chunk())
    fs.close()
    return lines
}

/* 按行写出（用缓冲流，减少系统调用） */
export function file_writeLines(path: string, lines: Array<string>): void {
    var fs = FileStream.create(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, file_chunk())
    var i = 0
    while i < lines.length {
        stream_writeText(w, lines[i])
        if i + 1 < lines.length {
            stream_writeText(w, "\n")
        }
        i += 1
    }
    w.flush()
    w.close()
}

/* 流式复制 */
export function file_copy(src: string, dst: string): bool {
    if !File.exists(src) {
        return false
    }
    if file_stream_copy(src, dst, file_chunk()) < 0 {
        return false
    }
    return true
}

/* 创建目录（逐级），已存在视为成功 */
export function file_ensureDir(path: string): bool {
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

/* 追加一行（自动补换行；走追加流） */
export function file_appendLine(path: string, line: string): void {
    var fs = FileStream.append(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, file_chunk())
    stream_writeText(w, line + "\n")
    w.flush()
    w.close()
}

/* 文本读写别名（更贴近常用命名） */
export function file_readText(path: string): string {
    return file_stream_readText(path, file_chunk())
}

export function file_writeText(path: string, text: string): void {
    file_stream_writeText(path, text)
}

export function file_size(path: string): int {
    if !File.exists(path) {
        return 0
    }
    return File.size(path)
}

/* 移动文件：复制后删除源 */
export function file_move(src: string, dst: string): bool {
    if !file_copy(src, dst) {
        return false
    }
    return File.remove(src)
}

/* 只保留前 n 行重写文件（流式扫描，读到 n 行即停止累积） */
export function file_head(path: string, n: int): int {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return 0
    }
    var lines: Array<string> = []
    var cur = new Buffer()
    var chunk = new Buffer()
    var stop = false
    var got = fs.read(chunk, file_chunk())
    while got > 0 && !stop {
        var i = 0
        while i < got && !stop {
            var c = chunk.getUint8(i)
            if c == 10 {
                if lines.length < n {
                    var line = cur.textAt(0, cur.length())
                    if line.endsWith("\r") {
                        line = line.substring(0, line.length - 1)
                    }
                    lines.add(line)
                }
                cur.clear()
                if lines.length >= n {
                    stop = true
                }
            } else {
                if lines.length < n {
                    cur.writeUint8(c)
                }
            }
            i += 1
        }
        if !stop {
            got = fs.read(chunk, file_chunk())
        }
    }
    if !stop && cur.length() > 0 && lines.length < n {
        var tail = cur.textAt(0, cur.length())
        if tail.endsWith("\r") {
            tail = tail.substring(0, tail.length - 1)
        }
        lines.add(tail)
    }
    fs.close()
    file_writeLines(path, lines)
    return lines.length
}

/* 统计文件中某子串出现次数（流式：只保留 needle-1 字节跨块尾巴） */
export function file_countIn(path: string, needle: string): int {
    if needle.length == 0 {
        return 0
    }
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return 0
    }
    var n = 0
    var carry = ""
    var chunk = new Buffer()
    var got = fs.read(chunk, file_chunk())
    while got > 0 {
        var text = carry + chunk.textAt(0, got)
        var i = 0
        while i + needle.length <= text.length {
            if text.substring(i, needle.length) == needle {
                n += 1
                i += needle.length
            } else {
                i += 1
            }
        }
        /* 未扫描部分长度一定 < needle.length，避免跨块重复计数 */
        carry = text.substring(i, text.length - i)
        got = fs.read(chunk, file_chunk())
    }
    fs.close()
    return n
}
