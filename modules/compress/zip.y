// ============================================================================
// YI 标准库 —— compress/zip
//
// ZIP 归档读写（纯 YI 实现，method=0 存储）：
//   var zw = new ZipWriter()
//   zw.add("a.txt", from_string("hello"))
//   var bytes = zw.bytes()
//
//   zip_entries(bytes)          条目名列表
//   zip_read(bytes, "a.txt")    读出某个条目的字节（没有返回空数组）
//   zip_has(bytes, name)        是否存在
//
// 结构与 PKWARE APPNOTE 一致：本地文件头 + 数据 + 中央目录 + EOCD。
// 只实现存储（不压缩），能被任何标准 unzip 工具解开。
// ============================================================================

import "crypto"
export class ZipWriter {
    var body: Buffer
    var central: Buffer
    var count: int = 0

    init() {
        this.body = new Buffer()
        this.central = new Buffer()
    }

    /* 追加一个条目（存储，不压缩） */
    add(name: string, data: byte[]): void {
        var n = 0
        if data != nil {
            n = data.length
        }
        var crc = 0
        if n > 0 {
            crc = crypto.crc32_bytes(data)
        }
        var off = this.body.length()
        /* 本地文件头 */
        this.body.writeUint32LE(67324752)          /* 0x04034b50 */
        this.body.writeUint16LE(20)
        this.body.writeUint16LE(0)
        this.body.writeUint16LE(0)                 /* method = 0（存储） */
        this.body.writeUint16LE(0)                 /* time */
        this.body.writeUint16LE(0)                 /* date */
        this.body.writeUint32LE(crc)
        this.body.writeUint32LE(n)
        this.body.writeUint32LE(n)
        this.body.writeUint16LE(name.length)
        this.body.writeUint16LE(0)
        this.body.writeString(name)
        if n > 0 {
            this.body.writeBytes(data)
        }
        /* 中央目录项 */
        this.central.writeUint32LE(33639248)       /* 0x02014b50 */
        this.central.writeUint16LE(20)
        this.central.writeUint16LE(20)
        this.central.writeUint16LE(0)
        this.central.writeUint16LE(0)
        this.central.writeUint16LE(0)
        this.central.writeUint16LE(0)
        this.central.writeUint32LE(crc)
        this.central.writeUint32LE(n)
        this.central.writeUint32LE(n)
        this.central.writeUint16LE(name.length)
        this.central.writeUint16LE(0)
        this.central.writeUint16LE(0)
        this.central.writeUint16LE(0)
        this.central.writeUint16LE(0)
        this.central.writeUint32LE(0)
        this.central.writeUint32LE(off)
        this.central.writeString(name)
        this.count += 1
    }

    /* 归档字节：数据区 + 中央目录 + 目录结束记录 */
    bytes(): byte[] {
        var out = new Buffer()
        out.writeBytes(this.body.bytes())
        var cdOff = this.body.length()
        out.writeBytes(this.central.bytes())
        var cdSize = this.central.length()
        out.writeUint32LE(101010256)               /* 0x06054b50 */
        out.writeUint16LE(0)
        out.writeUint16LE(0)
        out.writeUint16LE(this.count)
        out.writeUint16LE(this.count)
        out.writeUint32LE(cdSize)
        out.writeUint32LE(cdOff)
        out.writeUint16LE(0)
        return out.bytes()
    }
}

/* 在字节里从 from 起找 4 字节小端签名 */
function zip_sigAt(b: byte[], at: int): int {
    if at < 0 || at + 3 >= b.length {
        return 0
    }
    return (b[at] & 255) + (b[at + 1] & 255) * 256 + (b[at + 2] & 255) * 65536 +
           (b[at + 3] & 255) * 16777216
}

function zip_u16(b: byte[], at: int): int {
    if at + 1 >= b.length {
        return 0
    }
    return (b[at] & 255) + (b[at + 1] & 255) * 256
}

function zip_u32(b: byte[], at: int): int {
    if at + 3 >= b.length {
        return 0
    }
    return (b[at] & 255) + (b[at + 1] & 255) * 256 + (b[at + 2] & 255) * 65536 +
           (b[at + 3] & 255) * 16777216
}

function zip_name(b: byte[], at: int, n: int): string {
    var buf = new Buffer()
    var i = 0
    while i < n && at + i < b.length {
        buf.writeUint8(b[at + i] & 255)
        i += 1
    }
    return buf.text()
}

/* 条目名列表（按中央目录顺序） */
export function zip_entries(b: byte[]): Vector<string> {
    var out: Vector<string> = []
    if b == nil {
        return out
    }
    var i = 0
    while i + 45 < b.length {
        if zip_sigAt(b, i) == 33639248 {
            var nameLen = zip_u16(b, i + 28)
            var extra = zip_u16(b, i + 30)
            var comment = zip_u16(b, i + 32)
            out.add(zip_name(b, i + 46, nameLen))
            i += 46 + nameLen + extra + comment
        } else {
            i += 1
        }
    }
    return out
}

/* 读一个条目；不存在返回空数组 */
export function zip_read(b: byte[], name: string): byte[] {
    if b == nil {
        return new byte[](0)
    }
    var i = 0
    while i + 30 < b.length {
        if zip_sigAt(b, i) != 67324752 {
            i += 1
            continue
        }
        var nameLen = zip_u16(b, i + 26)
        var extra = zip_u16(b, i + 28)
        var csize = zip_u32(b, i + 18)
        var cur = zip_name(b, i + 30, nameLen)
        var dataAt = i + 30 + nameLen + extra
        if cur == name {
            var out = new byte[](csize)
            var k = 0
            while k < csize && dataAt + k < b.length {
                out[k] = b[dataAt + k] & 255
                k += 1
            }
            return out
        }
        i = dataAt + csize
    }
    return new byte[](0)
}

export function zip_has(b: byte[], name: string): bool {
    for nm in zip_entries(b) {
        if nm == name {
            return true
        }
    }
    return false
}
