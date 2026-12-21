// 36 标准库 image / math（浮点扩展）


import "math"
import "image"
import "bytes"
import "strconv"
import "fmt"

function main(): void {
    // ---- image：内存位图 + 三种编码互转
    var img = new Image(4, 3)
    img.fill(image.img_rgb(10, 20, 30))
    img.setPixel(1, 0, image.img_rgb(255, 0, 0))
    img.setPixel(3, 2, image.img_rgb(0, 255, 128))
    print("img " + (string)img.getWidth() + "x" + (string)img.getHeight() + " px " +
          fmt.num_hex(img.getPixel(1, 0), 6) + " rgb " + (string)img.getR(3, 2) + "," +
          (string)img.getG(3, 2) + "," + (string)img.getB(3, 2))
    var ppm = image.img_encode_ppm(img)
    var bmp = image.img_encode_bmp(img)
    var png = image.img_encode_png(img)
    print("sizes ppm " + (string)ppm.length + " bmp " + (string)bmp.length + " png " +
          (string)png.length)
    print("ppm magic [" + bytes.to_string(bytes.slice(ppm, 0, 2)) + "]")
    var b2 = image.img_decode_bmp(bmp)
    var p2 = image.img_decode_png(png)
    var m2 = image.img_decode_ppm(ppm)
    print("roundtrip bmp " + (string)bytes.equals(b2.pix, img.pix) + " png " +
          (string)bytes.equals(p2.pix, img.pix) + " ppm " + (string)bytes.equals(m2.pix, img.pix))
    print("png header " + (string)p2.getWidth() + "x" + (string)p2.getHeight() + " sig " +
          fmt.num_hex(png[1], 2) + fmt.num_hex(png[2], 2) + fmt.num_hex(png[3], 2))
    print("checksum " + fmt.num_hex(image.img_checksum(img), 8))
    var inv = image.img_invert(img)
    var gray = image.img_grayscale(img)
    print("invert " + fmt.num_hex(inv.getPixel(0, 0), 6) + " gray " + (string)gray.getR(0, 0))
    var fh = image.img_flip_horizontal(img)
    var fv = image.img_flip_vertical(img)
    var cr = image.img_crop(img, 1, 0, 1, 1)
    print("flipH " + fmt.num_hex(fh.getPixel(2, 0), 6) + " flipV " + fmt.num_hex(fv.getPixel(0, 0), 6) +
          " crop " + fmt.num_hex(cr.getPixel(0, 0), 6))
    var cl = img.clone()
    cl.setPixel(0, 0, 0)
    print("clone " + fmt.num_hex(img.getPixel(0, 0), 6) + " " + fmt.num_hex(cl.getPixel(0, 0), 6))

    // ---- math：三角、反三角、对数、插值
    print("math.pi " + strconv.format_float(math.pi(), 4) + " e " + strconv.format_float(math.euler(), 4))
    print("math.sin " + strconv.format_float(math.sin(math.pi() / 2.0), 6) + " math.cos " +
          strconv.format_float(math.cos(0.0), 6) + " math.tan " +
          strconv.format_float(math.tan(math.pi() / 4.0), 6))
    print("math.atan " + strconv.format_float(math.atan(1.0), 6) + " math.atan2 " +
          strconv.format_float(math.atan2(-1.0, -1.0), 6))
    print("math.asin " + strconv.format_float(math.asin(0.5), 6) + " math.acos " +
          strconv.format_float(math.acos(0.5), 6))
    print("math.cbrt " + strconv.format_float(math.cbrt(27.0), 6) + " math.log2 " +
          strconv.format_float(math.log2(8.0), 6) + " powF " +
          strconv.format_float(math.pow_f(9.0, 0.5), 6))
    print("deg " + strconv.format_float(math.deg_to_rad(90.0), 6) + " rad " +
          strconv.format_float(math.rad_to_deg(math.pi() / 2.0), 6))
    print("math.lerp " + strconv.format_float(math.lerp(10.0, 20.0, 0.75), 2) + " math.clamp " +
          strconv.format_float(math.clamp(-5.0, 0.0, 3.0), 2) + " math.sign " +
          (string)math.sign(2.5) + " roundTo " + strconv.format_float(math.round_to(3.14159, 2), 2))
    print("math.pow10 " + strconv.format_float(math.pow10(-2), 4) + " twoPi " +
          strconv.format_float(math.two_pi(), 3))
}
