// ============================================================================
// YI 标准库 —— compress/zstd
//
// 纯 YI 实现的 Zstandard（RFC 8878）子集：
//   zstd_compress(data)      生成标准 zstd 帧（可由 zstd 工具 / node zlib 解开）
//   zstd_decompress(zst)     解析 zstd 帧（校验魔数与块结构）
//   is_zstd(data)            是否 zstd 魔数（28 b5 2f fd）
//
// 压缩端：
//   * 帧头使用 Single_Segment（1 字节或 4 字节 FCS），空输入用非单段帧；
//   * 每块最多 128 KiB，全同字节用 RLE 块；其余做 3 字节哈希链 LZ77，
//     字面量用 Raw 字面量段，序列使用预定义 FSE 分布 + 逆序位流；
//   * 压缩块不小于原数据时自动退回 Raw 块。
// 解压端支持：
//   * Raw / RLE / Compressed 块；
//   * Raw / RLE / Compressed（Huffman）/ Treeless 字面量段（单流与 4 流）；
//   * Huffman 权重直接编码与 FSE 压缩权重；
//   * 序列 FSE 表：预定义（mode 0）、RLE（mode 1）、FSE_Compressed（mode 2）
//     描述、Repeat（mode 3）、重复偏移规则与跨块历史；
//   * 限制：不支持外部字典、不校验 xxHash64 校验和、不支持多帧拼接，
//     未强制执行 window size 限制。
//
// 类封装：
//   var zw = new ZstdWriter(); var zst = zw.encode(data)
//   var zr = new ZstdReader(zst); zr.valid() / zr.decode()
// ============================================================================

/* ------------------------------------------------------------ 基础辅助 */

function zstd_highbit(x: int): int {
    var b = 0
    var v = x
    while v > 1 {
        v = v >> 1
        b += 1
    }
    return b
}

/* Literals_Length 码与基线/额外位数（RFC 8878 Table 16） */
function zstd_ll_code(len: int): int {
    if len < 16 {
        return len
    }
    if len < 18 {
        return 16
    }
    if len < 20 {
        return 17
    }
    if len < 22 {
        return 18
    }
    if len < 24 {
        return 19
    }
    if len < 28 {
        return 20
    }
    if len < 32 {
        return 21
    }
    if len < 40 {
        return 22
    }
    if len < 48 {
        return 23
    }
    if len < 64 {
        return 24
    }
    return 19 + zstd_highbit(len)
}

function zstd_ll_base(code: int): int {
    if code <= 15 {
        return code
    }
    if code == 16 {
        return 16
    }
    if code == 17 {
        return 18
    }
    if code == 18 {
        return 20
    }
    if code == 19 {
        return 22
    }
    if code == 20 {
        return 24
    }
    if code == 21 {
        return 28
    }
    if code == 22 {
        return 32
    }
    if code == 23 {
        return 40
    }
    if code == 24 {
        return 48
    }
    return 1 << (code - 19)
}

function zstd_ll_bits(code: int): int {
    if code <= 15 {
        return 0
    }
    if code <= 19 {
        return 1
    }
    if code <= 21 {
        return 2
    }
    if code <= 23 {
        return 3
    }
    if code == 24 {
        return 4
    }
    return code - 19
}

/* Match_Length 码与基线/额外位数（RFC 8878 Table 17） */
function zstd_ml_code(len: int): int {
    if len < 35 {
        return len - 3
    }
    if len < 37 {
        return 32
    }
    if len < 39 {
        return 33
    }
    if len < 41 {
        return 34
    }
    if len < 43 {
        return 35
    }
    if len < 47 {
        return 36
    }
    if len < 51 {
        return 37
    }
    if len < 59 {
        return 38
    }
    if len < 67 {
        return 39
    }
    if len < 83 {
        return 40
    }
    if len < 99 {
        return 41
    }
    if len < 131 {
        return 42
    }
    return 36 + zstd_highbit(len - 3)
}

function zstd_ml_base(code: int): int {
    if code <= 31 {
        return code + 3
    }
    if code == 32 {
        return 35
    }
    if code == 33 {
        return 37
    }
    if code == 34 {
        return 39
    }
    if code == 35 {
        return 41
    }
    if code == 36 {
        return 43
    }
    if code == 37 {
        return 47
    }
    if code == 38 {
        return 51
    }
    if code == 39 {
        return 59
    }
    if code == 40 {
        return 67
    }
    if code == 41 {
        return 83
    }
    if code == 42 {
        return 99
    }
    return 3 + (1 << (code - 36))
}

function zstd_ml_bits(code: int): int {
    if code <= 31 {
        return 0
    }
    if code <= 35 {
        return 1
    }
    if code <= 37 {
        return 2
    }
    if code <= 39 {
        return 3
    }
    if code <= 41 {
        return 4
    }
    if code == 42 {
        return 5
    }
    return code - 36
}

/* ------------------------------------------------------------ FSE 表 */

/* 解码表：根据归一化概率分布构造（RFC 8878 §4.1.1） */
class ZstdFseTable {
    var log: int = 0
    var size: int = 1
    var symbols: int[] = []
    var nbBits: int[] = []
    var baseline: int[] = []

