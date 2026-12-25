// ============================================================================
// YI 标准库 —— compress/xz
//
// 纯 YI 实现的 XZ 容器与 LZMA2 子集：
//   xz_compress(data)        生成标准 .xz 流（CRC32 校验，LZMA2 过滤器）
//   xz_decompress(xz)        解析 .xz 流
//   is_xz(data)              是否 xz 魔数（FD 37 7A 58 5A 00）
//
// 结构：Stream Header(12) + Block + Index + Stream Footer(12)。
//   * 编码端：单 Block，LZMA2 过滤器（ID 0x21），每 64 KiB 一个 chunk；
//     可压缩时用 LZMA 范围编码 chunk（control 0xE0），否则用未压缩 chunk
//     （control 0x01 + 大端 16 位长度）。
//   * 解码端：支持 LZMA2 未压缩 chunk 与 LZMA 范围编码 chunk、单过滤器
//     LZMA2、CRC32 校验（也跳过/忽略 CRC64 等其它校验字节）。
//
// 类封装：
//   var xw = new XzWriter(); var xz = xw.encode(data)
//   var xr = new XzReader(xz); xr.valid() / xr.decode()
// ============================================================================

import "crypto"

/* ------------------------------------------------------------ 通用辅助 */

class XzVli {
    var value: int = 0
    var next: int = 0
    var ok: bool = false
}

function xz_parse_vli(b: byte[], pos: int, end: int): XzVli {
    var r = new XzVli()
    var v = 0
    var shift = 0
    var p = pos
    var i = 0
    while i < 9 && p < end {
        var c = b[p] & 255
        p += 1
        if i > 0 && c == 0 {
            r.ok = false
            return r
        }
        v = v | ((c & 127) << shift)
        if (c & 128) == 0 {
            r.value = v
            r.next = p
            r.ok = true
            return r
        }
        shift += 7
        i += 1
    }
    r.ok = false
    return r
}

function xz_write_vli(buf: Buffer, v: int) {
    var x = v
    while x >= 128 {
        buf.writeUint8((x & 127) | 128)
        x = x >> 7
    }
    buf.writeUint8(x & 127)
}

function xz_slice(b: byte[], start: int, len: int): byte[] {
    var out = new byte[](len)
    var i = 0
    while i < len && start + i < b.length {
        out[i] = b[start + i] & 255
        i += 1
    }
    return out
}

function xz_write_u16be(buf: Buffer, v: int) {
    buf.writeUint8((v >> 8) & 255)
    buf.writeUint8(v & 255)
}

function xz_highbit(x: int): int {
    var b = 0
    var v = x
    while v > 1 {
        v = v >> 1
        b += 1
    }
    return b
}

function xz_fill_probs(n: int): int[] {
    var a = new int[](n)
    var i = 0
    while i < n {
        a[i] = 1024
        i += 1
    }
    return a
}

/* ------------------------------------------------------------ 压缩 */

/* LZMA2 未压缩 chunk 列表（每块最多 64 KiB） */
function xz_uncompressed_chunks(data: byte[], n: int): byte[] {
    var cd = new Buffer()
    var off = 0
    while off < n {
        var len = n - off
        if len > 65536 {
            len = 65536
        }
        cd.writeUint8(1)
        xz_write_u16be(cd, len - 1)
        var k = 0
        while k < len {
            cd.writeUint8(data[off + k] & 255)
            k += 1
        }
        off += len
    }
    cd.writeUint8(0)
    return cd.bytes()
}

/* ------------------------------------------------------------ LZMA 范围编码 */

class XzRangeEncoder {
    var out: Buffer
    var low: int = 0
    var range: int = 4294967295
    var cache: int = 0
    var cacheSize: int = 1

    init() {
        this.out = new Buffer()
        this.low = 0
        this.range = 4294967295
        this.cache = 0
        this.cacheSize = 1
    }

    shiftLow() {
        var lowHi = this.low >> 32
        var lowLo = this.low & 4294967295
        if lowHi != 0 || lowLo < 4278190080 {
            var temp = this.cache
            var carry = lowHi & 255
            while this.cacheSize > 0 {
                this.out.writeUint8((temp + carry) & 255)
                temp = 255
                this.cacheSize -= 1
            }
            this.cache = (lowLo >> 24) & 255
        }
        this.cacheSize += 1
        this.low = (lowLo << 8) & 4294967295
    }

    encodeBit(probs: int[], idx: int, bit: int) {
        var prob = probs[idx]
        var bound = (this.range >> 11) * prob
        if bit == 0 {
            this.range = bound
            probs[idx] = prob + ((2048 - prob) >> 5)
        } else {
            this.low += bound
            this.range -= bound
            probs[idx] = prob - (prob >> 5)
        }
        if this.range < 16777216 {
            this.range = this.range << 8
            this.shiftLow()
        }
    }

    encodeBitTree(probs: int[], offset: int, numBits: int, symbol: int) {
        var m = 1
        var i = numBits - 1
        while i >= 0 {
            var bit = (symbol >> i) & 1
            this.encodeBit(probs, offset + m, bit)
            m = (m << 1) | bit
            i -= 1
        }
    }

    encodeReverseTree(probs: int[], offset: int, numBits: int, symbol: int) {
        var m = 1
        var i = 0
        while i < numBits {
            var bit = (symbol >> i) & 1
            this.encodeBit(probs, offset + m, bit)
            m = (m << 1) | bit
            i += 1
        }
    }

