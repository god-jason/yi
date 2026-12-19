// ============================================================================
// YI 标准库 —— stream/stream
//
// 统一字节流抽象（对应设计文档 22.7）。所有 IO（文件、网络、内存）都通过同一
// 组接口接入，调用方只依赖 Stream：
//
//   read(buf, size)  → int   读入 buf（调用方提供并复用），返回实际字节数；
//                            0 = EOF；负数 = 错误
//   write(buf)       → int   写出 buf 的前 length() 字节，返回实际写入字节数；
//                            写不完时调用方继续写剩余部分
//   seek(off, whence)→ int   返回新的绝对位置；不支持定位的流返回 -1
//   flush()                  刷出缓冲
//   close()                  关闭（必须幂等）
//
// 具体实现：
//   modules/stream/memory_stream.y    MemoryStream（内存流，可 seek）
//   modules/stream/buffered_stream.y  BufferedReader / BufferedWriter（装饰流）
//   modules/fs/file_stream.y          FileStream（文件流，可 seek）
//   modules/net/net_stream.y          NetStream（TCP 流，不可 seek）
// ============================================================================

/* 定位起点（与 C 的 SEEK_SET/CUR/END 一致） */
export enum SeekWhence: int {
    BEGIN = 0
    CURRENT = 1
    END = 2
}

/* 只读/只写/定位/刷新/关闭：五个细粒度接口，便于只依赖其中一部分 */
export interface Reader {
    read(buf: Buffer, size: int): int
}

export interface Writer {
    write(buf: Buffer): int
}

export interface Seeker {
    seek(offset: int, whence: int): int
}

export interface Flusher {
    flush(): void
}

export interface Closer {
    close(): void
}

/* 完整流：上述五个接口的组合体（YI 暂不支持接口聚合，这里直接声明全部方法） */
export interface Stream {
    read(buf: Buffer, size: int): int
    write(buf: Buffer): int
    seek(offset: int, whence: int): int
    flush(): void
    close(): void
}

/* ---------------------------------------------------------------- 工具函数 */

/* 读到手尾：返回累积的 Buffer（内部按 chunk 分块，不一次性预估文件大小） */
export function stream_readAll(s: Stream, chunk: int): Buffer {
    var out = new Buffer()
    var size = chunk
    if size <= 0 {
        size = 8192
    }
    var tmp = new Buffer()
    var n = s.read(tmp, size)
    while n > 0 {
        out.appendBytes(tmp, 0, n)
        n = s.read(tmp, size)
    }
    return out
}

/* 读到 EOF 并转成文本 */
export function stream_readText(s: Stream, chunk: int): string {
    var b = stream_readAll(s, chunk)
    return b.textAt(0, b.length())
}

/* 精确读 n 字节（不足 n 表示已到 EOF，返回实际读到的内容） */
export function stream_readExact(s: Stream, n: int): Buffer {
    var out = new Buffer()
    var left = n
    var tmp = new Buffer()
    while left > 0 {
        var got = s.read(tmp, left)
        if got <= 0 {
            break
        }
        out.appendBytes(tmp, 0, got)
        left -= got
    }
    return out
}

/* 写出整段文本，返回实际写入字节数 */
export function stream_writeText(s: Stream, text: string): int {
    var b = new Buffer()
    b.writeString(text)
    return stream_writeAll(s, b)
}

/* 写出整个 Buffer，处理"只写入一部分"的情况 */
export function stream_writeAll(s: Stream, b: Buffer): int {
    var n = b.length()
    if n <= 0 {
        return 0
    }
    var done = 0
    while done < n {
        var part = new Buffer()
        part.appendBytes(b, done, n - done)
        var w = s.write(part)
        if w <= 0 {
            return done
        }
        done += w
    }
    return done
}

/* src 全部搬到 dst，返回搬运的字节数 */
export function stream_copy(src: Stream, dst: Stream, chunk: int): int {
    var size = chunk
    if size <= 0 {
        size = 8192
    }
    var total = 0
    var tmp = new Buffer()
    var n = src.read(tmp, size)
    while n > 0 {
        var done = 0
        while done < n {
            var part = new Buffer()
            part.appendBytes(tmp, done, n - done)
            var w = dst.write(part)
            if w <= 0 {
                return total
            }
            done += w
            total += w
        }
        n = src.read(tmp, size)
    }
    return total
}

/* 丢弃剩余内容，返回丢弃的字节数 */
export function stream_discard(s: Stream, chunk: int): int {
    var size = chunk
    if size <= 0 {
        size = 8192
    }
    var total = 0
    var tmp = new Buffer()
    var n = s.read(tmp, size)
    while n > 0 {
        total += n
        n = s.read(tmp, size)
    }
    return total
}

/* 按行读取一行（\n 分隔，去掉行尾 \r）。EOF 或空行都返回 ""，
 * 需要区分时用 stream_readLineInto 的返回值（0 = EOF，1 = 有内容）。 */
export function stream_readLineInto(s: Stream, maxBytes: int): string {
    var one = new Buffer()
    var out = new Buffer()
    var limit = maxBytes
    if limit <= 0 {
        limit = 1048576
    }
    var n = s.read(one, 1)
    while n > 0 {
        var c = one.getUint8(0)
        if c == 10 {
            break
        }
        out.writeUint8(c)
        if out.length() >= limit {
            break
        }
        n = s.read(one, 1)
    }
    var line = out.textAt(0, out.length())
    if line.endsWith("\r") {
        return line.substring(0, line.length - 1)
    }
    return line
}

export function stream_readLine(s: Stream): string {
    return stream_readLineInto(s, 0)
}

/* 文本行：按行流式读取整个流（去掉行尾 \r，末尾换行不产生空行） */
export function stream_lines(s: Stream, chunk: int): Array<string> {
    var out: Array<string> = []
    var size = chunk
    if size <= 0 {
        size = 8192
    }
    var cur = new Buffer()
    var tmp = new Buffer()
    var n = s.read(tmp, size)
    while n > 0 {
        var i = 0
        while i < n {
            var c = tmp.getUint8(i)
            if c == 10 {
                var line = cur.textAt(0, cur.length())
                if line.endsWith("\r") {
                    line = line.substring(0, line.length - 1)
                }
                out.add(line)
                cur.clear()
            } else {
                cur.writeUint8(c)
            }
            i += 1
        }
        n = s.read(tmp, size)
    }
    if cur.length() > 0 {
        var tail = cur.textAt(0, cur.length())
        if tail.endsWith("\r") {
            tail = tail.substring(0, tail.length - 1)
        }
        out.add(tail)
    }
    return out
}

/* 用流读取一个文件的全部文本（便捷入口，等价于 FileStream + stream_readText） */
export function stream_joinLines(lines: Array<string>): string {
    var text = ""
    var i = 0
    while i < lines.length {
        text = text + lines[i]
        if i + 1 < lines.length {
            text = text + "\n"
        }
        i += 1
    }
    return text
}