    init(norm: int[], alog: int) {
        this.log = alog
        var ts = 1 << alog
        this.size = ts
        this.symbols = new int[](ts)
        this.nbBits = new int[](ts)
        this.baseline = new int[](ts)
        var symNext = new int[](norm.length)
        var high = ts - 1
        var s = 0
        while s < norm.length {
            if norm[s] == -1 {
                this.symbols[high] = s
                high -= 1
                symNext[s] = 1
            } else {
                symNext[s] = norm[s]
            }
            s += 1
        }
        var pos = 0
        var step = (ts >> 1) + (ts >> 3) + 3
        s = 0
        while s < norm.length {
            if norm[s] != -1 {
                var c = norm[s]
                var i = 0
                while i < c {
                    this.symbols[pos] = s
                    pos = (pos + step) & (ts - 1)
                    while pos > high {
                        pos = (pos + step) & (ts - 1)
                    }
                    i += 1
                }
            }
            s += 1
        }
        var u = 0
        while u < ts {
            var sym = this.symbols[u]
            var ns = symNext[sym]
            symNext[sym] = ns + 1
            var nb = alog - zstd_highbit(ns)
            this.nbBits[u] = nb
            this.baseline[u] = (ns << nb) - ts
            u += 1
        }
    }
}

function zstd_ll_table(): ZstdFseTable {
    var norm: int[] = [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
                      2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
                      -1, -1, -1, -1]
    return new ZstdFseTable(norm, 6)
}

function zstd_ml_table(): ZstdFseTable {
    var norm: int[] = [1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
                      -1, -1, -1, -1, -1]
    return new ZstdFseTable(norm, 6)
}

function zstd_of_table(): ZstdFseTable {
    var norm: int[] = [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]
    return new ZstdFseTable(norm, 5)
}

/* RLE 模式表：只有单个符号、accuracy log 为 0 */
function zstd_rle_table(sym: int): ZstdFseTable {
    var norm = new int[](sym + 1)
    norm[sym] = 1
    return new ZstdFseTable(norm, 0)
}

/* 由解码表反推编码状态序列（从后向前选择状态与转移位） */
class ZstdFseEncoded {
    var states: int[] = []
    var vals: int[] = []
    var nbs: int[] = []

    init(t: ZstdFseTable, codes: Vector<int>) {
        var n = codes.length
        this.states = new int[](n)
        this.vals = new int[](n)
        this.nbs = new int[](n)
        if n <= 0 {
            return
        }
        var lastSym = codes[n - 1]
        var chosen = -1
        var u = 0
        while u < t.size {
            if chosen < 0 && t.symbols[u] == lastSym {
                chosen = u
            }
            u += 1
        }
        if chosen < 0 {
            chosen = 0
        }
        this.states[n - 1] = chosen
        var i = n - 2
        while i >= 0 {
            var sym = codes[i]
            var target = this.states[i + 1]
            var found = -1
            var fbits = 0
            var fval = 0
            u = 0
            while u < t.size && found < 0 {
                if t.symbols[u] == sym {
                    var nb = t.nbBits[u]
                    var base = t.baseline[u]
                    var span = 1 << nb
                    if target >= base && target < base + span {
                        found = u
                        fbits = nb
                        fval = target - base
                    }
                }
                u += 1
            }
            if found < 0 {
                found = 0
                fbits = 0
                fval = 0
            }
            this.states[i] = found
            this.nbs[i] = fbits
            this.vals[i] = fval
            i -= 1
        }
    }
}

/* ------------------------------------------------------------ 逆序位流 */

/* 正向写入：值按低位在前写入递增位位置；解码端从末尾反向读取 */
class ZstdBitWriter {
    var buf: Buffer
    var cur: int = 0
    var count: int = 0

    init() {
        this.buf = new Buffer()
        this.cur = 0
        this.count = 0
    }

    writeBits(value: int, n: int) {
        var i = 0
        while i < n {
            if ((value >> i) & 1) != 0 {
                this.cur = this.cur | (1 << this.count)
            }
            this.count += 1
            if this.count == 8 {
                this.buf.writeUint8(this.cur & 255)
                this.cur = 0
                this.count = 0
            }
            i += 1
        }
    }

    /* 写结束标记 1 位并补齐字节 */
    finish(): byte[] {
        this.writeBits(1, 1)
        if this.count > 0 {
            this.buf.writeUint8(this.cur & 255)
            this.cur = 0
            this.count = 0
        }
        return this.buf.bytes()
    }
}

/* 反向位读取器：跳过末尾 0 填充与结束标记 1，从高位到低位读取 */
class ZstdBitReader {
    var src: byte[]
    var start: int = 0
    var pos: int = 0
    var bit: int = 0
    var err: bool = false
    var remaining: int = 0
    var overflow: bool = false

    init(data: byte[], s: int, e: int) {
        this.src = data
        this.start = s
        this.pos = e - 1
        this.bit = -1
        this.err = false
        this.remaining = 0
        this.overflow = false
        if e <= s {
            this.err = true
            return
        }
        var last = data[e - 1] & 255
        if last == 0 {
            this.err = true
            return
        }
        var p = 7
        while p > 0 && ((last >> p) & 1) == 0 {
            p -= 1
        }
        this.bit = p - 1
        this.remaining = (e - 1 - s) * 8 + p
    }

    readBit(): int {
        if this.remaining <= 0 {
            this.overflow = true
            this.err = true
            return 0
        }
        this.remaining -= 1
        if this.bit < 0 {
            this.pos -= 1
            this.bit = 7
        }
        var v = (this.src[this.pos] >> this.bit) & 1
        this.bit -= 1
        return v
    }

    /* 反向读取 n 位，先读到的位进入高位 */
    readBits(n: int): int {
        var v = 0
        var i = 0
        while i < n {
            v = (v << 1) | this.readBit()
            i += 1
        }
        return v
    }