    encodeDirectBits(value: int, n: int) {
        var i = n - 1
        while i >= 0 {
            this.range = this.range >> 1
            if ((value >> i) & 1) != 0 {
                this.low += this.range
            }
            if this.range < 16777216 {
                this.range = this.range << 8
                this.shiftLow()
            }
            i -= 1
        }
    }

    flush(): byte[] {
        var i = 0
        while i < 5 {
            this.shiftLow()
            i += 1
        }
        return this.out.bytes()
    }
}

function xz_state_lit(s: int): int {
    if s < 4 {
        return 0
    }
    if s < 10 {
        return s - 3
    }
    return s - 6
}

function xz_state_match(s: int): int {
    if s < 7 {
        return 7
    }
    return 10
}

function xz_state_rep(s: int): int {
    if s < 7 {
        return 8
    }
    return 11
}

function xz_state_shortrep(s: int): int {
    if s < 7 {
        return 9
    }
    return 11
}

/* 单个 LZMA2 压缩 chunk 的 LZMA 编码器（参数固定 lc=3 lp=0 pb=2） */
class XzLzmaEncoder {
    var data: byte[]
    var base: int = 0
    var n: int = 0
    var rc: XzRangeEncoder
    var state: int = 0
    var rep0: int = 0
    var rep1: int = 0
    var rep2: int = 0
    var rep3: int = 0
    var isMatch: int[] = []
    var isRep: int[] = []
    var isRepG0: int[] = []
    var isRepG1: int[] = []
    var isRepG2: int[] = []
    var isRep0Long: int[] = []
    var posSlot: int[] = []
    var posEnc: int[] = []
    var align: int[] = []
    var literal: int[] = []
    var lenChoice: int[] = []
    var lenChoice2: int[] = []
    var lenLow: int[] = []
    var lenMid: int[] = []
    var lenHigh: int[] = []
    var repLenChoice: int[] = []
    var repLenChoice2: int[] = []
    var repLenLow: int[] = []
    var repLenMid: int[] = []
    var repLenHigh: int[] = []

    init(data: byte[], base: int, n: int) {
        this.data = data
        this.base = base
        this.n = n
        this.rc = new XzRangeEncoder()
        this.state = 0
        this.rep0 = 0
        this.rep1 = 0
        this.rep2 = 0
        this.rep3 = 0
        this.isMatch = xz_fill_probs(192)
        this.isRep = xz_fill_probs(12)
        this.isRepG0 = xz_fill_probs(12)
        this.isRepG1 = xz_fill_probs(12)
        this.isRepG2 = xz_fill_probs(12)
        this.isRep0Long = xz_fill_probs(192)
        this.posSlot = xz_fill_probs(256)
        this.posEnc = xz_fill_probs(128)
        this.align = xz_fill_probs(16)
        this.literal = xz_fill_probs(6144)
        this.lenChoice = xz_fill_probs(1)
        this.lenChoice2 = xz_fill_probs(1)
        this.lenLow = xz_fill_probs(128)
        this.lenMid = xz_fill_probs(128)
        this.lenHigh = xz_fill_probs(256)
        this.repLenChoice = xz_fill_probs(1)
        this.repLenChoice2 = xz_fill_probs(1)
        this.repLenLow = xz_fill_probs(128)
        this.repLenMid = xz_fill_probs(128)
        this.repLenHigh = xz_fill_probs(256)
    }

    encodeLen(lm2: int, posState: int, isRep: bool) {
        var c1 = this.lenChoice
        var c2 = this.lenChoice2
        var low = this.lenLow
        var mid = this.lenMid
        var high = this.lenHigh
        if isRep {
            c1 = this.repLenChoice
            c2 = this.repLenChoice2
            low = this.repLenLow
            mid = this.repLenMid
            high = this.repLenHigh
        }
        if lm2 < 8 {
            this.rc.encodeBit(c1, 0, 0)
            this.rc.encodeBitTree(low, posState * 8, 3, lm2)
        } else if lm2 < 16 {
            this.rc.encodeBit(c1, 0, 1)
            this.rc.encodeBit(c2, 0, 0)
            this.rc.encodeBitTree(mid, posState * 8, 3, lm2 - 8)
        } else {
            this.rc.encodeBit(c1, 0, 1)
            this.rc.encodeBit(c2, 0, 1)
            this.rc.encodeBitTree(high, 0, 8, lm2 - 16)
        }
    }

    encodeDistance(d: int, lenToPosState: int) {
        var slot = 0
        if d < 4 {
            slot = d
        } else {
            var hb = xz_highbit(d)
            slot = 2 * hb + ((d >> (hb - 1)) & 1)
        }
        this.rc.encodeBitTree(this.posSlot, lenToPosState * 64, 6, slot)
        if slot >= 4 {
            var numDirect = (slot >> 1) - 1
            var base = (2 | (slot & 1)) << numDirect
            var reduced = d - base
            if slot < 14 {
                this.rc.encodeReverseTree(this.posEnc, base - slot - 1, numDirect,
                                          reduced)
            } else {
                this.rc.encodeDirectBits(reduced >> 4, numDirect - 4)
                this.rc.encodeReverseTree(this.align, 0, 4, reduced & 15)
            }
        }
    }

