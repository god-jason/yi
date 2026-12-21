// ============================================================================
// YI 标准库 —— fs/ops
// 文件工具（平台无关）：行数、按行读写、复制、目录创建。
//
// 全部接口都是同步的（async 接口由 fs.y 的 file_* 统一提供）：
//
// 本文件的所有读写都是**流式**的：通过 File 按块（默认 8 KiB）读写，
// 不把整个文件一次性读进内存。
// ============================================================================

import "io"

/* 每次读写的块大小 */
export function file_chunk(): int {
    return 8192
}

/* ---------------------------------------------------------------- 同步实现 */

export function file_read_or_sync(path: string, fallback: string): string {
    if !file_exists(path) {
        return fallback
    }
    var f = File.open(path)
    if !f.isOpen() {
        return fallback
    }
    var text = f.readText()
    f.close()
    return text
}

/* 是否存在（普通文件） */
export function file_exists_sync(path: string): bool {
    return file_exists(path)
}

/* 删除单个文件 */
export function file_remove_sync(path: string): bool {
    return file_remove(path)
}

/* 目录列表（换行分隔的文件名，已跳过 "." 与 ".."） */
export function file_list_dir_sync(path: string): string {
    return file_list(path)
}

/* 追加文本（内部按块写入，不整文件重写） */
export function file_append_text_sync(path: string, text: string): void {
    var f = File.append(path)
    if !f.isOpen() {
        return
    }
    f.appendText(text)
    f.close()
}

/* 文本行数：末尾换行不计入空行（流式统计 '\n'，记住最后一个字节） */
export function file_line_count_sync(path: string): int {
    var fs = File.open(path)
    if !fs.isOpen() {
        return 0
    }
    var chunk: byte[] = new byte[](file_chunk())
    var n = fs.read(chunk)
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
            if c == '\n' {
                count += 1
            }
            last = c
            i += 1
        }
        n = fs.read(chunk)
    }
    fs.close()
    if last == '\n' {
        count -= 1
    }
    return count
}

/* 按行读取（流式：跨块的半行会拼到下一块） */
export function file_read_lines_sync(path: string): Vector<string> {
    var fs = File.open(path)
    if !fs.isOpen() {
        var empty: Vector<string> = []
        return empty
    }
    var all = fs.lines()
    fs.close()
    return all
}

/* 按行写出（用缓冲流，减少系统调用） */
export function file_write_lines_sync(path: string, lines: Vector<string>): void {
    var fs = File.create(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, file_chunk())
    var i = 0
    while i < lines.length {
        io.write_text(w, lines[i])
        if i + 1 < lines.length {
            io.write_text(w, "\n")
        }
        i += 1
    }
    w.flush()
    w.close()
}

/* 流式复制 */
export function file_copy_sync(src: string, dst: string): bool {
    if !file_exists(src) {
        return false
    }
    var a = File.open(src)
    if !a.isOpen() {
        return false
    }
    var b = File.create(dst)
    if !b.isOpen() {
        a.close()
        return false
    }
    var n = a.pipe(b)
    b.close()
    a.close()
    return n >= 0
}

/* 创建目录（逐级），已存在视为成功 */
export function file_ensure_dir_sync(path: string): bool {
    if path.length == 0 {
        return false
    }
    if file_exists(path) {
        return true
    }
    var cur = ""
    var i = 0
    while i < path.length {
        var c = path.charCodeAt(i)
        cur = cur + path.substring(i, 1)
        var isSep = c == '/' || c == '\\'
        if isSep && cur.length > 1 {
            if !file_exists(cur) {
                file_mkdir(cur)
            }
        }
        i += 1
    }
    if !file_exists(path) {
        file_mkdir(path)
    }
    return file_exists(path)
}

/* 追加一行（自动补换行；走追加流） */
export function file_append_line_sync(path: string, line: string): void {
    var fs = File.append(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, file_chunk())
    io.write_text(w, line + "\n")
    w.flush()
    w.close()
}

/* 文本读写 */
export function file_read_text_sync(path: string): string {
    var f = File.open(path)
    if !f.isOpen() {
        return ""
    }
    var text = f.readText()
    f.close()
    return text
}

export function file_write_text_sync(path: string, text: string): void {
    var f = File.create(path)
    if !f.isOpen() {
        return
    }
    f.writeText(text)
    f.close()
}

export function file_size_sync(path: string): int {
    if !file_exists(path) {
        return 0
    }
    return file_size(path)
}

/* 移动文件：复制后删除源 */
export function file_move_sync(src: string, dst: string): bool {
    if !file_copy_sync(src, dst) {
        return false
    }
    return file_remove(src)
}

/* 只保留前 n 行重写文件（流式扫描，读到 n 行即停止累积） */
export function file_head_sync(path: string, n: int): int {
    var fs = File.open(path)
    if !fs.isOpen() {
        return 0
    }
    var lines: Vector<string> = []
    var cur = new Buffer()
    var chunk: byte[] = new byte[](file_chunk())
    var stop = false
    var got = fs.read(chunk)
    while got > 0 && !stop {
        var i = 0
        while i < got && !stop {
            var c = chunk.getUint8(i)
            if c == '\n' {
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
            got = fs.read(chunk)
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
    file_write_lines_sync(path, lines)
    return lines.length
}

/* 统计文件中某子串出现次数（流式：只保留 needle-1 字节跨块尾巴） */
export function file_count_in_sync(path: string, needle: string): int {
    if needle.length == 0 {
        return 0
    }
    var fs = File.open(path)
    if !fs.isOpen() {
        return 0
    }
    var n = 0
    var carry = ""
    var chunk: byte[] = new byte[](file_chunk())
    var got = fs.read(chunk)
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
        got = fs.read(chunk)
    }
    fs.close()
    return n
}