    /* 窥视 n 位但不消耗（流末尾不足部分按 0 补齐） */
    peekBits(n: int): int {
        var sp = this.pos
        var sb = this.bit
        var sr = this.remaining
        var se = this.err
        var so = this.overflow
        var v = this.readBits(n)
        this.pos = sp
        this.bit = sb
        this.remaining = sr
        this.err = se
        this.overflow = so
        return v
    }

    skipBits(n: int) {
        var i = 0
        while i < n {
            this.readBit()
            i += 1
        }
    }
}

/* ------------------------------------------------------------ 压缩 */

function zstd_hash3(data: byte[], pos: int): int {
    var a = data[pos] & 255
    var b = data[pos + 1] & 255
    var c = data[pos + 2] & 255
    return (a * 257 + b * 263 + c * 17) & 32767
}

function zstd_write_block_header(buf: Buffer, last: bool, btype: int, size: int) {
    var v = size * 8 + btype * 2
    if last {
        v += 1
    }
    buf.writeUint8(v & 255)
    buf.writeUint8((v >> 8) & 255)
    buf.writeUint8((v >> 16) & 255)
}

/* 尝试把一个块压成 Compressed_Block；无匹配序列时返回空数组 */
function zstd_compress_block(data: byte[], start: int, end: int): byte[] {
    var n = end - start
    if n < 4 {
        return new byte[](0)
    }
    var head = new int[](32768)
    var prev = new int[](n)
    var lits = new Buffer()
    var litLens: Vector<int> = []
    var matchLens: Vector<int> = []
    var offsets: Vector<int> = []
    var pos = 0
    var litStart = 0
    while pos < n {
        var bestLen = 0
        var bestDist = 0
        if pos + 3 <= n {
            var h = zstd_hash3(data, start + pos)
            var candEnc = head[h]
            prev[pos] = candEnc
            head[h] = pos + 1
            var chain = 0
            while candEnc != 0 && chain < 64 {
                var cand = candEnc - 1
                if pos - cand > 131072 {
                    break
                }
                var ml = 0
                while pos + ml < n &&
                      (data[start + cand + ml] & 255) == (data[start + pos + ml] & 255) {
                    ml += 1
                }
                if ml >= 3 && ml > bestLen {
                    bestLen = ml
                    bestDist = pos - cand
                }
                candEnc = prev[cand]
                chain += 1
            }
        }
        if bestLen >= 3 {
            var ll = pos - litStart
            var k = 0
            while k < ll {
                lits.writeUint8(data[start + litStart + k] & 255)
                k += 1
            }
            litLens.push(ll)
            matchLens.push(bestLen)
            offsets.push(bestDist)
            var oldPos = pos
            var k2 = 1
            while k2 < bestLen && oldPos + k2 + 3 <= n {
                var hk = zstd_hash3(data, start + oldPos + k2)
                prev[oldPos + k2] = head[hk]
                head[hk] = oldPos + k2 + 1
                k2 += 1
            }
            pos += bestLen
            litStart = pos
        } else {
            pos += 1
        }
    }
    var trail = n - litStart
    var k3 = 0
    while k3 < trail {
        lits.writeUint8(data[start + litStart + k3] & 255)
        k3 += 1
    }
    var nums = litLens.length
    if nums == 0 {
        return new byte[](0)
    }
    var llCodes: Vector<int> = []
    var ofCodes: Vector<int> = []
    var mlCodes: Vector<int> = []
    var llExNb: Vector<int> = []
    var llExVal: Vector<int> = []
    var ofExNb: Vector<int> = []
    var ofExVal: Vector<int> = []
    var mlExNb: Vector<int> = []
    var mlExVal: Vector<int> = []
    var i = 0
    while i < nums {
        var ll = litLens[i]
        var llc = zstd_ll_code(ll)
        llCodes.push(llc)
        llExNb.push(zstd_ll_bits(llc))
        llExVal.push(ll - zstd_ll_base(llc))
        var ml = matchLens[i]
        var mlc = zstd_ml_code(ml)
        mlCodes.push(mlc)
        mlExNb.push(zstd_ml_bits(mlc))
        mlExVal.push(ml - zstd_ml_base(mlc))
        var ov = offsets[i] + 3
        var ofc = zstd_highbit(ov)
        ofCodes.push(ofc)
        ofExNb.push(ofc)
        ofExVal.push(ov - (1 << ofc))
        i += 1
    }
    var tll = zstd_ll_table()
    var tml = zstd_ml_table()
    var tof = zstd_of_table()
    var ell = new ZstdFseEncoded(tll, llCodes)
    var eml = new ZstdFseEncoded(tml, mlCodes)
    var eof = new ZstdFseEncoded(tof, ofCodes)
    var bw = new ZstdBitWriter()
    i = nums - 1
    while i >= 0 {
        if i < nums - 1 {
            bw.writeBits(eof.vals[i], eof.nbs[i])
            bw.writeBits(eml.vals[i], eml.nbs[i])
            bw.writeBits(ell.vals[i], ell.nbs[i])
        }
        bw.writeBits(llExVal[i], llExNb[i])
        bw.writeBits(mlExVal[i], mlExNb[i])
        bw.writeBits(ofExVal[i], ofExNb[i])
        i -= 1
    }
    bw.writeBits(eml.states[0], 6)
    bw.writeBits(eof.states[0], 5)
    bw.writeBits(ell.states[0], 6)
    var bits = bw.finish()
    var out = new Buffer()
    var totalLits = lits.length()
    if totalLits <= 31 {
        out.writeUint8(totalLits << 3)
    } else if totalLits <= 4095 {
        var hv = (totalLits << 4) | 4
        out.writeUint8(hv & 255)
        out.writeUint8((hv >> 8) & 255)
    } else {
        var hv2 = (totalLits << 4) | 12
        out.writeUint8(hv2 & 255)
        out.writeUint8((hv2 >> 8) & 255)
        out.writeUint8((hv2 >> 16) & 255)
    }
    out.writeBytes(lits.bytes())
    if nums < 128 {
        out.writeUint8(nums)
    } else if nums <= 32511 {
        out.writeUint8(128 + (nums >> 8))
        out.writeUint8(nums & 255)
    } else {
        var rv = nums - 32512
        out.writeUint8(255)
        out.writeUint8(rv & 255)
        out.writeUint8((rv >> 8) & 255)
    }
    out.writeUint8(0)
    out.writeBytes(bits)
    return out.bytes()
}

