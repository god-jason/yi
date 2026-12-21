// 36 标准库 image / math（浮点扩展）
function main(): void {
    // ---- image：内存位图 + 三种编码互转
    var img = new Image(4, 3)
    img.fill(img_rgb(10, 20, 30))
    img.setPixel(1, 0, img_rgb(255, 0, 0))
    img.setPixel(3, 2, img_rgb(0, 255, 128))
    print("img " + (string)img.getWidth() + "x" + (string)img.getHeight() + " px " +
          num_hex(img.getPixel(1, 0), 6) + " rgb " + (string)img.getR(3, 2) + "," +
          (string)img.getG(3, 2) + "," + (string)img.getB(3, 2))
    var ppm = img_encode_ppm(img)
    var bmp = img_encode_bmp(img)
    var png = img_encode_png(img)
    print("sizes ppm " + (string)ppm.length + " bmp " + (string)bmp.length + " png " +
          (string)png.length)
    print("ppm magic [" + to_string(slice(ppm, 0, 2)) + "]")
    var b2 = img_decode_bmp(bmp)
    var p2 = img_decode_png(png)
    var m2 = img_decode_ppm(ppm)
    print("roundtrip bmp " + (string)equals(b2.pix, img.pix) + " png " +
          (string)equals(p2.pix, img.pix) + " ppm " + (string)equals(m2.pix, img.pix))
    print("png header " + (string)p2.getWidth() + "x" + (string)p2.getHeight() + " sig " +
          num_hex(png[1], 2) + num_hex(png[2], 2) + num_hex(png[3], 2))
    print("checksum " + num_hex(img_checksum(img), 8))
    var inv = img_invert(img)
    var gray = img_grayscale(img)
    print("invert " + num_hex(inv.getPixel(0, 0), 6) + " gray " + (string)gray.getR(0, 0))
    var fh = img_flip_horizontal(img)
    var fv = img_flip_vertical(img)
    var cr = img_crop(img, 1, 0, 1, 1)
    print("flipH " + num_hex(fh.getPixel(2, 0), 6) + " flipV " + num_hex(fv.getPixel(0, 0), 6) +
          " crop " + num_hex(cr.getPixel(0, 0), 6))
    var cl = img.clone()
    cl.setPixel(0, 0, 0)
    print("clone " + num_hex(img.getPixel(0, 0), 6) + " " + num_hex(cl.getPixel(0, 0), 6))

    // ---- math：三角、反三角、对数、插值
    print("pi " + format_float(pi(), 4) + " e " + format_float(euler(), 4))
    print("sin " + format_float(sin(pi() / 2.0), 6) + " cos " +
          format_float(cos(0.0), 6) + " tan " +
          format_float(tan(pi() / 4.0), 6))
    print("atan " + format_float(atan(1.0), 6) + " atan2 " +
          format_float(atan2(-1.0, -1.0), 6))
    print("asin " + format_float(asin(0.5), 6) + " acos " +
          format_float(acos(0.5), 6))
    print("cbrt " + format_float(cbrt(27.0), 6) + " log2 " +
          format_float(log2(8.0), 6) + " powF " +
          format_float(pow_f(9.0, 0.5), 6))
    print("deg " + format_float(deg_to_rad(90.0), 6) + " rad " +
          format_float(rad_to_deg(pi() / 2.0), 6))
    print("lerp " + format_float(lerp(10.0, 20.0, 0.75), 2) + " clamp " +
          format_float(clamp(-5.0, 0.0, 3.0), 2) + " sign " +
          (string)sign(2.5) + " roundTo " + format_float(round_to(3.14159, 2), 2))
    print("pow10 " + format_float(pow10(-2), 4) + " twoPi " +
          format_float(two_pi(), 3))
}
