// ============================================================================
// YI 标准库 —— compress/deflate
//
// 纯 YI 实现的 DEFLATE（RFC 1951）与 zlib 容器（RFC 1950）：
//   deflate_raw(data)      裸 deflate 流（LZ77 + 动态 Huffman，BTYPE=2）
//   inflate_raw(deflate)   解析裸 deflate 流（存储/固定/动态 Huffman 均支持）
//   deflate(data)          zlib 容器：0x78 0x01 + 裸流 + adler32
//   inflate(zlib)          解析 zlib 容器
//   is_zlib(data)          是否 zlib 头（0x78）
//
// 压缩端使用 3 字节哈希链 LZ77 + 动态 Huffman；压缩后若不小于存储块则
// 自动退回存储块（BTYPE=0），保证小数据不会被膨胀。
// ============================================================================

import "crypto"

/* ------------------------------------------------------------ 位读写 */

class DeflateBitWriter {
    var buf: Buffer
    var bitbuf: int = 0
    var bitcount: int = 0

    init() {
        this.buf = new Buffer()
        this.bitbuf = 0
        this.bitcount = 0
    }

    writeBits(value: int, count: int) {
        var i = 0
        while i < count {
            var bit = (value >> i) & 1
            this.bitbuf = this.bitbuf | (bit << this.bitcount)
            this.bitcount += 1
            if this.bitcount == 8 {
                this.buf.writeUint8(this.bitbuf & 255)
                this.bitbuf = 0
                this.bitcount = 0
            }
            i += 1
        }
    }

    /* Huffman 码按 MSB 在前写入：先反转位序再按 LSB 写入 */
    writeCode(code: int, count: int) {
        var rev = 0
        var value = code
        var i = 0
        while i < count {
            rev = (rev << 1) | (value & 1)
            value = value >> 1
            i += 1
        }
        this.writeBits(rev, count)
    }

    finish(): byte[] {
        if this.bitcount > 0 {
            this.buf.writeUint8(this.bitbuf & 255)
            this.bitbuf = 0
            this.bitcount = 0
        }
        return this.buf.bytes()
    }
}

class DeflateBitReader {
    var bytes: byte[]
    var pos: int = 0
    var bitbuf: int = 0
    var bitcount: int = 0
    var overrun: bool = false

    init(data: byte[]) {
        this.bytes = data
        this.pos = 0
        this.bitbuf = 0
        this.bitcount = 0
        this.overrun = false
    }

    readBit(): int {
        if this.bitcount == 0 {
            if this.pos >= this.bytes.length {
                this.overrun = true
                return 0
            }
            this.bitbuf = this.bytes[this.pos] & 255
            this.pos += 1
            this.bitcount = 8
        }
        var bit = this.bitbuf & 1
        this.bitbuf = this.bitbuf >> 1
        this.bitcount -= 1
        return bit
    }

    readBits(count: int): int {
        var value = 0
        var i = 0
        while i < count {
            value = value | (this.readBit() << i)
            i += 1
        }
        return value
    }

    align() {
        this.bitbuf = 0
        this.bitcount = 0
    }
}

/* ------------------------------------------------------------ Huffman 表 */

/* 频率 → 码长（max_bits 上限：lit/dist=15，code-length=7）。
 * 超过长度上限时把频率折半重建，直到满足限制。 */