export function is_zstd(b: byte[]): bool {
    if b == nil || b.length < 4 {
        return false
    }
    return (b[0] & 255) == 40 && (b[1] & 255) == 181 && (b[2] & 255) == 47 &&
           (b[3] & 255) == 253
}

export function zstd_compress(data: byte[]): byte[] {
    var n = 0
    if data != nil {
        n = data.length
    }
    var out = new Buffer()
    out.writeUint8(40)
    out.writeUint8(181)
    out.writeUint8(47)
    out.writeUint8(253)
    if n == 0 {
        out.writeUint8(0)
        out.writeUint8(0)
        zstd_write_block_header(out, true, 0, 0)
        return out.bytes()
    }
    if n <= 255 {
        out.writeUint8(32)
        out.writeUint8(n & 255)
    } else {
        out.writeUint8(160)
        out.writeUint32LE(n)
    }
    var off = 0
    while off < n {
        var chunk = n - off
        if chunk > 131072 {
            chunk = 131072
        }
        var last = off + chunk >= n
        var allSame = false
        if chunk > 1 {
            allSame = true
            var v0 = data[off] & 255
            var t = 1
            while t < chunk {
                if (data[off + t] & 255) != v0 {
                    allSame = false
                    break
                }
                t += 1
            }
        }
        if allSame {
            zstd_write_block_header(out, last, 1, chunk)
            out.writeUint8(data[off] & 255)
        } else {
            var blk = zstd_compress_block(data, off, off + chunk)
            if blk.length > 0 && blk.length < chunk {
                zstd_write_block_header(out, last, 2, blk.length)
                out.writeBytes(blk)
            } else {
                zstd_write_block_header(out, last, 0, chunk)
                var k = 0
                while k < chunk {
                    out.writeUint8(data[off + k] & 255)
                    k += 1
                }
            }
        }
        off += chunk
    }
    return out.bytes()
}

/* ------------------------------------------------------------ 解压 */

/* ------------------------------------------------------------ FSE 表描述与 Huffman 字面量 */

/* 正向位读取器（低位在前），用于 FSE 表的归一化分布描述 */
class ZstdFwdBits {
    var data: byte[]
    var base: int = 0
    var end: int = 0
    var bitPos: int = 0
    var err: bool = false

    init(data: byte[], start: int, stop: int) {
        this.data = data
        this.base = start
        this.end = stop
        this.bitPos = 0
        this.err = false
    }

    readBits(n: int): int {
        var v = 0
        var i = 0
        while i < n {
            var bp = this.bitPos
            var bi = this.base + (bp >> 3)
            if bi >= this.end {
                this.err = true
                return v
            }
            var b = (this.data[bi] >> (bp & 7)) & 1
            v = v | (b << i)
            this.bitPos = bp + 1
            i += 1
        }
        return v
    }

    peekBits(n: int): int {
        var save = this.bitPos
        var se = this.err
        var v = this.readBits(n)
        this.bitPos = save
        this.err = se
        return v
    }

    skipBits(n: int) {
        this.bitPos += n
    }

    bytePos(): int {
        return this.base + ((this.bitPos + 7) / 8)
    }
}

class ZstdFseResult {
    var table: ZstdFseTable = nil
    var next: int = 0
    var ok: bool = false
}

