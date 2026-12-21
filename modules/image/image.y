// ============================================================================
// YI 标准库 —— image
//
// 位图图像（平台无关）：内存中的 RGB 图像 + PPM / BMP / PNG 编解码。
//   Image 类：getPixel / setPixel / getR / getG / getB / setRGB / fill / clone
//   img_new(w, h)                     新建图像
//   img_encode_ppm / img_decode_ppm     PPM（P6，二进制，无压缩）
//   img_encode_bmp / img_decode_bmp     BMP（24 位，自底向上，4 字节行对齐）
//   img_encode_png / img_decode_png     PNG（8 位 RGB，deflate 存储块）
//   img_invert / img_grayscale        反色 / 灰度（返回新图）
//   img_flip_horizontal / img_flip_vertical   翻转（返回新图）
//   img_crop(img, x, y, w, h)         裁剪（返回新图）
//   img_rgb(r, g, b)                  组装 0xRRGGBB
//
// 说明：像素按 RGB 三字节、行优先存放；PNG 使用 zlib 存储块（不压缩，
// 但格式完全合法，可被常见工具解码）。
// ============================================================================

import "bytes"
import "crypto"
import "compress"

export class Image {
    var w: int = 0
    var h: int = 0
    var pix: byte[]

    init(width: int, height: int) {
        this.w = width
        this.h = height
        var n = width * height * 3
        if n < 0 {
            n = 0
        }
        this.pix = new byte[](n)
    }

    getWidth(): int {
        return this.w
    }

    getHeight(): int {
        return this.h
    }

    getPixel(x: int, y: int): int {
        if x < 0 || y < 0 || x >= this.w || y >= this.h {
            return 0
        }
        var o = (y * this.w + x) * 3
        return ((this.pix[o] & 255) << 16) | ((this.pix[o + 1] & 255) << 8) | (this.pix[o + 2] & 255)
    }

    setPixel(x: int, y: int, rgb: int): void {
        if x < 0 || y < 0 || x >= this.w || y >= this.h {
            return
        }
        var o = (y * this.w + x) * 3
        this.pix[o] = (rgb >> 16) & 255
        this.pix[o + 1] = (rgb >> 8) & 255
        this.pix[o + 2] = rgb & 255
    }

    getR(x: int, y: int): int {
        return (this.getPixel(x, y) >> 16) & 255
    }

    getG(x: int, y: int): int {
        return (this.getPixel(x, y) >> 8) & 255
    }

    getB(x: int, y: int): int {
        return this.getPixel(x, y) & 255
    }

    setRGB(x: int, y: int, r: int, g: int, b: int): void {
        this.setPixel(x, y, img_rgb(r, g, b))
    }

    fill(rgb: int): void {
        var y = 0
        while y < this.h {
            var x = 0
            while x < this.w {
                this.setPixel(x, y, rgb)
                x += 1
            }
            y += 1
        }
    }

    clone(): Image {
        var out = new Image(this.w, this.h)
        var i = 0
        while i < this.pix.length {
            out.pix[i] = this.pix[i] & 255
            i += 1
        }
        return out
    }
}

export function img_rgb(r: int, g: int, b: int): int {
    return ((r & 255) << 16) | ((g & 255) << 8) | (b & 255)
}

export function img_new(w: int, h: int): Image {
    return new Image(w, h)
}

/* ---------------------------------------------------------------- 字节工具 */

function img_writeU16LE(buf: Buffer, v: int): void {
    buf.writeUint8(v & 255)
    buf.writeUint8((v >> 8) & 255)
}

function img_writeU32LE(buf: Buffer, v: int): void {
    buf.writeUint8(v & 255)
    buf.writeUint8((v >> 8) & 255)
    buf.writeUint8((v >> 16) & 255)
    buf.writeUint8((v >> 24) & 255)
}

function img_writeU32BE(buf: Buffer, v: int): void {
    buf.writeUint8((v >> 24) & 255)
    buf.writeUint8((v >> 16) & 255)
    buf.writeUint8((v >> 8) & 255)
    buf.writeUint8(v & 255)
}

function img_readU16LE(b: byte[], off: int): int {
    return (b[off] & 255) + (b[off + 1] & 255) * 256
}