function deflate_build_lengths(freqs: int[], count: int, max_bits: int): int[] {
    var work = new int[](count)
    var active = 0
    var only_symbol = -1
    var i = 0
    while i < count {
        work[i] = freqs[i]
        if work[i] > 0 {
            active += 1
            only_symbol = i
        }
        i += 1
    }
    var lengths = new int[](count)
    if active == 0 {
        return lengths
    }
    if active == 1 {
        lengths[only_symbol] = 1
        return lengths
    }
    var max_nodes = count * 2 + 2
    while true {
        var weight = new int[](max_nodes)
        var parent = new int[](max_nodes)
        var used = new int[](max_nodes)
        var nodes = 0
        var active_nodes = 0
        var k = 0
        while k < count {
            weight[k] = work[k]
            parent[k] = -1
            if work[k] > 0 {
                used[k] = 1
                active_nodes += 1
                nodes = k + 1
            } else {
                used[k] = 0
            }
            k += 1
        }
        nodes = count
        while active_nodes > 1 {
            var first = -1
            var second = -1
            var scan = 0
            while scan < nodes {
                if parent[scan] == -1 && used[scan] == 1 {
                    if first < 0 || weight[scan] < weight[first] {
                        second = first
                        first = scan
                    } else if second < 0 || weight[scan] < weight[second] {
                        second = scan
                    }
                }
                scan += 1
            }
            if first < 0 || second < 0 {
                break
            }
            var new_node = nodes
            nodes += 1
            weight[new_node] = weight[first] + weight[second]
            parent[new_node] = -1
            used[new_node] = 1
            parent[first] = new_node
            parent[second] = new_node
            active_nodes -= 1
        }
        var too_deep = false
        i = 0
        while i < count {
            lengths[i] = 0
            if work[i] > 0 {
                var depth = 0
                var p = i
                while parent[p] != -1 {
                    p = parent[p]
                    depth += 1
                }
                lengths[i] = depth
                if depth > max_bits {
                    too_deep = true
                }
            }
            i += 1
        }
        if !too_deep {
            return lengths
        }
        i = 0
        while i < count {
            if work[i] > 1 {
                work[i] = (work[i] + 1) / 2
            }
            i += 1
        }
    }
    return lengths
}

/* 由码长生成规范 Huffman 编码值（写码时再反转位序） */
function deflate_build_codes(lengths: int[], count: int, max_bits: int): int[] {
    var codes = new int[](count)
    var bl_count = new int[](max_bits + 1)
    var i = 0
    while i < count {
        if lengths[i] > 0 {
            bl_count[lengths[i]] += 1
        }
        i += 1
    }
    var next_code = new int[](max_bits + 1)
    var code = 0
    var bits = 1
    while bits <= max_bits {
        code = (code + bl_count[bits - 1]) << 1
        next_code[bits] = code
        bits += 1
    }
    i = 0
    while i < count {
        var len = lengths[i]
        if len > 0 {
            codes[i] = next_code[len]
            next_code[len] += 1
        }
        i += 1
    }
    return codes
}

class DeflateHuffman {
    var counts: int[]
    var symbols: int[] = []
    var max_bits: int = 15

    init(lengths: int[], limit: int) {
        this.max_bits = limit
        this.counts = new int[](limit + 1)
        var i = 0
        while i < lengths.length {
            if lengths[i] > 0 && lengths[i] <= limit {
                this.counts[lengths[i]] += 1
            }
            i += 1
        }
        var offsets = new int[](limit + 1)
        var total = 0
        var len = 1
        while len <= limit {
            offsets[len] = total
            total += this.counts[len]
            len += 1
        }
        this.symbols = new int[](total)
        i = 0
        while i < lengths.length {
            var l = lengths[i]
            if l > 0 && l <= limit {
                this.symbols[offsets[l]] = i
                offsets[l] += 1
            }
            i += 1
        }
    }

    decode(reader: DeflateBitReader): int {
        var code = 0
        var first = 0
        var index = 0
        var len = 1
        while len <= this.max_bits {
            code = code | reader.readBit()
            var cnt = this.counts[len]
            if code - cnt < first {
                var at = index + (code - first)
                if at >= 0 && at < this.symbols.length {
                    return this.symbols[at]
                }
                return -1
            }
            index += cnt
            first += cnt
            first = first << 1
            code = code << 1
            len += 1
        }
        return -1
    }
}

/* ------------------------------------------------------------ 码表辅助 */