/* 读取 FSE 归一化分布描述（zstd 中的 FSE_Compressed 模式 2） */
function zstd_read_fse(data: byte[], pos: int, end: int,
                       maxSym: int, maxLog: int): ZstdFseResult {
    var res = new ZstdFseResult()
    if pos >= end {
        return res
    }
    var rb = new ZstdFwdBits(data, pos, end)
    var tlog = rb.readBits(4) + 5
    if rb.err || tlog > maxLog {
        return res
    }
    var remaining = (1 << tlog) + 1
    var threshold = 1 << tlog
    var nbBits = tlog + 1
    var previous0 = false
    var norm = new int[](maxSym + 2)
    var charnum = 0
    var ok = true
    while remaining > 1 && ok {
        if charnum > maxSym {
            ok = false
            break
        }
        if previous0 {
            var n0 = charnum
            while true {
                var q = rb.peekBits(2)
                if rb.err {
                    ok = false
                    break
                }
                if q == 3 {
                    n0 += 3
                    rb.skipBits(2)
                } else {
                    n0 += q
                    rb.skipBits(2)
                    break
                }
            }
            if !ok {
                break
            }
            if n0 > maxSym {
                ok = false
                break
            }
            while charnum < n0 {
                norm[charnum] = 0
                charnum += 1
            }
        }
        if charnum > maxSym {
            ok = false
            break
        }
        var max = (2 * threshold - 1) - remaining
        var count = 0
        if nbBits > 1 {
            var lo = rb.peekBits(nbBits - 1)
            if rb.err {
                ok = false
                break
            }
            if lo < max {
                count = rb.readBits(nbBits - 1)
            } else {
                count = rb.readBits(nbBits)
                if count >= threshold {
                    count -= max
                }
            }
        } else {
            count = rb.readBits(nbBits)
            if count >= threshold {
                count -= max
            }
        }
        if rb.err {
            ok = false
            break
        }
        count -= 1
        var mag = count
        if mag < 0 {
            mag = -mag
        }
        remaining -= mag
        norm[charnum] = count
        charnum += 1
        previous0 = (count == 0)
        while remaining < threshold {
            nbBits -= 1
            threshold = threshold >> 1
        }
    }
    if !ok || remaining != 1 {
        return res
    }
    var trimmed = new int[](charnum)
    var i = 0
    while i < charnum {
        trimmed[i] = norm[i]
        i += 1
    }
    res.table = new ZstdFseTable(trimmed, tlog)
    res.next = rb.bytePos()
    res.ok = true
    return res
}

class ZstdHuffTable {
    var log: int = 0
    var symbols: int[] = []
    var nbBits: int[] = []
}

/* 由权重序列构造 Huffman 解码表（规范码，权重越小码越长，位于表低位） */
function zstd_huff_build(weights: int[], n: int): ZstdHuffTable {
    if n <= 0 {
        return nil
    }
    var rankStats = new int[](16)
    var weightTotal = 0
    var i = 0
    while i < n {
        var w = weights[i]
        if w < 0 || w > 11 {
            return nil
        }
        if w > 0 {
            rankStats[w] += 1
            weightTotal += 1 << (w - 1)
        }
        i += 1
    }
    if weightTotal <= 0 {
        return nil
    }
    var tableLog = zstd_highbit(weightTotal) + 1
    if tableLog > 11 {
        return nil
    }
    var total = 1 << tableLog
    var rest = total - weightTotal
    if rest <= 0 || (rest & (rest - 1)) != 0 {
        return nil
    }
    var lastWeight = zstd_highbit(rest) + 1
    if lastWeight > 11 {
        return nil
    }
    rankStats[lastWeight] += 1
    var rankVal = new int[](16)
    var acc = 0
    var w2 = 1
    while w2 <= tableLog {
        rankVal[w2] = acc
        acc += rankStats[w2] << (w2 - 1)
        w2 += 1
    }
    if acc != total {
        return nil
    }
    var t = new ZstdHuffTable()
    t.log = tableLog
    t.symbols = new int[](total)
    t.nbBits = new int[](total)
    var nSym = n + 1
    i = 0
    while i < nSym {
        var w3 = lastWeight
        if i < n {
            w3 = weights[i]
        }
        if w3 > 0 {
            var nb = tableLog + 1 - w3
            var length = 1 << (w3 - 1)
            var base = rankVal[w3]
            var u = 0
            while u < length {
                t.symbols[base + u] = i
                t.nbBits[base + u] = nb
                u += 1
            }
            rankVal[w3] = base + length
        }
        i += 1
    }
    return t
}

/* 双状态交错 FSE 解压（用于 Huffman 权重序列） */
function zstd_fse_decode_weights(data: byte[], start: int, end: int,
                                 t: ZstdFseTable): Vector<int> {
    var weights: Vector<int> = []
    var br = new ZstdBitReader(data, start, end)
    if br.err {
        return weights
    }
    var st1 = 0
    var st2 = 0
    if t.log > 0 {
        st1 = br.readBits(t.log)
        st2 = br.readBits(t.log)
        if br.err || br.overflow {
            return weights
        }
    }
    var guard = 0
    while guard < 600 {
        weights.push(t.symbols[st1])
        guard += 1
        var nb1 = t.nbBits[st1]
        st1 = t.baseline[st1] + br.readBits(nb1)
        if br.overflow {
            weights.push(t.symbols[st2])
            return weights
        }
        weights.push(t.symbols[st2])
        guard += 1
        var nb2 = t.nbBits[st2]
        st2 = t.baseline[st2] + br.readBits(nb2)
        if br.overflow {
            weights.push(t.symbols[st1])
            return weights
        }
    }
    weights.clear()
    return weights
}

class ZstdHuffResult {
    var table: ZstdHuffTable = nil
    var next: int = 0
    var ok: bool = false
}

/* 读取 Huffman 树描述：直接 4bit 权重或 FSE 压缩权重 */
function zstd_read_huff(data: byte[], pos: int, end: int): ZstdHuffResult {
    var res = new ZstdHuffResult()
    if pos >= end {
        return res
    }
    var b0 = data[pos] & 255
    if b0 >= 128 {
        var n = b0 - 127
        var need = (n + 1) / 2
        if pos + 1 + need > end {
            return res
        }
        var weights = new int[](n)
        var i = 0
        while i < n {
            var bv = data[pos + 1 + (i / 2)] & 255
            if (i & 1) == 0 {
                weights[i] = bv >> 4
            } else {
                weights[i] = bv & 15
            }
            i += 1
        }
        var t = zstd_huff_build(weights, n)
        if t == nil {
            return res
        }
        res.table = t
        res.next = pos + 1 + need
        res.ok = true
        return res
    }
    var csize = b0
    if csize <= 0 || pos + 1 + csize > end {
        return res
    }
    var rstart = pos + 1
    var rend = pos + 1 + csize
    var fr = zstd_read_fse(data, rstart, rend, 12, 8)
    if !fr.ok {
        return res
    }
    var wv: Vector<int> = zstd_fse_decode_weights(data, fr.next, rend, fr.table)
    var wn = wv.length()
    if wn <= 0 || wn > 255 {
        return res
    }
    var weights2 = new int[](wn)
    var i2 = 0
    while i2 < wn {
        weights2[i2] = wv.get(i2)
        i2 += 1
    }
    var t2 = zstd_huff_build(weights2, wn)
    if t2 == nil {
        return res
    }
    res.table = t2
    res.next = rend
    res.ok = true
    return res
}