    encodeLiteral(pos: int, byteVal: int, matched: bool, matchByte: int) {
        var prevByte = 0
        if pos > 0 {
            prevByte = this.data[this.base + pos - 1] & 255
        }
        var litState = prevByte >> 5
        var off = litState * 768
        var sym = 1
        if matched {
            var mb = matchByte & 255
            while sym < 256 {
                var matchBit = (mb >> 7) & 1
                mb = mb << 1
                /* 当前树深度 = sym 的二进制位数；下一个待编码位下标为 8-位数 */
                var shift = 0
                var tmp = sym
                while tmp > 0 {
                    tmp = tmp >> 1
                    shift += 1
                }
                var bit = (byteVal >> (8 - shift)) & 1
                this.rc.encodeBit(this.literal, off + ((1 + matchBit) << 8) + sym, bit)
                sym = (sym << 1) | bit
                if matchBit != bit {
                    while sym < 256 {
                        var d2 = 0
                        var tmp2 = sym
                        while tmp2 > 0 {
                            tmp2 = tmp2 >> 1
                            d2 += 1
                        }
                        var b2 = (byteVal >> (8 - d2)) & 1
                        this.rc.encodeBit(this.literal, off + sym, b2)
                        sym = (sym << 1) | b2
                    }
                    return
                }
            }
        } else {
            var i = 7
            while i >= 0 {
                var bit2 = (byteVal >> i) & 1
                this.rc.encodeBit(this.literal, off + sym, bit2)
                sym = (sym << 1) | bit2
                i -= 1
            }
        }
    }

    matchLen(pos: int, d: int): int {
        if pos <= d {
            return 0
        }
        var cand = pos - d - 1
        var maxLen = this.n - pos
        if maxLen > 273 {
            maxLen = 273
        }
        var ml = 0
        while ml < maxLen &&
              (this.data[this.base + cand + ml] & 255) == (this.data[this.base + pos + ml] & 255) {
            ml += 1
        }
        return ml
    }

    hashAt(pos: int): int {
        var a = this.data[this.base + pos] & 255
        var b = this.data[this.base + pos + 1] & 255
        var c = this.data[this.base + pos + 2] & 255
        return (a * 257 + b * 263 + c * 17) & 65535
    }

    encode(): byte[] {
        var head = new int[](65536)
        var prev = new int[](this.n)
        var pos = 0
        while pos < this.n {
            var posState = pos & 3
            var bestRepIdx = -1
            var bestRepLen = 0
            if pos > this.rep0 {
                var l0 = this.matchLen(pos, this.rep0)
                if l0 > bestRepLen {
                    bestRepLen = l0
                    bestRepIdx = 0
                }
            }
            if pos > this.rep1 {
                var l1 = this.matchLen(pos, this.rep1)
                if l1 > bestRepLen {
                    bestRepLen = l1
                    bestRepIdx = 1
                }
            }
            if pos > this.rep2 {
                var l2 = this.matchLen(pos, this.rep2)
                if l2 > bestRepLen {
                    bestRepLen = l2
                    bestRepIdx = 2
                }
            }
            if pos > this.rep3 {
                var l3 = this.matchLen(pos, this.rep3)
                if l3 > bestRepLen {
                    bestRepLen = l3
                    bestRepIdx = 3
                }
            }
            var bestLen = 0
            var bestDist = 0
            if pos + 2 < this.n {
                var h = this.hashAt(pos)
                var candEnc = head[h]
                var chain = 0
                while candEnc != 0 && chain < 32 {
                    var cand = candEnc - 1
                    if pos - cand > 65536 {
                        break
                    }
                    var maxLen = this.n - pos
                    if maxLen > 273 {
                        maxLen = 273
                    }
                    var ml = 0
                    while ml < maxLen &&
                          (this.data[this.base + cand + ml] & 255) == (this.data[this.base + pos + ml] & 255) {
                        ml += 1
                    }
                    if ml >= 2 && ml > bestLen {
                        bestLen = ml
                        bestDist = pos - cand - 1
                    }
                    candEnc = prev[cand]
                    chain += 1
                }
            }
            var kind = 0
            var chosenLen = 0
            var chosenDist = 0
            var repIdx = 0
            if bestRepLen >= 2 && bestRepLen >= bestLen {
                kind = 2
                chosenLen = bestRepLen
                repIdx = bestRepIdx
            } else if bestLen >= 2 {
                kind = 1
                chosenLen = bestLen
                chosenDist = bestDist
            } else if pos > this.rep0 &&
                       (this.data[this.base + pos] & 255) ==
                       (this.data[this.base + pos - this.rep0 - 1] & 255) {
                kind = 3
                chosenLen = 1
            }
            if kind == 0 {
                this.rc.encodeBit(this.isMatch, this.state * 16 + posState, 0)
                var matched = this.state >= 7
                var mb = 0
                if matched && pos > this.rep0 {
                    mb = this.data[this.base + pos - this.rep0 - 1] & 255
                }
                this.encodeLiteral(pos, this.data[this.base + pos] & 255, matched, mb)
                this.state = xz_state_lit(this.state)
            } else if kind == 1 {
                this.rc.encodeBit(this.isMatch, this.state * 16 + posState, 1)
                this.rc.encodeBit(this.isRep, this.state, 0)
                this.encodeLen(chosenLen - 2, posState, false)
                var lps = chosenLen - 2
                if lps > 3 {
                    lps = 3
                }
                this.encodeDistance(chosenDist, lps)
                this.rep3 = this.rep2
                this.rep2 = this.rep1
                this.rep1 = this.rep0
                this.rep0 = chosenDist
                this.state = xz_state_match(this.state)
            } else if kind == 2 {
                this.rc.encodeBit(this.isMatch, this.state * 16 + posState, 1)
                this.rc.encodeBit(this.isRep, this.state, 1)
                if repIdx == 0 {
                    this.rc.encodeBit(this.isRepG0, this.state, 0)
                    this.rc.encodeBit(this.isRep0Long, this.state * 16 + posState, 1)
                    this.encodeLen(chosenLen - 2, posState, true)
                    this.state = xz_state_rep(this.state)
                } else {
                    this.rc.encodeBit(this.isRepG0, this.state, 1)
                    if repIdx == 1 {
                        this.rc.encodeBit(this.isRepG1, this.state, 0)
                        var tr = this.rep1
                        this.rep1 = this.rep0
                        this.rep0 = tr
                    } else {
                        this.rc.encodeBit(this.isRepG1, this.state, 1)
                        if repIdx == 2 {
                            this.rc.encodeBit(this.isRepG2, this.state, 0)
                            var tr2 = this.rep2
                            this.rep2 = this.rep1
                            this.rep1 = this.rep0
                            this.rep0 = tr2
                        } else {
                            this.rc.encodeBit(this.isRepG2, this.state, 1)
                            var tr3 = this.rep3
                            this.rep3 = this.rep2
                            this.rep2 = this.rep1
                            this.rep1 = this.rep0
                            this.rep0 = tr3
                        }
                    }
                    this.encodeLen(chosenLen - 2, posState, true)
                    this.state = xz_state_rep(this.state)
                }
            } else {
                this.rc.encodeBit(this.isMatch, this.state * 16 + posState, 1)
                this.rc.encodeBit(this.isRep, this.state, 1)
                this.rc.encodeBit(this.isRepG0, this.state, 0)
                this.rc.encodeBit(this.isRep0Long, this.state * 16 + posState, 0)
                this.state = xz_state_shortrep(this.state)
            }
            /* 把当前位置及匹配跳过的位置登记进哈希链 */
            var insLen = chosenLen
            if insLen < 1 {
                insLen = 1
            }
            var k = 0
            while k < insLen && pos + k + 2 < this.n {
                var hk = this.hashAt(pos + k)
                prev[pos + k] = head[hk]
                head[hk] = pos + k + 1
                k += 1
            }
            if kind == 0 {
                pos += 1
            } else {
                pos += chosenLen
            }
        }
        return this.rc.flush()
    }
}