function deflate_length_code(len: int): int {
    if len <= 10 {
        return 257 + (len - 3)
    }
    if len == 258 {
        return 285
    }
    if len <= 18 {
        return 265 + (len - 11) / 2
    }
    if len <= 34 {
        return 269 + (len - 19) / 4
    }
    if len <= 66 {
        return 273 + (len - 35) / 8
    }
    if len <= 130 {
        return 277 + (len - 67) / 16
    }
    if len <= 257 {
        return 281 + (len - 131) / 32
    }
    return 285
}

function deflate_length_extra(code: int): int {
    if code <= 264 {
        return 0
    }
    if code <= 268 {
        return 1
    }
    if code <= 272 {
        return 2
    }
    if code <= 276 {
        return 3
    }
    if code <= 280 {
        return 4
    }
    if code <= 284 {
        return 5
    }
    return 0
}

function deflate_length_base(code: int): int {
    if code <= 264 {
        return code - 257 + 3
    }
    if code == 265 {
        return 11
    }
    if code == 266 {
        return 13
    }
    if code == 267 {
        return 15
    }
    if code == 268 {
        return 17
    }
    if code == 269 {
        return 19
    }
    if code == 270 {
        return 23
    }
    if code == 271 {
        return 27
    }
    if code == 272 {
        return 31
    }
    if code == 273 {
        return 35
    }
    if code == 274 {
        return 43
    }
    if code == 275 {
        return 51
    }
    if code == 276 {
        return 59
    }
    if code == 277 {
        return 67
    }
    if code == 278 {
        return 83
    }
    if code == 279 {
        return 99
    }
    if code == 280 {
        return 115
    }
    if code == 281 {
        return 131
    }
    if code == 282 {
        return 163
    }
    if code == 283 {
        return 195
    }
    if code == 284 {
        return 227
    }
    return 258
}

function deflate_distance_code(dist: int): int {
    if dist <= 4 {
        return dist - 1
    }
    if dist <= 6 {
        return 4
    }
    if dist <= 8 {
        return 5
    }
    if dist <= 16 {
        return 6 + (dist - 9) / 4
    }
    if dist <= 32 {
        return 8 + (dist - 17) / 8
    }
    if dist <= 64 {
        return 10 + (dist - 33) / 16
    }
    if dist <= 128 {
        return 12 + (dist - 65) / 32
    }
    if dist <= 256 {
        return 14 + (dist - 129) / 64
    }
    if dist <= 512 {
        return 16 + (dist - 257) / 128
    }
    if dist <= 1024 {
        return 18 + (dist - 513) / 256
    }
    if dist <= 2048 {
        return 20 + (dist - 1025) / 512
    }
    if dist <= 4096 {
        return 22 + (dist - 2049) / 1024
    }
    if dist <= 8192 {
        return 24 + (dist - 4097) / 2048
    }
    if dist <= 16384 {
        return 26 + (dist - 8193) / 4096
    }
    return 28 + (dist - 16385) / 8192
}

function deflate_distance_extra(code: int): int {
    if code <= 3 {
        return 0
    }
    return (code - 2) / 2
}

function deflate_distance_base(code: int): int {
    if code <= 3 {
        return code + 1
    }
    var extra = (code - 2) / 2
    var base = (1 << (extra + 1)) + 1
    if (code & 1) != 0 {
        base = base + (1 << extra)
    }
    return base
}

function deflate_hash3(data: byte[], pos: int): int {
    var a = data[pos] & 255
    var b = data[pos + 1] & 255
    var c = data[pos + 2] & 255
    return (a * 257 + b * 263 + c * 17) & 32767
}

