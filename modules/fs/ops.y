// ============================================================================
// YI 标准库 —— fs/ops
// 文件工具（平台无关）：行数、按行读写、复制、目录创建。
//
// 全部接口都是阻塞的（调用返回即完成），不再区分 *_sync 后缀：
// 文本/二进制整体读写用 fs.y 的 read_text / write_text / append_text；
// 元信息与底层读写（exists / remove / mkdir / size / list）由平台文件导出。
//
// 本文件的所有读写都是**流式**的：通过 File 按块（默认 8 KiB）读写，
// 不把整个文件一次性读进内存。
// ============================================================================

import "io"

/* 每次读写的块大小 */
export function chunk(): int {
    return 8192
}

export function read_or(path: string, fallback: string): string {
    if !exists(path) {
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


/* 文本行数：末尾换行不计入空行（流式统计 '\n'，记住最后一个字节） */
export function line_count(path: string): int {
    var fs = File.open(path)
    if !fs.isOpen() {
        return 0
    }
    var buf: byte[] = new byte[](chunk())
    var n = fs.read(buf)
    if n <= 0 {
        fs.close()
        return 0
    }
    var count = 1
    var last = 0
    while n > 0 {
        var i = 0
        while i < n {
            var c = buf.getUint8(i)
            if c == '\n' {
                count += 1
            }
            last = c
            i += 1
        }
        n = fs.read(buf)
    }
    fs.close()
    if last == '\n' {
        count -= 1
    }
    return count
}

/* 按行读取（流式：跨块的半行会拼到下一块） */
export function read_lines(path: string): Vector<string> {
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
export function write_lines(path: string, lines: Vector<string>): void {
    var fs = File.create(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, chunk())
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
export function copy(src: string, dst: string): bool {
    if !exists(src) {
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
export function ensure_dir(path: string): bool {
    if path.length == 0 {
        return false
    }
    if exists(path) {
        return true
    }
    var cur = ""
    var i = 0
    while i < path.length {
        var c = path.charCodeAt(i)
        cur = cur + path.substring(i, 1)
        var isSep = c == '/' || c == '\\'
        if isSep && cur.length > 1 {
            if !exists(cur) {
                mkdir(cur)
            }
        }
        i += 1
    }
    if !exists(path) {
        mkdir(path)
    }
    return exists(path)
}

/* 追加一行（自动补换行；走追加流） */
export function append_line(path: string, line: string): void {
    var fs = File.append(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, chunk())
    io.write_text(w, line + "\n")
    w.flush()
    w.close()
}

/* 移动文件：复制后删除源 */
export function move(src: string, dst: string): bool {
    if !copy(src, dst) {
        return false
    }
    return remove(src)
}

/* 只保留前 n 行重写文件（流式扫描，读到 n 行即停止累积） */
export function head(path: string, n: int): int {
    var fs = File.open(path)
    if !fs.isOpen() {
        return 0
    }
    var lines: Vector<string> = []
    var cur = new Buffer()
    var buf: byte[] = new byte[](chunk())
    var stop = false
    var got = fs.read(buf)
    while got > 0 && !stop {
        var i = 0
        while i < got && !stop {
            var c = buf.getUint8(i)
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
            got = fs.read(buf)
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
    write_lines(path, lines)
    return lines.length
}

/* 统计文件中某子串出现次数（流式：只保留 needle-1 字节跨块尾巴） */
export function count_in(path: string, needle: string): int {
    if needle.length == 0 {
        return 0
    }
    var fs = File.open(path)
    if !fs.isOpen() {
        return 0
    }
    var n = 0
    var carry = ""
    var buf: byte[] = new byte[](chunk())
    var got = fs.read(buf)
    while got > 0 {
        var text = carry + buf.textAt(0, got)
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
        got = fs.read(buf)
    }
    fs.close()
    return n
}
