// ============================================================================
// YI 编译器 —— 库编译缓存（.yar）
//
// modules/runtime/ 与 modules/<包>/ 在首次编译时各生成一个 COFF 目标文件，连同
// 源文件指纹一起写入 .yar 缓存文件；之后同一目标再次编译时，指纹一致就直接
// 复用缓存的目标文件，跳过这些文件的代码生成与汇编。
//
// .yar 文件格式（小端）：
//   "YIAR"   u32 版本(1)   u32 编译器指纹   string 目标三元组
//   u32 源文件数   [u32 内容哈希] * 源文件数
//   u32 对象长度   对象字节（COFF）
//
// 其中 string 编码为 u32 长度 + 原始字节。
// ============================================================================

import "fs"
/* 整包导入：符号写「包名.名字」 */

/* 字符串读写（带长度前缀；逐字节写入，两种运行时都支持） */
function yar_writeStr(b: Buffer, s: string): void {
    b.writeUint32LE(s.length)
    var i = 0
    while i < s.length {
        b.writeUint8(s.charCodeAt(i) & 255)
        i += 1
    }
}

function yar_readStr(b: Buffer, at: int): string {
    var n = b.getUint32(at)
    if at + 4 + n > b.length() {
        return ""
    }
    return b.textAt(at + 4, n)
}

/* FNV-1a 32 位内容哈希（源文件指纹） */
function yar_hashFile(path: string): int {
    if !fileExists(path) {
        return 0
    }
    var bytes = fileReadBytes(path)
    if bytes == nil {
        return 0
    }
    var h = 2166136261
    var n = bytes.length()
    var i = 0
    while i < n {
        h = ((h ^ bytes.getUint8(i)) * 16777619) & 4294967295
        i += 1
    }
    return h
}

/* 同一批源文件的内容哈希列表 */
function yar_hashes(files: Vector<string>): Vector<int> {
    var out: Vector<int> = []
    for f in files {
        out.add(yar_hashFile(f))
    }
    return out
}

class YarCache {
    var dir: string = ""

    init(dir: string) {
        this.dir = dir
    }

    /* 确保缓存目录存在（含一级父目录） */
    prepare(): void {
        if this.dir.length == 0 {
            return
        }
        if fileExists(this.dir) {
            return
        }
        var slash = this.dir.indexOf("/")
        if slash <= 0 {
            slash = this.dir.indexOf("\\")
        }
        if slash > 0 {
            var parent = this.dir.substring(0, slash)
            if parent.length > 0 && !fileExists(parent) {
                fs.file_mkdir(parent)
            }
        }
        fs.file_mkdir(this.dir)
    }

    pathOf(unit: string, target: string): string {
        var name = unit
        if name.length == 0 {
            name = "user"
        }
        return this.dir + "/" + name + "." + target + ".yar"
    }

    /* 命中则返回 COFF 对象字节，否则返回 nil */
    load(unit: string, target: string, buildId: int, hashes: Vector<int>): Buffer {
        var p = this.pathOf(unit, target)
        if !fileExists(p) {
            return nil
        }
        var b = fileReadBytes(p)
        if b == nil || b.length() < 24 {
            return nil
        }
        if b.textAt(0, 4) != "YIAR" {
            return nil
        }
        var at = 4
        if b.getUint32(at) != 1 {
            return nil
        }
        at += 4
        if b.getUint32(at) != buildId {
            return nil
        }
        at += 4
        var tgt = yar_readStr(b, at)
        at += 4 + tgt.length
        if tgt != target {
            return nil
        }
        var n = b.getUint32(at)
        at += 4
        if n != hashes.length {
            return nil
        }
        var i = 0
        while i < n {
            if b.getUint32(at) != hashes[i] {
                return nil
            }
            at += 4
            i += 1
        }
        var len = b.getUint32(at)
        at += 4
        if at + len > b.length() {
            return nil
        }
        var out = new Buffer()
        out.appendBytes(b, at, len)
        return out
    }

    save(unit: string, target: string, buildId: int, hashes: Vector<int>, obj: Buffer): void {
        if obj == nil {
            return
        }
        this.prepare()
        var b = new Buffer()
        b.writeUint8(89)
        b.writeUint8(73)
        b.writeUint8(65)
        b.writeUint8(82)
        b.writeUint32LE(1)
        b.writeUint32LE(buildId)
        yar_writeStr(b, target)
        b.writeUint32LE(hashes.length)
        for h in hashes {
            b.writeUint32LE(h)
        }
        b.writeUint32LE(obj.length())
        b.appendBytes(obj, 0, obj.length())
        fileWriteBytes(this.pathOf(unit, target), b)
    }
}