/* 存储块（BTYPE=0）兜底：动态块更大或空数据时使用 */
function deflate_stored_raw(data: byte[]): byte[] {
    var buf = new Buffer()
    var n = 0
    if data != nil {
        n = data.length
    }
    if n == 0 {
        buf.writeUint8(1)
        buf.writeUint8(0)
        buf.writeUint8(0)
        buf.writeUint8(255)
        buf.writeUint8(255)
        return buf.bytes()
    }
    var off = 0
    while off < n {
        var len = n - off
        if len > 65535 {
            len = 65535
        }
        if off + len >= n {
            buf.writeUint8(1)
        } else {
            buf.writeUint8(0)
        }
        buf.writeUint8(len & 255)
        buf.writeUint8((len >> 8) & 255)
        var nlen = (~len) & 65535
        buf.writeUint8(nlen & 255)
        buf.writeUint8((nlen >> 8) & 255)
        var i = 0
        while i < len {
            buf.writeUint8(data[off + i] & 255)
            i += 1
        }
        off += len
    }
    return buf.bytes()
}

/* ------------------------------------------------------------ 压缩 */

/* 裸 deflate 流：LZ77 匹配 + 动态 Huffman（BTYPE=2） */
export function deflate_raw(data: byte[]): byte[] {
    var n = 0
    if data != nil {
        n = data.length
    }
    if n == 0 {
        return deflate_stored_raw(data)
    }
    var head = new int[](32768)
    var prev = new int[](n)
    var lit_freq = new int[](286)
    var dist_freq = new int[](30)
    var tok_sym: Vector<int> = []
    var tok_len_extra_bits: Vector<int> = []
    var tok_len_extra_val: Vector<int> = []
    var tok_dist_sym: Vector<int> = []
    var tok_dist_extra_bits: Vector<int> = []
    var tok_dist_extra_val: Vector<int> = []

    var pos = 0
    while pos < n {
        var best_len = 0
        var best_dist = 0
        if pos + 3 <= n {
            var h = deflate_hash3(data, pos)
            var cand_enc = head[h]
            prev[pos] = cand_enc
            head[h] = pos + 1
            var chain = 0
            while cand_enc != 0 && chain < 64 {
                var cand = cand_enc - 1
                if pos - cand > 32768 {
                    break
                }
                var match_len = 0
                while match_len < 258 && pos + match_len < n &&
                      (data[cand + match_len] & 255) == (data[pos + match_len] & 255) {
                    match_len += 1
                }
                if match_len >= 3 && match_len > best_len {
                    best_len = match_len
                    best_dist = pos - cand
                    if match_len == 258 {
                        break
                    }
                }
                cand_enc = prev[cand]
                chain += 1
            }
        }
        if best_len >= 3 {
            var lcode = deflate_length_code(best_len)
            var lext_bits = deflate_length_extra(lcode)
            var lext_val = 0
            if lext_bits > 0 {
                lext_val = best_len - deflate_length_base(lcode)
            }
            var dcode = deflate_distance_code(best_dist)
            var dext_bits = deflate_distance_extra(dcode)
            var dext_val = 0
            if dext_bits > 0 {
                dext_val = best_dist - deflate_distance_base(dcode)
            }
            tok_sym.push(lcode)
            tok_len_extra_bits.push(lext_bits)
            tok_len_extra_val.push(lext_val)
            tok_dist_sym.push(dcode)
            tok_dist_extra_bits.push(dext_bits)
            tok_dist_extra_val.push(dext_val)
            lit_freq[lcode] += 1
            dist_freq[dcode] += 1
            /* 把匹配区间内后续位置也登记进哈希链 */
            var k = 1
            while k < best_len && pos + k + 3 <= n {
                var hk = deflate_hash3(data, pos + k)
                prev[pos + k] = head[hk]
                head[hk] = pos + k + 1
                k += 1
            }
            pos += best_len
        } else {
            var byte_value = data[pos] & 255
            tok_sym.push(byte_value)
            tok_len_extra_bits.push(0)
            tok_len_extra_val.push(0)
            tok_dist_sym.push(-1)
            tok_dist_extra_bits.push(0)
            tok_dist_extra_val.push(0)
            lit_freq[byte_value] += 1
            pos += 1
        }
    }
    lit_freq[256] = 1

    var lit_lengths = deflate_build_lengths(lit_freq, 286, 15)
    var dist_lengths = deflate_build_lengths(dist_freq, 30, 15)
    /* 动态块要求至少有一个距离码 */
    var has_dist = false
    var di = 0
    while di < 30 {
        if dist_lengths[di] > 0 {
            has_dist = true
        }
        di += 1
    }
    if !has_dist {
        dist_lengths[0] = 1
    }
    var lit_codes = deflate_build_codes(lit_lengths, 286, 15)
    var dist_codes = deflate_build_codes(dist_lengths, 30, 15)

    /* 裁剪 HLIT / HDIST */
    var hlit = 286
    while hlit > 257 && lit_lengths[hlit - 1] == 0 {
        hlit -= 1
    }
    var hdist = 30
    while hdist > 1 && dist_lengths[hdist - 1] == 0 {
        hdist -= 1
    }

    /* 把两张码长表用 0/16/17/18 游程编码成 code-length 序列 */
    var seq: Vector<int> = []
    var seq_extra_bits: Vector<int> = []
    var seq_extra_val: Vector<int> = []
    var cl_freq = new int[](19)
    var lens_seq = new int[](hlit + hdist)
    var li = 0
    while li < hlit {
        lens_seq[li] = lit_lengths[li]
        li += 1
    }
    var dj = 0
    while dj < hdist {
        lens_seq[hlit + dj] = dist_lengths[dj]
        dj += 1
    }
    var idx = 0
    var total_lens = hlit + hdist
    while idx < total_lens {
        var cur = lens_seq[idx]
        var run = 1
        while idx + run < total_lens && lens_seq[idx + run] == cur {
            run += 1
        }
        if cur == 0 {
            var remain = run
            while remain >= 11 {
                var take = remain
                if take > 138 {
                    take = 138
                }
                seq.push(18)
                seq_extra_bits.push(7)
                seq_extra_val.push(take - 11)
                cl_freq[18] += 1
                remain -= take
            }
            if remain >= 3 {
                seq.push(17)
                seq_extra_bits.push(3)
                seq_extra_val.push(remain - 3)
                cl_freq[17] += 1
                remain = 0
            }
            while remain > 0 {
                seq.push(0)
                seq_extra_bits.push(0)
                seq_extra_val.push(0)
                cl_freq[0] += 1
                remain -= 1
            }
        } else {
            seq.push(cur)
            seq_extra_bits.push(0)
            seq_extra_val.push(0)
            cl_freq[cur] += 1
            var left = run - 1
            while left >= 3 {
                var take2 = left
                if take2 > 6 {
                    take2 = 6
                }
                seq.push(16)
                seq_extra_bits.push(2)
                seq_extra_val.push(take2 - 3)
                cl_freq[16] += 1
                left -= take2
            }
            while left > 0 {
                seq.push(cur)
                seq_extra_bits.push(0)
                seq_extra_val.push(0)
                cl_freq[cur] += 1
                left -= 1
            }
        }
        idx += run
    }
    var cl_lengths = deflate_build_lengths(cl_freq, 19, 7)
    var cl_codes = deflate_build_codes(cl_lengths, 19, 7)
    var order: int[] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    var hclen = 4
    var oi = 0
    while oi < 19 {
        if cl_lengths[order[oi]] != 0 {
            if oi + 1 > hclen {
                hclen = oi + 1
            }
        }
        oi += 1
    }

    var writer = new DeflateBitWriter()
    writer.writeBits(1, 1)                 /* BFINAL=1 */
    writer.writeBits(2, 2)                 /* BTYPE=2 动态 Huffman */
    writer.writeBits(hlit - 257, 5)
    writer.writeBits(hdist - 1, 5)
    writer.writeBits(hclen - 4, 4)
    oi = 0
    while oi < hclen {
        writer.writeBits(cl_lengths[order[oi]], 3)
        oi += 1
    }
    var si = 0
    while si < seq.length {
        var sym = seq[si]
        writer.writeCode(cl_codes[sym], cl_lengths[sym])
        if seq_extra_bits[si] > 0 {
            writer.writeBits(seq_extra_val[si], seq_extra_bits[si])
        }
        si += 1
    }
    var ti = 0
    while ti < tok_sym.length {
        writer.writeCode(lit_codes[tok_sym[ti]], lit_lengths[tok_sym[ti]])
        if tok_len_extra_bits[ti] > 0 {
            writer.writeBits(tok_len_extra_val[ti], tok_len_extra_bits[ti])
        }
        if tok_dist_sym[ti] >= 0 {
            var dsym = tok_dist_sym[ti]
            writer.writeCode(dist_codes[dsym], dist_lengths[dsym])
            if tok_dist_extra_bits[ti] > 0 {
                writer.writeBits(tok_dist_extra_val[ti], tok_dist_extra_bits[ti])
            }
        }
        ti += 1
    }
    writer.writeCode(lit_codes[256], lit_lengths[256])
    var compressed = writer.finish()
    /* 小数据或不可压缩数据：动态块不小于存储块时退回存储块 */
    var stored_size = n + ((n + 65534) / 65535) * 5
    if compressed.length >= stored_size {
        return deflate_stored_raw(data)
    }
    return compressed
}

