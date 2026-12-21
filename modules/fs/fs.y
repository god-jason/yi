// ============================================================================
// YI 标准库 —— fs/fs
//
// 文件系统对外接口：把 fs_<os>.y 的原始操作（fs_*）封装成字符串/Buffer 版本。
//
//   file_exists / file_remove / file_rename / file_mkdir / file_size / file_list
//   file_read_text / file_write_text / file_append_text      文本（流式按块读写）
//   file_read_bytes / file_write_bytes / file_append_bytes   二进制（Buffer）
//
// 流式实现：文本与二进制读写都通过 File 类按块（默认 8 KiB）搬运，大文件不会
// 整体读进内存；需要更细的控制时直接用 File。
// ============================================================================

import "reflect"
/* 默认块大小 */
const FILE_CHUNK: int = 8192

/* ------------------------------------------------------------ 元信息 */

export function file_exists(path: string): bool {
    return fs_exists(path) != 0
}

export function file_remove(path: string): bool {
    return fs_remove(path) != 0
}

export function file_rename(src: string, dst: string): bool {
    return fs_rename(src, dst) != 0
}

/* 创建目录（不递归）；已存在视为成功 */
export function file_mkdir(path: string): bool {
    if fs_mkdir(path) != 0 {
        return true
    }
    return fs_exists(path) != 0
}

/* 文件大小（字节）；不存在返回 -1 */
export function file_size(path: string): int {
    return fs_size(path)
}

/* 目录列表：换行分隔的文件名（跳过 "." 与 ".."）；不可读返回 "" */
export function file_list(path: string): string {
    return fs_list(path)
}

/* ------------------------------------------------------------ 文本 */

/* 读整个文本文件（流式按块读取）；不存在返回 "" */
export function file_read_text(path: string): string {
    var f = File.open(path)
    if !f.isOpen() {
        return ""
    }
    var text = f.readText()
    f.close()
    return text
}

/* 写整个文本文件（覆盖） */
export function file_write_text(path: string, text: string): void {
    var f = File.create(path)
    if !f.isOpen() {
        return
    }
    f.writeText(text)
    f.close()
}

/* 追加文本到文件尾 */
export function file_append_text(path: string, text: string): void {
    var f = File.append(path)
    if !f.isOpen() {
        return
    }
    f.appendText(text)
    f.close()
}

/* ------------------------------------------------------------ 二进制 */

/* 读整个文件到 Buffer；不存在返回空 Buffer */
export function file_read_bytes(path: string): Buffer {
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
export function file_write_bytes(path: string, buf: Buffer): void {
    var f = File.create(path)
    if !f.isOpen() {
        return
    }
    var off = 0
    var n = buf.length()
    var data = rt_mem_load(buf, reflect.RtOff.Data)
    while off < n {
        var w = fs_write(f.h, data + off, n - off)
        if w <= 0 {
            break
        }
        off += w
    }
    f.close()
}

/* 追加 Buffer 的前 length 字节 */
export function file_append_bytes(path: string, buf: Buffer): void {
    var f = File.append(path)
    if !f.isOpen() {
        return
    }
    var off = 0
    var n = buf.length()
    var data = rt_mem_load(buf, reflect.RtOff.Data)
    while off < n {
        var w = fs_write(f.h, data + off, n - off)
        if w <= 0 {
            break
        }
        off += w
    }
    f.close()
}
