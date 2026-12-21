// ============================================================================
// YI 标准库 —— fs/file_ext
// 文件工具（平台无关）：行数、按行读写、复制、目录创建。
//
// 异步优先（async / await）：
//   * 对外接口默认是 async（返回任务，需 await），在运行时以工作线程执行，
//     不阻塞调用者；无线程平台（linux/none）由运行时同步执行，语义一致；
//   * 每个接口同时提供 xxxSync 同步版本，供不支持 await 的场合
//     （入口初始化、同步适配层）使用；
//   * 模块内部实现统一走 xxxSync，避免无意义的线程开销。
//
// 本文件的所有读写都是**流式**的：通过 FileStream 按块（默认 8 KiB）读写，
// 不把整个文件一次性读进内存。
// ============================================================================

/* 每次读写的块大小 */
export function file_chunk(): int {
    return 8192
}

/* ---------------------------------------------------------------- 同步实现 */

export function file_read_or_sync(path: string, fallback: string): string {
    if rt_file_exists(path) == 0 {
        return fallback
    }
    return file_stream_read_text(path, file_chunk())
}

/* 是否存在（普通文件） */
export function file_exists_sync(path: string): bool {
    return rt_file_exists(path) != 0
}

/* 删除单个文件 */
export function file_remove_sync(path: string): bool {
    return rt_file_remove(path) != 0
}

/* 目录列表（换行分隔的文件名，已跳过 "." 与 ".."） */
export function file_list_dir_sync(path: string): string {
    return rt_file_list(path)
}

/* 追加文本（内部按块写入，不整文件重写） */
export function file_append_text_sync(path: string, text: string): void {
    file_stream_append_text(path, text)
}

/* 文本行数：末尾换行不计入空行（流式统计 '\n'，记住最后一个字节） */
export function file_line_count_sync(path: string): int {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return 0
    }
    var chunk: byte[] = new byte[](file_chunk())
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
export function file_read_lines_sync(path: string): Vector<string> {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        var empty: Vector<string> = []
        return empty
    }
    var lines = stream_lines(fs, file_chunk())
    fs.close()
    return lines
}

/* 按行写出（用缓冲流，减少系统调用） */
export function file_write_lines_sync(path: string, lines: Vector<string>): void {
    var fs = FileStream.create(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, file_chunk())
    var i = 0
    while i < lines.length {
        stream_write_text(w, lines[i])
        if i + 1 < lines.length {
            stream_write_text(w, "\n")
        }
        i += 1
    }
    w.flush()
    w.close()
}

/* 流式复制 */
export function file_copy_sync(src: string, dst: string): bool {
    if rt_file_exists(src) == 0 {
        return false
    }
    if file_stream_copy(src, dst, file_chunk()) < 0 {
        return false
    }
    return true
}

/* 创建目录（逐级），已存在视为成功 */
export function file_ensure_dir_sync(path: string): bool {
    if path.length == 0 {
        return false
    }
    if rt_file_exists(path) != 0 {
        return true
    }
    var cur = ""
    var i = 0
    while i < path.length {
        var c = path.charCodeAt(i)
        cur = cur + path.substring(i, 1)
        var isSep = c == 47 || c == 92
        if isSep && cur.length > 1 {
            if rt_file_exists(cur) == 0 {
                rt_os_mkdir(cur)
            }
        }
        i += 1
    }
    if rt_file_exists(path) == 0 {
        rt_os_mkdir(path)
    }
    return rt_file_exists(path) != 0
}

/* 追加一行（自动补换行；走追加流） */
export function file_append_line_sync(path: string, line: string): void {
    var fs = FileStream.append(path)
    if !fs.isOpen() {
        return
    }
    var w = new BufferedWriter(fs, file_chunk())
    stream_write_text(w, line + "\n")
    w.flush()
    w.close()
}

/* 文本读写 */
export function file_read_text_sync(path: string): string {
    return file_stream_read_text(path, file_chunk())
}

export function file_write_text_sync(path: string, text: string): void {
    file_stream_write_text(path, text)
}

export function file_size_sync(path: string): int {
    if rt_file_exists(path) == 0 {
        return 0
    }
    return rt_file_size(path)
}

/* 移动文件：复制后删除源 */
export function file_move_sync(src: string, dst: string): bool {
    if !file_copy_sync(src, dst) {
        return false
    }
    return rt_file_remove(src) != 0
}

/* 只保留前 n 行重写文件（流式扫描，读到 n 行即停止累积） */
export function file_head_sync(path: string, n: int): int {
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return 0
    }
    var lines: Vector<string> = []
    var cur = new Buffer()
    var chunk: byte[] = new byte[](file_chunk())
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
    file_write_lines_sync(path, lines)
    return lines.length
}

/* 统计文件中某子串出现次数（流式：只保留 needle-1 字节跨块尾巴） */
export function file_count_in_sync(path: string, needle: string): int {
    if needle.length == 0 {
        return 0
    }
    var fs = FileStream.open(path)
    if !fs.isOpen() {
        return 0
    }
    var n = 0
    var carry = ""
    var chunk: byte[] = new byte[](file_chunk())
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

/* ---------------------------------------------------------------- 异步接口 */

/* 读整个文本文件；不存在时返回 fallback */
export async function file_readOr(path: string, fallback: string): string {
    return file_read_or_sync(path, fallback)
}

/* 文本行数 */
export async function file_lineCount(path: string): int {
    return file_line_count_sync(path)
}

/* 按行读取 */
export async function file_readLines(path: string): Vector<string> {
    return file_read_lines_sync(path)
}

/* 按行写出 */
export async function file_writeLines(path: string, lines: Vector<string>): void {
    file_write_lines_sync(path, lines)
}

/* 流式复制 */
export async function file_copy(src: string, dst: string): bool {
    return file_copy_sync(src, dst)
}

/* 创建目录（逐级） */
export async function file_ensureDir(path: string): bool {
    return file_ensure_dir_sync(path)
}

/* 追加一行 */
export async function file_appendLine(path: string, line: string): void {
    file_append_line_sync(path, line)
}

/* 读整个文本文件 */
export async function file_readText(path: string): string {
    return file_read_text_sync(path)
}

/* 写整个文本文件 */
export async function file_writeText(path: string, text: string): void {
    file_write_text_sync(path, text)
}

/* 文件大小 */
export async function file_size(path: string): int {
    return file_size_sync(path)
}

/* 移动文件 */
export async function file_move(src: string, dst: string): bool {
    return file_move_sync(src, dst)
}

/* 只保留前 n 行 */
export async function file_head(path: string, n: int): int {
    return file_head_sync(path, n)
}

/* 统计子串出现次数 */
export async function file_countIn(path: string, needle: string): int {
    return file_count_in_sync(path, needle)
}