/* 生成单 Block 的 LZMA2 压缩数据：可压缩的 chunk 用 LZMA，否则未压缩 */
function xz_compress_data(data: byte[], n: int): byte[] {
    var out = new Buffer()
    if n == 0 {
        out.writeUint8(0)
        return out.bytes()
    }
    var off = 0
    while off < n {
        var len = n - off
        if len > 65536 {
            len = 65536
        }
        var enc = new XzLzmaEncoder(data, off, len)
        var payload = enc.encode()
        var compCost = 6 + payload.length
        var rawCost = 3 + len
        if payload.length <= 65536 && compCost < rawCost {
            var v = len - 1
            out.writeUint8(224 | ((v >> 16) & 31))
            xz_write_u16be(out, v & 65535)
            xz_write_u16be(out, payload.length - 1)
            out.writeUint8(93)
            out.writeBytes(payload)
        } else {
            out.writeUint8(1)
            xz_write_u16be(out, len - 1)
            var k = 0
            while k < len {
                out.writeUint8(data[off + k] & 255)
                k += 1
            }
        }
        off += len
    }
    out.writeUint8(0)
    return out.bytes()
}

/* 生成 Block Header（包含 CRC32） */
function xz_block_header(csize: int, usize: int): byte[] {
    var h = new Buffer()
    h.writeUint8(0)
    h.writeUint8(192)
    xz_write_vli(h, csize)
    xz_write_vli(h, usize)
    xz_write_vli(h, 33)
    xz_write_vli(h, 1)
    h.writeUint8(12)
    var pad = (4 - ((h.length() + 4) % 4)) % 4
    var k = 0
    while k < pad {
        h.writeUint8(0)
        k += 1
    }
    var total = h.length() + 4
    h.setUint8(0, total / 4 - 1)
    var crc = crypto.crc32_bytes(h.bytes())
    h.writeUint32LE(crc)
    return h.bytes()
}

export function is_xz(b: byte[]): bool {
    if b == nil || b.length < 6 {
        return false
    }
    return (b[0] & 255) == 253 && (b[1] & 255) == 55 && (b[2] & 255) == 122 &&
           (b[3] & 255) == 88 && (b[4] & 255) == 90 && (b[5] & 255) == 0
}

export function xz_compress(data: byte[]): byte[] {
    var n = 0
    if data != nil {
        n = data.length
    }
    var out = new Buffer()
    /* Stream Header */
    out.writeUint8(253)
    out.writeUint8(55)
    out.writeUint8(122)
    out.writeUint8(88)
    out.writeUint8(90)
    out.writeUint8(0)
    var flags = new byte[](2)
    flags[0] = 0
    flags[1] = 1
    out.writeUint8(0)
    out.writeUint8(1)
    out.writeUint32LE(crypto.crc32_bytes(flags))

    /* Block */
    var cd = xz_compress_data(data, n)
    var hdr = xz_block_header(cd.length, n)
    out.writeBytes(hdr)
    out.writeBytes(cd)
    var bpad = (4 - (cd.length % 4)) % 4
    var bp = 0
    while bp < bpad {
        out.writeUint8(0)
        bp += 1
    }
    var blockCrc = 0
    if n > 0 {
        blockCrc = crypto.crc32_bytes(data)
    }
    out.writeUint32LE(blockCrc)

    /* Index */
    var idx = new Buffer()
    idx.writeUint8(0)
    xz_write_vli(idx, 1)
    var unpadded = hdr.length + cd.length + 4
    xz_write_vli(idx, unpadded)
    xz_write_vli(idx, n)
    var ipad = (4 - ((idx.length() + 4) % 4)) % 4
    var j = 0
    while j < ipad {
        idx.writeUint8(0)
        j += 1
    }
    idx.writeUint32LE(crypto.crc32_bytes(idx.bytes()))
    var idxBytes = idx.bytes()
    out.writeBytes(idxBytes)

    /* Stream Footer */
    var f = new Buffer()
    f.writeUint32LE(idxBytes.length / 4 - 1)
    f.writeUint8(0)
    f.writeUint8(1)
    out.writeUint32LE(crypto.crc32_bytes(f.bytes()))
    out.writeBytes(f.bytes())
    out.writeUint8(89)
    out.writeUint8(90)
    return out.bytes()
}