/* 解码单个 Huffman 流（反向位流） */
function zstd_huff_decode_stream(data: byte[], start: int, end: int,
                                 out: Buffer, count: int,
                                 t: ZstdHuffTable): bool {
    if count <= 0 {
        return true
    }
    if start >= end {
        return false
    }
    var br = new ZstdBitReader(data, start, end)
    if br.err {
        return false
    }
    var i = 0
    while i < count {
        if br.remaining <= 0 {
            return false
        }
        var idx = br.peekBits(t.log)
        if idx < 0 || idx >= t.symbols.length {
            return false
        }
        out.writeUint8(t.symbols[idx] & 255)
        br.skipBits(t.nbBits[idx])
        if br.overflow {
            return false
        }
        i += 1
    }
    return true
}

class ZstdFrameState {
    var ro1: int = 1
    var ro2: int = 4
    var ro3: int = 8
    var llTable: ZstdFseTable = nil
    var ofTable: ZstdFseTable = nil
    var mlTable: ZstdFseTable = nil
    var huf: ZstdHuffTable = nil
}

function zstd_decode_block(data: byte[], start: int, end: int, out: Buffer,
                           st: ZstdFrameState): bool {
    if start >= end {
        return false
    }
    var pos = start
    var h0 = data[pos] & 255
    var ltype = h0 & 3
    var sf = (h0 >> 2) & 3
    var regen = 0
    var lits = new Buffer()
    if ltype == 0 || ltype == 1 {
        var hsize = 1
        if (sf & 1) == 0 {
            regen = h0 >> 3
            hsize = 1
        } else if sf == 1 {
            if pos + 1 >= end {
                return false
            }
            regen = (h0 >> 4) + ((data[pos + 1] & 255) << 4)
            hsize = 2
        } else {
            if pos + 2 >= end {
                return false
            }
            regen = (h0 >> 4) + ((data[pos + 1] & 255) << 4) +
                    ((data[pos + 2] & 255) << 12)
            hsize = 3
        }
        pos += hsize
        if ltype == 0 {
            if pos + regen > end {
                return false
            }
            var li = 0
            while li < regen {
                lits.writeUint8(data[pos + li] & 255)
                li += 1
            }
            pos += regen
        } else {
            if pos >= end {
                return false
            }
            var rv = data[pos] & 255
            pos += 1
            var li2 = 0
            while li2 < regen {
                lits.writeUint8(rv)
                li2 += 1
            }
        }
    } else {
        var hsize2 = 3
        var litSize = 0
        var litCSize = 0
        var singleStream = false
        if sf == 0 || sf == 1 {
            if pos + 3 > end {
                return false
            }
            hsize2 = 3
            var hv3 = (data[pos] & 255) + ((data[pos + 1] & 255) << 8) +
                      ((data[pos + 2] & 255) << 16)
            litSize = (hv3 >> 4) & 1023
            litCSize = (hv3 >> 14) & 1023
            if sf == 0 {
                singleStream = true
            }
        } else if sf == 2 {
            if pos + 4 > end {
                return false
            }
            hsize2 = 4
            var hv4 = (data[pos] & 255) + ((data[pos + 1] & 255) << 8) +
                      ((data[pos + 2] & 255) << 16) +
                      ((data[pos + 3] & 255) << 24)
            litSize = (hv4 >> 4) & 16383
            litCSize = (hv4 >> 18) & 16383
        } else {
            if pos + 5 > end {
                return false
            }
            hsize2 = 5
            var hv5 = (data[pos] & 255) + ((data[pos + 1] & 255) << 8) +
                      ((data[pos + 2] & 255) << 16) +
                      ((data[pos + 3] & 255) << 24) +
                      ((data[pos + 4] & 255) << 32)
            litSize = (hv5 >> 4) & 262143
            litCSize = (hv5 >> 22) & 262143
        }
        pos += hsize2
        if pos + litCSize > end {
            return false
        }
        var cStart = pos
        var cEnd = pos + litCSize
        var ht: ZstdHuffTable = nil
        var dStart = cStart
        if ltype == 2 {
            var hr = zstd_read_huff(data, cStart, cEnd)
            if !hr.ok {
                return false
            }
            ht = hr.table
            dStart = hr.next
            st.huf = ht
        } else {
            if st.huf == nil {
                return false
            }
            ht = st.huf
        }
        if ht == nil {
            return false
        }
        if singleStream {
            if !zstd_huff_decode_stream(data, dStart, cEnd, lits, litSize, ht) {
                return false
            }
        } else {
            if dStart + 6 > cEnd {
                return false
            }
            var j1 = (data[dStart] & 255) + ((data[dStart + 1] & 255) << 8)
            var j2 = (data[dStart + 2] & 255) + ((data[dStart + 3] & 255) << 8)
            var j3 = (data[dStart + 4] & 255) + ((data[dStart + 5] & 255) << 8)
            var sp0 = dStart + 6
            if sp0 + j1 + j2 + j3 > cEnd {
                return false
            }
            var segSize = (litSize + 3) / 4
            if !zstd_huff_decode_stream(data, sp0, sp0 + j1, lits, segSize, ht) {
                return false
            }
            sp0 += j1
            if !zstd_huff_decode_stream(data, sp0, sp0 + j2, lits, segSize, ht) {
                return false
            }
            sp0 += j2
            if !zstd_huff_decode_stream(data, sp0, sp0 + j3, lits, segSize, ht) {
                return false
            }
            sp0 += j3
            var lastSeg = litSize - segSize * 3
            if !zstd_huff_decode_stream(data, sp0, cEnd, lits, lastSeg, ht) {
                return false
            }
        }
        pos = cEnd
        regen = litSize
    }
    var litCount = regen
    if pos >= end {
        return false
    }
    var b0 = data[pos] & 255
    pos += 1
    var nseq = 0
    if b0 == 0 {
        var lc = 0
        while lc < litCount {
            out.writeUint8(lits.getUint8(lc))
            lc += 1
        }
        return true
    } else if b0 < 128 {
        nseq = b0
    } else if b0 < 255 {
        if pos >= end {
            return false
        }
        nseq = ((b0 - 128) << 8) + (data[pos] & 255)
        pos += 1
    } else {
        if pos + 1 >= end {
            return false
        }
        nseq = (data[pos] & 255) + ((data[pos + 1] & 255) << 8) + 32512
        pos += 2
    }
    if pos >= end {
        return false
    }
    var modes = data[pos] & 255
    pos += 1
    if (modes & 3) != 0 {
        return false
    }
    var llMode = (modes >> 6) & 3
    var ofMode = (modes >> 4) & 3
    var mlMode = (modes >> 2) & 3
    var tll: ZstdFseTable = nil
    var tof: ZstdFseTable = nil
    var tml: ZstdFseTable = nil
    /* 表描述顺序：Literals_Length → Offset → Match_Length */
    if llMode == 0 {
        tll = zstd_ll_table()
    } else if llMode == 1 {
        if pos >= end {
            return false
        }
        tll = zstd_rle_table(data[pos] & 255)
        pos += 1
    } else if llMode == 2 {
        var rll = zstd_read_fse(data, pos, end, 35, 9)
        if !rll.ok {
            return false
        }
        tll = rll.table
        pos = rll.next
    } else {
        if st.llTable == nil {
            return false
        }
        tll = st.llTable
    }
    if ofMode == 0 {
        tof = zstd_of_table()
    } else if ofMode == 1 {
        if pos >= end {
            return false
        }
        tof = zstd_rle_table(data[pos] & 255)
        pos += 1
    } else if ofMode == 2 {
        var rof = zstd_read_fse(data, pos, end, 31, 8)
        if !rof.ok {
            return false
        }
        tof = rof.table
        pos = rof.next
    } else {
        if st.ofTable == nil {
            return false
        }
        tof = st.ofTable
    }
    if mlMode == 0 {
        tml = zstd_ml_table()
    } else if mlMode == 1 {
        if pos >= end {
            return false
        }
        tml = zstd_rle_table(data[pos] & 255)
        pos += 1
    } else if mlMode == 2 {
        var rml = zstd_read_fse(data, pos, end, 52, 9)
        if !rml.ok {
            return false
        }
        tml = rml.table
        pos = rml.next
    } else {
        if st.mlTable == nil {
            return false
        }
        tml = st.mlTable
    }
    st.llTable = tll
    st.ofTable = tof
    st.mlTable = tml
    if pos >= end {
        return false
    }
    var r = new ZstdBitReader(data, pos, end)
    if r.err {
        return false
    }
    var stateLL = r.readBits(tll.log)
    var stateOF = r.readBits(tof.log)
    var stateML = r.readBits(tml.log)
    var litPos = 0
    var i = 0
    while i < nseq {
        if r.err {
            return false
        }
        var llSym = tll.symbols[stateLL]
        var ofSym = tof.symbols[stateOF]
        var mlSym = tml.symbols[stateML]
        var ofExtra = r.readBits(ofSym)
        var ofVal = (1 << ofSym) + ofExtra
        var mlExtra = r.readBits(zstd_ml_bits(mlSym))
        var mlLen = zstd_ml_base(mlSym) + mlExtra
        var llExtra = r.readBits(zstd_ll_bits(llSym))
        var llLen = zstd_ll_base(llSym) + llExtra
        if litPos + llLen > litCount {
            return false
        }
        var k = 0
        while k < llLen {
            out.writeUint8(lits.getUint8(litPos + k))
            k += 1
        }
        litPos += llLen
        var offset = 0
        if ofVal > 3 {
            offset = ofVal - 3
            st.ro3 = st.ro2
            st.ro2 = st.ro1
            st.ro1 = offset
        } else if llLen > 0 {
            if ofVal == 1 {
                offset = st.ro1
            } else if ofVal == 2 {
                offset = st.ro2
                var t2 = st.ro2
                st.ro2 = st.ro1
                st.ro1 = t2
            } else {
                offset = st.ro3
                var t3 = st.ro3
                st.ro3 = st.ro2
                st.ro2 = st.ro1
                st.ro1 = t3
            }
        } else {
            if ofVal == 1 {
                offset = st.ro2
                var a1 = st.ro2
                st.ro2 = st.ro1
                st.ro1 = a1
            } else if ofVal == 2 {
                offset = st.ro3
                var b3 = st.ro3
                st.ro3 = st.ro2
                st.ro2 = st.ro1
                st.ro1 = b3
            } else {
                offset = st.ro1 - 1
                st.ro3 = st.ro2
                st.ro2 = st.ro1
                st.ro1 = offset
            }
        }
        if offset <= 0 || offset > out.length() {
            return false
        }
        var m = 0
        while m < mlLen {
            var vv = out.getUint8(out.length() - offset)
            out.writeUint8(vv)
            m += 1
        }
        if i < nseq - 1 {
            stateLL = tll.baseline[stateLL] + r.readBits(tll.nbBits[stateLL])
            stateML = tml.baseline[stateML] + r.readBits(tml.nbBits[stateML])
            stateOF = tof.baseline[stateOF] + r.readBits(tof.nbBits[stateOF])
        }
        i += 1
    }
    var rem = litCount - litPos
    var k2 = 0
    while k2 < rem {
        out.writeUint8(lits.getUint8(litPos + k2))
        k2 += 1
    }
    return true
}