function img_readU32LE(b: byte[], off: int): int {
    return (b[off] & 255) + (b[off + 1] & 255) * 256 + (b[off + 2] & 255) * 65536 +
           (b[off + 3] & 255) * 16777216
}

function img_readI32LE(b: byte[], off: int): int {
    var v = img_readU32LE(b, off)
    if v >= 2147483648 {
        return v - 4294967296
    }
    return v
}

function img_readU32BE(b: byte[], off: int): int {
    return (b[off] & 255) * 16777216 + (b[off + 1] & 255) * 65536 +
           (b[off + 2] & 255) * 256 + (b[off + 3] & 255)
}

function img_appendByte(buf: Buffer, v: int): void {
    buf.writeUint8(v & 255)
}

function img_appendBytes(buf: Buffer, b: byte[], off: int, cnt: int): void {
    var i = 0
    while i < cnt && off + i < b.length {
        buf.writeUint8(b[off + i] & 255)
        i += 1
    }
}

/* ---------------------------------------------------------------- PPM */

export function img_encode_ppm(img: Image): byte[] {
    var buf = new Buffer()
    buf.writeUint8(80)
    buf.writeUint8(54)
    buf.writeUint8(10)
    var header = (string)img.w + " " + (string)img.h + "\n255\n"
    var hb = bytes.from(header)
    img_appendBytes(buf, hb, 0, hb.length)
    var i = 0
    while i < img.pix.length {
        buf.writeUint8(img.pix[i] & 255)
        i += 1
    }
    return buf.bytes()
}

/* 跳过 PPM 头部的空白与 # 注释 */
function img_ppmSkip(b: byte[], i: int): int {
    var k = i
    while k < b.length {
        var c = b[k] & 255
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
            k += 1
        } else if c == '#' {
            while k < b.length && (b[k] & 255) != '\n' {
                k += 1
            }
        } else {
            break
        }
    }
    return k
}

/* 读一个十进制整数，返回结束位置 */
function img_ppmInt(b: byte[], i: int, out: Vector<int>): int {
    var k = i
    var v = 0
    while k < b.length {
        var c = b[k] & 255
        if c < '0' || c > '9' {
            break
        }
        v = v * 10 + (c - 48)
        k += 1
    }
    out.add(v)
    return k
}

export function img_decode_ppm(b: byte[]): Image {
    if b == nil || b.length < 2 {
        return new Image(0, 0)
    }
    /* 魔数 P6 */
    if (b[0] & 255) != 'P' || (b[1] & 255) != '6' {
        return new Image(0, 0)
    }
    var i = img_ppmSkip(b, 2)
    var nums: Vector<int> = []
    i = img_ppmInt(b, i, nums)
    i = img_ppmSkip(b, i)
    i = img_ppmInt(b, i, nums)
    i = img_ppmSkip(b, i)
    i = img_ppmInt(b, i, nums)
    i += 1
    if nums.length < 3 {
        return new Image(0, 0)
    }
    var w = nums[0]
    var h = nums[1]
    var img = new Image(w, h)
    var need = w * h * 3
    var k = 0
    while k < need && i + k < b.length {
        img.pix[k] = b[i + k] & 255
        k += 1
    }
    return img
}

/* ---------------------------------------------------------------- BMP */

function img_bmpRowSize(w: int): int {
    return ((w * 3 + 3) / 4) * 4
}

export function img_encode_bmp(img: Image): byte[] {
    var w = img.w
    var h = img.h
    var rowSize = img_bmpRowSize(w)
    var imgSize = rowSize * h
    var fileSize = 54 + imgSize
    var buf = new Buffer()
    /* 文件头 */
    buf.writeUint8(66)
    buf.writeUint8(77)
    img_writeU32LE(buf, fileSize)
    img_writeU32LE(buf, 0)
    img_writeU32LE(buf, 54)
    /* 信息头（40 字节） */
    img_writeU32LE(buf, 40)
    img_writeU32LE(buf, w)
    img_writeU32LE(buf, h)
    img_writeU16LE(buf, 1)
    img_writeU16LE(buf, 24)
    img_writeU32LE(buf, 0)
    img_writeU32LE(buf, imgSize)
    img_writeU32LE(buf, 2835)
    img_writeU32LE(buf, 2835)
    img_writeU32LE(buf, 0)
    img_writeU32LE(buf, 0)
    /* 像素：自底向上，BGR，行尾补 0 */
    var y = h - 1
    while y >= 0 {
        var x = 0
        while x < w {
            var p = img.getPixel(x, y)
            img_appendByte(buf, p & 255)
            img_appendByte(buf, (p >> 8) & 255)
            img_appendByte(buf, (p >> 16) & 255)
            x += 1
        }
        var pad = rowSize - w * 3
        var k = 0
        while k < pad {
            img_appendByte(buf, 0)
            k += 1
        }
        y -= 1
    }
    return buf.bytes()
}