/* ------------------------------------------------------------ 解压 */

function xz_check_size(checkType: int): int {
    if checkType == 0 {
        return 0
    }
    if checkType == 1 {
        return 4
    }
    if checkType == 4 {
        return 8
    }
    if checkType == 0x0A {
        return 32
    }
    return -1
}

/* ------------------------------------------------------------ LZMA 范围解码 */

function xz_reset_probs(a: int[]) {
    var i = 0
    while i < a.length {
        a[i] = 1024
        i += 1
    }
}

class XzRangeDecoder {
    var data: byte[]
    var pos: int = 0
    var end: int = 0
    var range: int = 4294967295
    var code: int = 0

    init(data: byte[], start: int, end: int) {
        this.data = data
        this.pos = start
        this.end = end
        this.range = 4294967295
        this.code = 0
        var i = 0
        while i < 5 {
            var b = 0
            if this.pos < this.end {
                b = this.data[this.pos] & 255
                this.pos += 1
            }
            this.code = ((this.code << 8) | b) & 4294967295
            i += 1
        }
    }

    readByte(): int {
        if this.pos < this.end {
            var v = this.data[this.pos] & 255
            this.pos += 1
            return v
        }
        return 0
    }

    normalize() {
        if this.range < 16777216 {
            this.range = (this.range << 8) & 4294967295
            this.code = ((this.code << 8) | this.readByte()) & 4294967295
        }
    }

    decodeBit(probs: int[], idx: int): int {
        var prob = probs[idx]
        var bound = (this.range >> 11) * prob
        var bit = 0
        if this.code < bound {
            this.range = bound
            probs[idx] = prob + ((2048 - prob) >> 5)
            bit = 0
        } else {
            this.range -= bound
            this.code -= bound
            probs[idx] = prob - (prob >> 5)
            bit = 1
        }
        this.normalize()
        return bit
    }

    decodeBitTree(probs: int[], offset: int, numBits: int): int {
        var m = 1
        var sym = 0
        var i = 0
        while i < numBits {
            var bit = this.decodeBit(probs, offset + m)
            m = (m << 1) | bit
            sym = (sym << 1) | bit
            i += 1
        }
        return sym
    }

    decodeReverseTree(probs: int[], offset: int, numBits: int): int {
        var m = 1
        var sym = 0
        var i = 0
        while i < numBits {
            var bit = this.decodeBit(probs, offset + m)
            m = (m << 1) | bit
            sym = sym | (bit << i)
            i += 1
        }
        return sym
    }

    decodeDirectBits(n: int): int {
        var res = 0
        var i = 0
        while i < n {
            this.range = this.range >> 1
            var t = 0
            if this.code >= this.range {
                this.code -= this.range
                t = 1
            }
            res = (res << 1) | t
            if this.range < 16777216 {
                this.range = (this.range << 8) & 4294967295
                this.code = ((this.code << 8) | this.readByte()) & 4294967295
            }
            i += 1
        }
        return res
    }
}

class XzLzmaState {
    var lc: int = 3
    var lp: int = 0
    var pb: int = 2
    var state: int = 0
    var rep0: int = 0
    var rep1: int = 0
    var rep2: int = 0
    var rep3: int = 0
    var pos: int = 0
    var dictStart: int = 0
    var isMatch: int[] = []
    var isRep: int[] = []
    var isRepG0: int[] = []
    var isRepG1: int[] = []
    var isRepG2: int[] = []
    var isRep0Long: int[] = []
    var posSlot: int[] = []
    var posEnc: int[] = []
    var align: int[] = []
    var literal: int[] = []
    var lenChoice: int[] = []
    var lenChoice2: int[] = []
    var lenLow: int[] = []
    var lenMid: int[] = []
    var lenHigh: int[] = []
    var repLenChoice: int[] = []
    var repLenChoice2: int[] = []
    var repLenLow: int[] = []
    var repLenMid: int[] = []
    var repLenHigh: int[] = []

    init() {
        this.isMatch = xz_fill_probs(192)
        this.isRep = xz_fill_probs(12)
        this.isRepG0 = xz_fill_probs(12)
        this.isRepG1 = xz_fill_probs(12)
        this.isRepG2 = xz_fill_probs(12)
        this.isRep0Long = xz_fill_probs(192)
        this.posSlot = xz_fill_probs(256)
        this.posEnc = xz_fill_probs(128)
        this.align = xz_fill_probs(16)
        this.literal = xz_fill_probs(12288)
        this.lenChoice = xz_fill_probs(1)
        this.lenChoice2 = xz_fill_probs(1)
        this.lenLow = xz_fill_probs(128)
        this.lenMid = xz_fill_probs(128)
        this.lenHigh = xz_fill_probs(256)
        this.repLenChoice = xz_fill_probs(1)
        this.repLenChoice2 = xz_fill_probs(1)
        this.repLenLow = xz_fill_probs(128)
        this.repLenMid = xz_fill_probs(128)
        this.repLenHigh = xz_fill_probs(256)
    }