export function zstd_decompress(b: byte[]): byte[] {
    if !is_zstd(b) {
        return new byte[](0)
    }
    var n = b.length
    var pos = 4
    if pos >= n {
        return new byte[](0)
    }
    var fhd = b[pos] & 255
    pos += 1
    if (fhd & 8) != 0 {
        return new byte[](0)
    }
    var single = (fhd & 32) != 0
    var fcsFlag = (fhd >> 6) & 3
    var dictFlag = fhd & 3
    var windowSize = 0
    if !single {
        if pos >= n {
            return new byte[](0)
        }
        var wd = b[pos] & 255
        pos += 1
        var exp = wd >> 3
        var mant = wd & 7
        var wbase = 1 << (10 + exp)
        windowSize = wbase + (wbase >> 3) * mant
    }
    var didSize = 0
    if dictFlag == 1 {
        didSize = 1
    } else if dictFlag == 2 {
        didSize = 2
    } else if dictFlag == 3 {
        didSize = 4
    }
    if pos + didSize > n {
        return new byte[](0)
    }
    pos += didSize
    var fcsSize = 0
    if fcsFlag == 0 {
        if single {
            fcsSize = 1
        }
    } else if fcsFlag == 1 {
        fcsSize = 2
    } else if fcsFlag == 2 {
        fcsSize = 4
    } else {
        fcsSize = 8
    }
    if pos + fcsSize > n {
        return new byte[](0)
    }
    var fcs = 0
    if fcsSize == 1 {
        fcs = b[pos] & 255
    } else if fcsSize == 2 {
        fcs = (b[pos] & 255) + ((b[pos + 1] & 255) << 8) + 256
    } else if fcsSize == 4 {
        fcs = (b[pos] & 255) + ((b[pos + 1] & 255) << 8) +
              ((b[pos + 2] & 255) << 16) + ((b[pos + 3] & 255) << 24)
    } else {
        var hi = (b[pos + 4] & 255) + (b[pos + 5] & 255) + (b[pos + 6] & 255) +
                 (b[pos + 7] & 255)
        if hi != 0 {
            return new byte[](0)
        }
        fcs = (b[pos] & 255) + ((b[pos + 1] & 255) << 8) +
              ((b[pos + 2] & 255) << 16) + ((b[pos + 3] & 255) << 24)
    }
    pos += fcsSize
    if single {
        windowSize = fcs
    }
    var out = new Buffer()
    var st = new ZstdFrameState()
    var hasChecksum = (fhd & 4) != 0
    var done = false
    while !done {
        if pos + 3 > n {
            return new byte[](0)
        }
        var hv = (b[pos] & 255) + ((b[pos + 1] & 255) << 8) +
                 ((b[pos + 2] & 255) << 16)
        pos += 3
        var last = (hv & 1) != 0
        var btype = (hv >> 1) & 3
        var bsize = hv >> 3
        if btype == 3 {
            return new byte[](0)
        }
        if btype == 0 {
            if pos + bsize > n {
                return new byte[](0)
            }
            var i = 0
            while i < bsize {
                out.writeUint8(b[pos + i] & 255)
                i += 1
            }
            pos += bsize
        } else if btype == 1 {
            if pos >= n {
                return new byte[](0)
            }
            var rv = b[pos] & 255
            pos += 1
            var j = 0
            while j < bsize {
                out.writeUint8(rv)
                j += 1
            }
        } else {
            if pos + bsize > n {
                return new byte[](0)
            }
            if !zstd_decode_block(b, pos, pos + bsize, out, st) {
                return new byte[](0)
            }
            pos += bsize
        }
        if last {
            done = true
        }
    }
    if hasChecksum {
        pos += 4
    }
    return out.bytes()
}

/* ------------------------------------------------------------ 类封装 */

export class ZstdWriter {
    var pending: byte[] = nil

    init() {
        this.pending = nil
    }

    encode(data: byte[]): byte[] {
        return zstd_compress(data)
    }

    push(data: byte[]) {
        this.pending = data
    }

    bytes(): byte[] {
        return zstd_compress(this.pending)
    }
}

export class ZstdReader {
    var data: byte[]

    init(bytes: byte[]) {
        this.data = bytes
    }

    valid(): bool {
        return is_zstd(this.data)
    }

    decode(): byte[] {
        return zstd_decompress(this.data)
    }
}