export function img_decode_bmp(b: byte[]): Image {
    if b == nil || b.length < 54 {
        return new Image(0, 0)
    }
    if (b[0] & 255) != 'B' || (b[1] & 255) != 'M' {
        return new Image(0, 0)
    }
    var offset = img_readU32LE(b, 10)
    var w = img_readI32LE(b, 18)
    var hRaw = img_readI32LE(b, 22)
    var bpp = img_readU16LE(b, 28)
    var compression = img_readU32LE(b, 30)
    if w <= 0 || bpp != 24 || compression != 0 {
        return new Image(0, 0)
    }
    var topDown = false
    var h = hRaw
    if h < 0 {
        topDown = true
        h = -h
    }
    var rowSize = img_bmpRowSize(w)
    var img = new Image(w, h)
    var y = 0
    while y < h {
        var srcRow = y
        if !topDown {
            srcRow = h - 1 - y
        }
        var base = offset + srcRow * rowSize
        var x = 0
        while x < w {
            var o = base + x * 3
            if o + 2 >= b.length {
                break
            }
            var bb = b[o] & 255
            var gg = b[o + 1] & 255
            var rr = b[o + 2] & 255
            img.setPixel(x, y, img_rgb(rr, gg, bb))
            x += 1
        }
        y += 1
    }
    return img
}

/* ---------------------------------------------------------------- PNG */

function img_pngChunk(buf: Buffer, type: string, data: byte[]): void {
    img_writeU32BE(buf, data.length)
    var t = bytes.from(type)
    var crcBuf = new Buffer()
    img_appendBytes(crcBuf, t, 0, t.length)
    img_appendBytes(crcBuf, data, 0, data.length)
    img_appendBytes(buf, t, 0, t.length)
    img_appendBytes(buf, data, 0, data.length)
    img_writeU32BE(buf, crypto.crc32_bytes(crcBuf.bytes()))
}

export function img_encode_png(img: Image): byte[] {
    var w = img.w
    var h = img.h
    var buf = new Buffer()
    /* 签名 */
    img_appendByte(buf, 137)
    img_appendByte(buf, 80)
    img_appendByte(buf, 78)
    img_appendByte(buf, 71)
    img_appendByte(buf, 13)
    img_appendByte(buf, 10)
    img_appendByte(buf, 26)
    img_appendByte(buf, 10)
    /* IHDR：宽 高 位深 颜色类型(2=RGB) 压缩 过滤 隔行 */
    var ihdr = new Buffer()
    img_writeU32BE(ihdr, w)
    img_writeU32BE(ihdr, h)
    img_appendByte(ihdr, 8)
    img_appendByte(ihdr, 2)
    img_appendByte(ihdr, 0)
    img_appendByte(ihdr, 0)
    img_appendByte(ihdr, 0)
    img_pngChunk(buf, "IHDR", ihdr.bytes())
    /* IDAT：每行前缀过滤字节 0，再 zlib(存储块) */
    var raw = new Buffer()
    var y = 0
    while y < h {
        img_appendByte(raw, 0)
        var x = 0
        while x < w {
            var p = img.getPixel(x, y)
            img_appendByte(raw, (p >> 16) & 255)
            img_appendByte(raw, (p >> 8) & 255)
            img_appendByte(raw, p & 255)
            x += 1
        }
        y += 1
    }
    img_pngChunk(buf, "IDAT", compress.deflate(raw.bytes()))
    img_pngChunk(buf, "IEND", new byte[](0))
    return buf.bytes()
}