    resetModels() {
        xz_reset_probs(this.isMatch)
        xz_reset_probs(this.isRep)
        xz_reset_probs(this.isRepG0)
        xz_reset_probs(this.isRepG1)
        xz_reset_probs(this.isRepG2)
        xz_reset_probs(this.isRep0Long)
        xz_reset_probs(this.posSlot)
        xz_reset_probs(this.posEnc)
        xz_reset_probs(this.align)
        xz_reset_probs(this.literal)
        xz_reset_probs(this.lenChoice)
        xz_reset_probs(this.lenChoice2)
        xz_reset_probs(this.lenLow)
        xz_reset_probs(this.lenMid)
        xz_reset_probs(this.lenHigh)
        xz_reset_probs(this.repLenChoice)
        xz_reset_probs(this.repLenChoice2)
        xz_reset_probs(this.repLenLow)
        xz_reset_probs(this.repLenMid)
        xz_reset_probs(this.repLenHigh)
    }
}

function xz_decode_len(rd: XzRangeDecoder, st: XzLzmaState, posState: int,
                       isRep: bool): int {
    if !isRep {
        if rd.decodeBit(st.lenChoice, 0) == 0 {
            return rd.decodeBitTree(st.lenLow, posState * 8, 3)
        }
        if rd.decodeBit(st.lenChoice2, 0) == 0 {
            return 8 + rd.decodeBitTree(st.lenMid, posState * 8, 3)
        }
        return 16 + rd.decodeBitTree(st.lenHigh, 0, 8)
    }
    if rd.decodeBit(st.repLenChoice, 0) == 0 {
        return rd.decodeBitTree(st.repLenLow, posState * 8, 3)
    }
    if rd.decodeBit(st.repLenChoice2, 0) == 0 {
        return 8 + rd.decodeBitTree(st.repLenMid, posState * 8, 3)
    }
    return 16 + rd.decodeBitTree(st.repLenHigh, 0, 8)
}

function xz_decode_dist(rd: XzRangeDecoder, st: XzLzmaState,
                        lenToPosState: int): int {
    var slot = rd.decodeBitTree(st.posSlot, lenToPosState * 64, 6)
    if slot < 4 {
        return slot
    }
    var numDirect = (slot >> 1) - 1
    var base = (2 | (slot & 1)) << numDirect
    if slot < 14 {
        return base + rd.decodeReverseTree(st.posEnc, base - slot - 1, numDirect)
    }
    var hi = rd.decodeDirectBits(numDirect - 4)
    return base + (hi << 4) + rd.decodeReverseTree(st.align, 0, 4)
}

function xz_lzma_decode_chunk(data: byte[], start: int, end: int, out: Buffer,
                             st: XzLzmaState, unpackSize: int): bool {
    var rd = new XzRangeDecoder(data, start, end)
    var produced = 0
    var posMask = (1 << st.pb) - 1
    var lpMask = (1 << st.lp) - 1
    while produced < unpackSize {
        var posState = st.pos & posMask
        var oldState = st.state
        if rd.decodeBit(st.isMatch, oldState * 16 + posState) == 0 {
            var prevByte = 0
            if out.length() > st.dictStart {
                prevByte = out.getUint8(out.length() - 1)
            }
            var litState = ((st.pos & lpMask) << st.lc) + (prevByte >> (8 - st.lc))
            var off = litState * 768
            var sym = 1
            if oldState >= 7 {
                if out.length() <= st.rep0 {
                    return false
                }
                var mb = out.getUint8(out.length() - st.rep0 - 1)
                while sym < 256 {
                    var matchBit = (mb >> 7) & 1
                    mb = mb << 1
                    var bit = rd.decodeBit(st.literal, off + ((1 + matchBit) << 8) + sym)
                    sym = (sym << 1) | bit
                    if matchBit != bit {
                        while sym < 256 {
                            var b2 = rd.decodeBit(st.literal, off + sym)
                            sym = (sym << 1) | b2
                        }
                        break
                    }
                }
            } else {
                while sym < 256 {
                    var b3 = rd.decodeBit(st.literal, off + sym)
                    sym = (sym << 1) | b3
                }
            }
            out.writeUint8(sym - 256)
            st.state = xz_state_lit(oldState)
            st.pos += 1
            produced += 1
        } else {
            if rd.decodeBit(st.isRep, oldState) == 0 {
                var lm2 = xz_decode_len(rd, st, posState, false)
                var len = lm2 + 2
                var lps = lm2
                if lps > 3 {
                    lps = 3
                }
                var d = xz_decode_dist(rd, st, lps)
                st.rep3 = st.rep2
                st.rep2 = st.rep1
                st.rep1 = st.rep0
                st.rep0 = d
                st.state = xz_state_match(oldState)
                if produced + len > unpackSize {
                    return false
                }
                if d + 1 > out.length() - st.dictStart {
                    return false
                }
                var k = 0
                while k < len {
                    var v = out.getUint8(out.length() - d - 1)
                    out.writeUint8(v)
                    st.pos += 1
                    k += 1
                }
                produced += len
            } else {
                var len2 = 0
                if rd.decodeBit(st.isRepG0, oldState) == 0 {
                    if rd.decodeBit(st.isRep0Long, oldState * 16 + posState) == 0 {
                        len2 = 1
                        st.state = xz_state_shortrep(oldState)
                    } else {
                        len2 = xz_decode_len(rd, st, posState, true) + 2
                        st.state = xz_state_rep(oldState)
                    }
                } else {
                    if rd.decodeBit(st.isRepG1, oldState) == 0 {
                        var tr = st.rep1
                        st.rep1 = st.rep0
                        st.rep0 = tr
                    } else if rd.decodeBit(st.isRepG2, oldState) == 0 {
                        var tr2 = st.rep2
                        st.rep2 = st.rep1
                        st.rep1 = st.rep0
                        st.rep0 = tr2
                    } else {
                        var tr3 = st.rep3
                        st.rep3 = st.rep2
                        st.rep2 = st.rep1
                        st.rep1 = st.rep0
                        st.rep0 = tr3
                    }
                    len2 = xz_decode_len(rd, st, posState, true) + 2
                    st.state = xz_state_rep(oldState)
                }
                if produced + len2 > unpackSize {
                    return false
                }
                if st.rep0 + 1 > out.length() - st.dictStart {
                    return false
                }
                var k2 = 0
                while k2 < len2 {
                    var v2 = out.getUint8(out.length() - st.rep0 - 1)
                    out.writeUint8(v2)
                    st.pos += 1
                    k2 += 1
                }
                produced += len2
            }
        }
    }
    return true
}