/* ------------------------------------------------------------ 解压 */

function deflate_inflate_fixed(): DeflateHuffman {
    var lit_len = new int[](288)
    var i = 0
    while i <= 143 {
        lit_len[i] = 8
        i += 1
    }
    while i <= 255 {
        lit_len[i] = 9
        i += 1
    }
    while i <= 279 {
        lit_len[i] = 7
        i += 1
    }
    while i <= 287 {
        lit_len[i] = 8
        i += 1
    }
    return new DeflateHuffman(lit_len, 15)
}

function deflate_inflate_fixed_dist(): DeflateHuffman {
    var dist_len = new int[](32)
    var i = 0
    while i < 32 {
        dist_len[i] = 5
        i += 1
    }
    return new DeflateHuffman(dist_len, 15)
}

function deflate_inflate_codes(reader: DeflateBitReader, lit_huff: DeflateHuffman,
                              dist_huff: DeflateHuffman, out: Buffer): bool {
    while true {
        if reader.overrun {
            return false
        }
        var sym = lit_huff.decode(reader)
        if sym < 0 {
            return false
        }
        if sym < 256 {
            out.writeUint8(sym & 255)
        } else if sym == 256 {
            return true
        } else {
            if sym < 257 || sym > 285 {
                return false
            }
            var length = deflate_length_base(sym)
            var lext = deflate_length_extra(sym)
            if lext > 0 {
                length += reader.readBits(lext)
            }
            var dsym = dist_huff.decode(reader)
            if dsym < 0 || dsym > 29 {
                return false
            }
            var dist = deflate_distance_base(dsym)
            var dext = deflate_distance_extra(dsym)
            if dext > 0 {
                dist += reader.readBits(dext)
            }
            if dist <= 0 || dist > out.length() {
                return false
            }
            var k = 0
            while k < length {
                var value = out.getUint8(out.length() - dist)
                out.writeUint8(value & 255)
                k += 1
            }
        }
    }
    return false
}