export function img_decode_png(b: byte[]): Image {
    if b == nil || b.length < 8 {
        return new Image(0, 0)
    }
    var w = 0
    var h = 0
    var colorType = 2
    var idat = new Buffer()
    var i = 8
    var done = false
    while !done && i + 8 <= b.length {
        var len = img_readU32BE(b, i)
        var typ = bytes.to_string(bytes.slice(b, i + 4, 4))
        var dataOff = i + 8
        if typ == "IHDR" {
            w = img_readU32BE(b, dataOff)
            h = img_readU32BE(b, dataOff + 4)
            colorType = b[dataOff + 9] & 255
        } else if typ == "IDAT" {
            var k = 0
            while k < len && dataOff + k < b.length {
                idat.writeUint8(b[dataOff + k] & 255)
                k += 1
            }
        } else if typ == "IEND" {
            done = true
        }
        i = dataOff + len + 4
    }
    if w <= 0 || h <= 0 {
        return new Image(0, 0)
    }
    var bytesPerPixel = 3
    if colorType == 6 {
        bytesPerPixel = 4
    } else if colorType == 0 {
        bytesPerPixel = 1
    }
    var raw = compress.inflate(idat.bytes())
    var img = new Image(w, h)
    var stride = w * bytesPerPixel + 1
    var y = 0
    while y < h {
        var rowStart = y * stride
        var filter = 0
        if rowStart < raw.length {
            filter = raw[rowStart] & 255
        }
        var x = 0
        while x < w {
            var p = rowStart + 1 + x * bytesPerPixel
            if p + bytesPerPixel <= raw.length {
                if filter == 0 {
                    if bytesPerPixel == 3 {
                        img.setPixel(x, y, img_rgb(raw[p] & 255, raw[p + 1] & 255, raw[p + 2] & 255))
                    } else if bytesPerPixel == 4 {
                        img.setPixel(x, y, img_rgb(raw[p] & 255, raw[p + 1] & 255, raw[p + 2] & 255))
                    } else {
                        var gv = raw[p] & 255
                        img.setPixel(x, y, img_rgb(gv, gv, gv))
                    }
                }
            }
            x += 1
        }
        y += 1
    }
    return img
}

/* ---------------------------------------------------------------- 图像操作 */

export function img_invert(img: Image): Image {
    var out = new Image(img.w, img.h)
    var i = 0
    while i < img.pix.length {
        out.pix[i] = 255 - (img.pix[i] & 255)
        i += 1
    }
    return out
}

export function img_grayscale(img: Image): Image {
    var out = new Image(img.w, img.h)
    var y = 0
    while y < img.h {
        var x = 0
        while x < img.w {
            var p = img.getPixel(x, y)
            var r = (p >> 16) & 255
            var g = (p >> 8) & 255
            var b = p & 255
            var v = (r * 299 + g * 587 + b * 114) / 1000
            out.setPixel(x, y, img_rgb(v, v, v))
            x += 1
        }
        y += 1
    }
    return out
}

export function img_flip_horizontal(img: Image): Image {
    var out = new Image(img.w, img.h)
    var y = 0
    while y < img.h {
        var x = 0
        while x < img.w {
            out.setPixel(x, y, img.getPixel(img.w - 1 - x, y))
            x += 1
        }
        y += 1
    }
    return out
}

export function img_flip_vertical(img: Image): Image {
    var out = new Image(img.w, img.h)
    var y = 0
    while y < img.h {
        var x = 0
        while x < img.w {
            out.setPixel(x, y, img.getPixel(x, img.h - 1 - y))
            x += 1
        }
        y += 1
    }
    return out
}

export function img_crop(img: Image, sx: int, sy: int, cw: int, ch: int): Image {
    var out = new Image(cw, ch)
    var y = 0
    while y < ch {
        var x = 0
        while x < cw {
            out.setPixel(x, y, img.getPixel(sx + x, sy + y))
            x += 1
        }
        y += 1
    }
    return out
}

/* 图像指纹（用于测试/校验）：FNV-1a over 像素 */
export function img_checksum(img: Image): int {
    return crypto.fnv1a_bytes(img.pix)
}
