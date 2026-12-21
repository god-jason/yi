// ============================================================================
// YI 标准库 —— fs/file
//
// File：文件字节流（实现 io 包的 Stream 接口方法集）。
//   var f = File.open("a.txt")        // 只读（"rb"）
//   var f = File.create("b.txt")      // 覆盖写（"wb"）
//   var f = File.append("c.log")      // 追加（"ab"）
//   var f = File.readWrite("d.bin")   // 读写（"r+b"）
//
// 流式读写：read(buf) 只读 buf.length 字节，write(buf) 只写 buf 的长度，
// 大文件不会被整体读进内存。seek 支持 SEEK_SET/CUR/END（不支持定位返回 -1）。
// 离开作用域时 deinit 会自动 close（幂等），也可以显式 close。
//
// 便捷方法（都基于流式工具，不会把整个文件一次性读进内存）：
//   readText() / readAll()        读到 EOF 的文本 / 字节数组
//   writeText(t) / appendText(t)  写出 / 追加文本，返回写入字节数
//   pipe(dst)                      剩余内容搬到另一个流，返回字节数
//   lines()                        按行读取（去掉行尾 \r）
// ============================================================================

import "io"

export class File {
    var h: int = -1
    var path: string = ""
    var closed: bool = false

    init(p: string, mode: string) {
        this.path = p
        this.h = fs_open(p, mode)
    }

    /* 只读打开 */
    static open(p: string): File {
        return new File(p, "rb")
    }

    /* 创建/覆盖写 */
    static create(p: string): File {
        return new File(p, "wb")
    }

    /* 追加写 */
    static append(p: string): File {
        return new File(p, "ab")
    }

    /* 读写打开（文件必须存在） */
    static readWrite(p: string): File {
        return new File(p, "r+b")
    }

    isOpen(): bool {
        return !this.closed && this.h > 0
    }

    /* 剩余长度（当前位置到文件尾；不可 seek 时返回 -1） */
    remaining(): int {
        if !this.isOpen() {
            return -1
        }
        var cur = fs_seek(this.h, 0, io.SeekWhence.CURRENT)
        if cur < 0 {
            return -1
        }
        var end = fs_seek(this.h, 0, io.SeekWhence.END)
        if end < 0 {
            return -1
        }
        fs_seek(this.h, cur, io.SeekWhence.BEGIN)
        return end - cur
    }

    size(): int {
        if !this.isOpen() {
            return -1
        }
        var cur = fs_seek(this.h, 0, io.SeekWhence.CURRENT)
        var end = fs_seek(this.h, 0, io.SeekWhence.END)
        if cur >= 0 && end >= 0 {
            fs_seek(this.h, cur, io.SeekWhence.BEGIN)
        }
        return end
    }

    /* 读至多 buf.length 字节进 buf，返回实际字节数（0 = EOF，<0 = 错误） */
    read(buf: byte[]): int {
        if !this.isOpen() || buf == nil {
            return -1
        }
        if buf.length <= 0 {
            return 0
        }
        return fs_read(this.h, buf.data, buf.length)
    }

    /* 写出 buf 的全部字节，返回实际写入字节数 */
    write(buf: byte[]): int {
        if !this.isOpen() || buf == nil {
            return -1
        }
        return fs_write(this.h, buf.data, buf.length)
    }

    seek(offset: int, whence: int): int {
        if !this.isOpen() {
            return -1
        }
        return fs_seek(this.h, offset, whence)
    }

    flush(): void {
        if this.isOpen() {
            fs_flush(this.h)
        }
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        if this.h > 0 {
            fs_close(this.h)
        }
        this.h = -1
    }

    /* ------------------------------------------------------------ 便捷方法 */

    /* 读到 EOF 的文本（流式按块读取） */
    readText(): string {
        if !this.isOpen() {
            return ""
        }
        var b = io.read_all(this, 8192)
        return b.textAt(0, b.length)
    }

    /* 读到 EOF 的字节数组 */
    readAll(): byte[] {
        if !this.isOpen() {
            return new byte[](0)
        }
        return io.read_all(this, 8192)
    }

    /* 写出整段文本，返回写入字节数 */
    writeText(text: string): int {
        if !this.isOpen() {
            return -1
        }
        return io.write_text(this, text)
    }

    /* 追加文本（File.append 打开的流直接写到文件尾） */
    appendText(text: string): int {
        if !this.isOpen() {
            return -1
        }
        return io.write_text(this, text)
    }

    /* 把剩余内容搬到 dst，返回搬运的字节数 */
    pipe(dst: io.Stream): int {
        if !this.isOpen() || dst == nil {
            return -1
        }
        return io.copy(this, dst, 8192)
    }

    /* 按行读取剩余内容（去掉行尾 \r，末尾换行不产生空行） */
    lines(): Vector<string> {
        if !this.isOpen() {
            var empty: Vector<string> = []
            return empty
        }
        return io.lines(this, 8192)
    }

    deinit() {
        this.close()
    }
}
