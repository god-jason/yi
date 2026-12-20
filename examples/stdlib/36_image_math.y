// 36 标准库 image / math（浮点扩展）
function main(): void {
    // ---- image：内存位图 + 三种编码互转
    var img = new Image(4, 3)
    img.fill(img_rgb(10, 20, 30))
    img.setPixel(1, 0, img_rgb(255, 0, 0))
    img.setPixel(3, 2, img_rgb(0, 255, 128))
    print("img " + (string)img.getWidth() + "x" + (string)img.getHeight() + " px " +
          fmt_hex(img.getPixel(1, 0), 6) + " rgb " + (string)img.getR(3, 2) + "," +
          (string)img.getG(3, 2) + "," + (string)img.getB(3, 2))
    var ppm = img_encodePPM(img)
    var bmp = img_encodeBMP(img)
    var png = img_encodePNG(img)
    print("sizes ppm " + (string)ppm.length + " bmp " + (string)bmp.length + " png " +
          (string)png.length)
    print("ppm magic [" + bytes_toString(bytes_slice(ppm, 0, 2)) + "]")
    var b2 = img_decodeBMP(bmp)
    var p2 = img_decodePNG(png)
    var m2 = img_decodePPM(ppm)
    print("roundtrip bmp " + (string)bytes_equals(b2.pix, img.pix) + " png " +
          (string)bytes_equals(p2.pix, img.pix) + " ppm " + (string)bytes_equals(m2.pix, img.pix))
    print("png header " + (string)p2.getWidth() + "x" + (string)p2.getHeight() + " sig " +
          fmt_hex(png[1], 2) + fmt_hex(png[2], 2) + fmt_hex(png[3], 2))
    print("checksum " + fmt_hex(img_checksum(img), 8))
    var inv = img_invert(img)
    var gray = img_grayscale(img)
    print("invert " + fmt_hex(inv.getPixel(0, 0), 6) + " gray " + (string)gray.getR(0, 0))
    var fh = img_flipHorizontal(img)
    var fv = img_flipVertical(img)
    var cr = img_crop(img, 1, 0, 1, 1)
    print("flipH " + fmt_hex(fh.getPixel(2, 0), 6) + " flipV " + fmt_hex(fv.getPixel(0, 0), 6) +
          " crop " + fmt_hex(cr.getPixel(0, 0), 6))
    var cl = img.clone()
    cl.setPixel(0, 0, 0)
    print("clone " + fmt_hex(img.getPixel(0, 0), 6) + " " + fmt_hex(cl.getPixel(0, 0), 6))

    // ---- math：三角、反三角、对数、插值
    print("pi " + sc_formatFloat(math_pi(), 4) + " e " + sc_formatFloat(math_e(), 4))
    print("sin " + sc_formatFloat(math_sin(math_pi() / 2.0), 6) + " cos " +
          sc_formatFloat(math_cos(0.0), 6) + " tan " +
          sc_formatFloat(math_tan(math_pi() / 4.0), 6))
    print("atan " + sc_formatFloat(math_atan(1.0), 6) + " atan2 " +
          sc_formatFloat(math_atan2(-1.0, -1.0), 6))
    print("asin " + sc_formatFloat(math_asin(0.5), 6) + " acos " +
          sc_formatFloat(math_acos(0.5), 6))
    print("cbrt " + sc_formatFloat(math_cbrt(27.0), 6) + " log2 " +
          sc_formatFloat(math_log2(8.0), 6) + " powF " +
          sc_formatFloat(math_powF(9.0, 0.5), 6))
    print("deg " + sc_formatFloat(math_degToRad(90.0), 6) + " rad " +
          sc_formatFloat(math_radToDeg(math_pi() / 2.0), 6))
    print("lerp " + sc_formatFloat(math_lerp(10.0, 20.0, 0.75), 2) + " clamp " +
          sc_formatFloat(math_clampF(-5.0, 0.0, 3.0), 2) + " sign " +
          (string)math_sign(2.5) + " roundTo " + sc_formatFloat(math_roundTo(3.14159, 2), 2))
    print("pow10 " + sc_formatFloat(math_pow10(-2), 4) + " twoPi " +
          sc_formatFloat(math_twoPi(), 3))
}