/* 解析裸 deflate 流：支持存储块（BTYPE=0）、固定 Huffman（1）、动态 Huffman（2） */
export function inflate_raw(b: byte[]): byte[] {
    var out = new Buffer()
    if b == nil || b.length == 0 {
        return out.bytes()
    }
    var reader = new DeflateBitReader(b)
    var final = false
    while !final {
        final = reader.readBit() != 0
        var btype = reader.readBits(2)
        if btype == 0 {
            reader.align()
            if reader.pos + 4 > b.length {
                return new byte[](0)
            }
            var len = (b[reader.pos] & 255) + (b[reader.pos + 1] & 255) * 256
            reader.pos += 4
            if reader.pos + len > b.length {
                return new byte[](0)
            }
            var i = 0
            while i < len {
                out.writeUint8(b[reader.pos] & 255)
                reader.pos += 1
                i += 1
            }
        } else if btype == 1 {
            var fixed_lit = deflate_inflate_fixed()
            var fixed_dist = deflate_inflate_fixed_dist()
            if !deflate_inflate_codes(reader, fixed_lit, fixed_dist, out) {
                return new byte[](0)
            }
        } else if btype == 2 {
            var hlit = reader.readBits(5) + 257
            var hdist = reader.readBits(5) + 1
            var hclen = reader.readBits(4) + 4
            var order: int[] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
            var cl_lengths = new int[](19)
            var ci = 0
            while ci < hclen {
                cl_lengths[order[ci]] = reader.readBits(3)
                ci += 1
            }
            var cl_huff = new DeflateHuffman(cl_lengths, 7)
            var total = hlit + hdist
            var all_lengths = new int[](total)
            var idx = 0
            while idx < total {
                var sym = cl_huff.decode(reader)
                if sym < 0 {
                    return new byte[](0)
                }
                if sym <= 15 {
                    all_lengths[idx] = sym
                    idx += 1
                } else if sym == 16 {
                    if idx == 0 {
                        return new byte[](0)
                    }
                    var prev_len = all_lengths[idx - 1]
                    var rep = reader.readBits(2) + 3
                    while rep > 0 && idx < total {
                        all_lengths[idx] = prev_len
                        idx += 1
                        rep -= 1
                    }
                } else if sym == 17 {
                    var rep17 = reader.readBits(3) + 3
                    while rep17 > 0 && idx < total {
                        all_lengths[idx] = 0
                        idx += 1
                        rep17 -= 1
                    }
                } else if sym == 18 {
                    var rep18 = reader.readBits(7) + 11
                    while rep18 > 0 && idx < total {
                        all_lengths[idx] = 0
                        idx += 1
                        rep18 -= 1
                    }
                } else {
                    return new byte[](0)
                }
            }
            var lit_lens = new int[](hlit)
            var di = 0
            while di < hlit {
                lit_lens[di] = all_lengths[di]
                di += 1
            }
            var dist_lens = new int[](hdist)
            var dk = 0
            while dk < hdist {
                dist_lens[dk] = all_lengths[hlit + dk]
                dk += 1
            }
            var lit_huff = new DeflateHuffman(lit_lens, 15)
            var dist_huff = new DeflateHuffman(dist_lens, 15)
            if !deflate_inflate_codes(reader, lit_huff, dist_huff, out) {
                return new byte[](0)
            }
        } else {
            return new byte[](0)
        }
    }
    return out.bytes()
}

/* zlib 容器：头 0x78 0x01 + 裸流 + adler32（大端） */
export function deflate(data: byte[]): byte[] {
    var buf = new Buffer()
    buf.writeUint8(120)
    buf.writeUint8(1)
    var body = deflate_raw(data)
    buf.writeBytes(body)
    var ad = crypto.adler32_bytes(data)
    buf.writeUint8((ad >> 24) & 255)
    buf.writeUint8((ad >> 16) & 255)
    buf.writeUint8((ad >> 8) & 255)
    buf.writeUint8(ad & 255)
    return buf.bytes()
}

/* 解析 zlib 容器：跳过 2 字节头，按裸流解析 */
export function inflate(b: byte[]): byte[] {
    if b == nil || b.length < 2 {
        return new byte[](0)
    }
    var body = new byte[](b.length - 2)
    var i = 0
    while i < body.length {
        body[i] = b[i + 2] & 255
        i += 1
    }
    return inflate_raw(body)
}

export function is_zlib(b: byte[]): bool {
    if b == nil || b.length < 2 {
        return false
    }
    return (b[0] & 255) == 'x'
}