/* 解码一个 LZMA2 数据块，返回消耗的输入字节数（失败返回 -1） */
function xz_decode_lzma2(data: byte[], start: int, end: int,
                         out: Buffer): int {
    var p = start
    var st = new XzLzmaState()
    while p < end {
        var control = data[p] & 255
        p += 1
        if control == 0 {
            return p - start
        }
        if control == 1 || control == 2 {
            if p + 2 > end {
                return -1
            }
            var sz = ((data[p] & 255) << 8) + (data[p + 1] & 255) + 1
            p += 2
            if p + sz > end {
                return -1
            }
            if control == 1 {
                st.pos = 0
                st.dictStart = out.length()
                st.state = 0
                st.rep0 = 0
                st.rep1 = 0
                st.rep2 = 0
                st.rep3 = 0
                st.resetModels()
            }
            var i = 0
            while i < sz {
                out.writeUint8(data[p + i] & 255)
                st.pos += 1
                i += 1
            }
            p += sz
        } else if control >= 128 {
            if p + 4 > end {
                return -1
            }
            var usize = (((control & 31) << 16) + ((data[p] & 255) << 8) +
                         (data[p + 1] & 255)) + 1
            var csize = ((data[p + 2] & 255) << 8) + (data[p + 3] & 255) + 1
            p += 4
            var resetLevel = (control >> 5) & 3
            if resetLevel >= 2 {
                if p >= end {
                    return -1
                }
                var props = data[p] & 255
                var lc = props % 9
                var rem = props / 9
                var lp = rem % 5
                var pb = rem / 5
                if lc + lp > 4 || pb > 4 {
                    return -1
                }
                st.lc = lc
                st.lp = lp
                st.pb = pb
                p += 1
            }
            if resetLevel >= 1 {
                st.resetModels()
                st.state = 0
                st.rep0 = 0
                st.rep1 = 0
                st.rep2 = 0
                st.rep3 = 0
            }
            if resetLevel == 3 {
                st.pos = 0
                st.dictStart = out.length()
            }
            if p + csize > end {
                return -1
            }
            if !xz_lzma_decode_chunk(data, p, p + csize, out, st, usize) {
                return -1
            }
            p += csize
        } else {
            return -1
        }
    }
    return -1
}

