// ============================================================================
// YI 标准库 —— fs/fs
//
// 文件系统：文本/二进制级别的读写（字符串 / Buffer 版本）。
//
//   read_text / write_text / append_text      文本（流式按块读写）
//   read_bytes / write_bytes / append_bytes   二进制（Buffer）
//
// 命名：包内函数不带 file_/fs_ 前缀（调用方写 fs.exists、fs.read_text）。
// 元信息与底层读写（open/read/write/seek/close/flush/exists/remove/rename/
// mkdir/size/list）由平台文件 fs_<os>.y 直接实现并导出，这里不再做一层转发。
//
// 流式实现：文本与二进制读写都通过 File 类按块（默认 8 KiB）搬运，大文件不会
// 整体读进内存；需要更细的控制时直接用 File。
// ============================================================================

import "reflect"
/* 默认块大小 */
const FILE_CHUNK: int = 8192

/* ------------------------------------------------------------ 文本 */

/* 读整个文本文件（流式按块读取）；不存在返回 "" */
export function read_text(path: string): string {
    var f = File.open(path)
    if !f.isOpen() {
        return ""
    }
    var text = f.readText()
    f.close()
    return text
}

/* 写整个文本文件（覆盖） */
export function write_text(path: string, text: string): void {
    var f = File.create(path)
    if !f.isOpen() {
        return
    }
    f.writeText(text)
    f.close()
}

/* 追加文本到文件尾 */
export function append_text(path: string, text: string): void {
    var f = File.append(path)
    if !f.isOpen() {
        return
    }
    f.appendText(text)
    f.close()
}

/* ------------------------------------------------------------ 二进制 */

/* 读整个文件到 Buffer；不存在返回空 Buffer */
export function read_bytes(path: string): Buffer {
    var b = new Buffer()
    var f = File.open(path)
    if !f.isOpen() {
        return b
    }
    var size = f.size()
    if size > 0 {
        b.reserve(size + 1)
    }
    var chunk: byte[] = new byte[](FILE_CHUNK)
    var n = f.read(chunk)
    while n > 0 {
        b.writeBytes(chunk.slice(0, n))
        n = f.read(chunk)
    }
    f.close()
    return b
}

/* 写 Buffer 的前 length 字节（覆盖） */
export function write_bytes(path: string, buf: Buffer): void {
    var f = File.create(path)
    if !f.isOpen() {
        return
    }
    var off = 0
    var n = buf.length()
    var data = *((Ptr<int>)((int)buf + reflect.Off.Data))
    while off < n {
        var w = write(f.h, data + off, n - off)
        if w <= 0 {
            break
        }
        off += w
    }
    f.close()
}

/* 追加 Buffer 的前 length 字节 */
export function append_bytes(path: string, buf: Buffer): void {
    var f = File.append(path)
    if !f.isOpen() {
        return
    }
    var off = 0
    var n = buf.length()
    var data = *((Ptr<int>)((int)buf + reflect.Off.Data))
    while off < n {
        var w = write(f.h, data + off, n - off)
        if w <= 0 {
            break
        }
        off += w
    }
    f.close()
}