export function xz_decompress(b: byte[]): byte[] {
    if !is_xz(b) {
        return new byte[](0)
    }
    var n = b.length
    if n < 24 {
        return new byte[](0)
    }
    var flags0 = b[6] & 255
    var flags1 = b[7] & 255
    if flags0 != 0 || (flags1 & 0xF0) != 0 {
        return new byte[](0)
    }
    var checkType = flags1 & 0x0F
    var checkSize = xz_check_size(checkType)
    if checkSize < 0 {
        return new byte[](0)
    }
    var sflags = xz_slice(b, 6, 2)
    var hdrCrc = (b[8] & 255) + ((b[9] & 255) << 8) + ((b[10] & 255) << 16) +
                 ((b[11] & 255) << 24)
    if (crypto.crc32_bytes(sflags) & 4294967295) != hdrCrc {
        return new byte[](0)
    }
    var pos = 12
    var out = new Buffer()
    while pos < n {
        if (b[pos] & 255) == 0 {
            break
        }
        var hsize = ((b[pos] & 255) + 1) * 4
        if pos + hsize > n || hsize < 8 || hsize > 1024 {
            return new byte[](0)
        }
        var hbytes = xz_slice(b, pos, hsize - 4)
        var hcrc = (b[pos + hsize - 4] & 255) +
                   ((b[pos + hsize - 3] & 255) << 8) +
                   ((b[pos + hsize - 2] & 255) << 16) +
                   ((b[pos + hsize - 1] & 255) << 24)
        if (crypto.crc32_bytes(hbytes) & 4294967295) != hcrc {
            return new byte[](0)
        }
        var bflags = b[pos + 1] & 255
        if (bflags & 0x3C) != 0 {
            return new byte[](0)
        }
        var filterCount = (bflags & 3) + 1
        var hasCsize = (bflags & 0x40) != 0
        var hasUsize = (bflags & 0x80) != 0
        var cur = pos + 2
        var hend = pos + hsize - 4
        var declaredCsize = -1
        var declaredUsize = -1
        if hasCsize {
            var r1 = xz_parse_vli(b, cur, hend)
            if !r1.ok {
                return new byte[](0)
            }
            declaredCsize = r1.value
            cur = r1.next
        }
        if hasUsize {
            var r2 = xz_parse_vli(b, cur, hend)
            if !r2.ok {
                return new byte[](0)
            }
            declaredUsize = r2.value
            cur = r2.next
        }
        if filterCount != 1 {
            return new byte[](0)
        }
        var rf = xz_parse_vli(b, cur, hend)
        if !rf.ok {
            return new byte[](0)
        }
        var filterId = rf.value
        cur = rf.next
        var rp = xz_parse_vli(b, cur, hend)
        if !rp.ok {
            return new byte[](0)
        }
        var propsSize = rp.value
        cur = rp.next
        if filterId != 33 || propsSize != 1 || cur + 1 > hend {
            return new byte[](0)
        }
        var dictProps = b[cur] & 255
        if dictProps > 40 || (dictProps & 0xC0) != 0 {
            return new byte[](0)
        }
        /* padding 必须为 0 */
        var hp = cur + 1
        while hp < hend {
            if (b[hp] & 255) != 0 {
                return new byte[](0)
            }
            hp += 1
        }
        var dataStart = pos + hsize
        var blockOut = new Buffer()
        var consumed = xz_decode_lzma2(b, dataStart, n, blockOut)
        if consumed < 0 {
            return new byte[](0)
        }
        if declaredCsize >= 0 && declaredCsize != consumed {
            return new byte[](0)
        }
        var blockBytes = blockOut.bytes()
        if declaredUsize >= 0 && declaredUsize != blockBytes.length {
            return new byte[](0)
        }
        var bp = dataStart + consumed
        while ((bp - dataStart) % 4) != 0 {
            if bp >= n || (b[bp] & 255) != 0 {
                return new byte[](0)
            }
            bp += 1
        }
        if checkType == 1 {
            if bp + 4 > n {
                return new byte[](0)
            }
            var ccrc = (b[bp] & 255) + ((b[bp + 1] & 255) << 8) +
                       ((b[bp + 2] & 255) << 16) + ((b[bp + 3] & 255) << 24)
            var actual = 0
            if blockBytes.length > 0 {
                actual = crypto.crc32_bytes(blockBytes) & 4294967295
            }
            if actual != ccrc {
                return new byte[](0)
            }
        }
        bp += checkSize
        out.writeBytes(blockBytes)
        pos = bp
    }
    /* Index */
    if pos >= n || (b[pos] & 255) != 0 {
        return new byte[](0)
    }
    var idxStart = pos
    var ip = pos + 1
    var nr = xz_parse_vli(b, ip, n)
    if !nr.ok {
        return new byte[](0)
    }
    ip = nr.next
    var rec = 0
    while rec < nr.value {
        var ra = xz_parse_vli(b, ip, n)
        if !ra.ok {
            return new byte[](0)
        }
        ip = ra.next
        var rb = xz_parse_vli(b, ip, n)
        if !rb.ok {
            return new byte[](0)
        }
        ip = rb.next
        rec += 1
    }
    while ((ip - idxStart + 4) % 4) != 0 {
        if ip >= n || (b[ip] & 255) != 0 {
            return new byte[](0)
        }
        ip += 1
    }
    if ip + 4 > n {
        return new byte[](0)
    }
    var idxCrc = (b[ip] & 255) + ((b[ip + 1] & 255) << 8) +
                 ((b[ip + 2] & 255) << 16) + ((b[ip + 3] & 255) << 24)
    if (crypto.crc32_bytes(xz_slice(b, idxStart, ip - idxStart)) & 4294967295) != idxCrc {
        return new byte[](0)
    }
    ip += 4
    var idxSize = ip - idxStart
    if ip + 12 != n {
        /* 允许尾部 4 字节倍数个 0 的 stream padding */
        if ip + 12 > n {
            return new byte[](0)
        }
        var padp = ip + 12
        while padp < n {
            if (b[padp] & 255) != 0 || ((n - padp) % 4) != 0 {
                return new byte[](0)
            }
            padp += 1
        }
    }
    /* Footer */
    var fp0 = ip
    var fCrc = (b[fp0] & 255) + ((b[fp0 + 1] & 255) << 8) +
               ((b[fp0 + 2] & 255) << 16) + ((b[fp0 + 3] & 255) << 24)
    var fBack = (b[fp0 + 4] & 255) + ((b[fp0 + 5] & 255) << 8) +
                ((b[fp0 + 6] & 255) << 16) + ((b[fp0 + 7] & 255) << 24)
    var fFlags0 = b[fp0 + 8] & 255
    var fFlags1 = b[fp0 + 9] & 255
    if (b[fp0 + 10] & 255) != 89 || (b[fp0 + 11] & 255) != 90 {
        return new byte[](0)
    }
    if fFlags0 != flags0 || fFlags1 != flags1 {
        return new byte[](0)
    }
    if (fBack + 1) * 4 != idxSize {
        return new byte[](0)
    }
    var fdata = xz_slice(b, fp0 + 4, 6)
    if (crypto.crc32_bytes(fdata) & 4294967295) != fCrc {
        return new byte[](0)
    }
    return out.bytes()
}

/* ------------------------------------------------------------ 类封装 */

export class XzWriter {
    var pending: byte[] = nil

    init() {
        this.pending = nil
    }

    encode(data: byte[]): byte[] {
        return xz_compress(data)
    }

    push(data: byte[]) {
        this.pending = data
    }

    bytes(): byte[] {
        return xz_compress(this.pending)
    }
}

export class XzReader {
    var data: byte[]

    init(bytes: byte[]) {
        this.data = bytes
    }

    valid(): bool {
        return is_xz(this.data)
    }

    decode(): byte[] {
        return xz_decompress(this.data)
    }
}
