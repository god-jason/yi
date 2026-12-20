// 35 标准库 sort / crypto / compress / html
function main(): void {
    // ---- sort
    var xs: Vector<int> = [5, 3, 9, 1, 7]
    print("sort " + arr_joinInts(sort_ints(xs), ",") + " desc " + arr_joinInts(sort_intsDesc(xs), ","))
    sort_intsInPlace(xs)
    print("inplace " + arr_joinInts(xs, ",") + " sorted " + (string)sort_isSortedInts(xs) +
          " find9 " + (string)sort_binarySearchInts(xs, 9) + " lb4 " +
          (string)sort_lowerBoundInts(xs, 4))
    var fl: Vector<float> = [2.5, -1.25, 3.0]
    var fls = sort_floats(fl)
    sort_floatsInPlace(fls)
    var fmin = fls[0]
    var fmax = fls[2]
    print("floats " + sc_formatFloat(fmin, 2) + ".." + sc_formatFloat(fmax, 2))
    var ss: Vector<string> = ["pear", "apple", "fig"]
    print("strs " + str_join(sort_strings(ss), ",") + " desc " +
          str_join(sort_stringsDesc(ss), ",") + " find " +
          (string)sort_binarySearchStrings(sort_strings(ss), "fig"))
    var bys: Vector<int> = [3, 1, 2]
    sort_intsBy(bys, function(a: int, b: int): bool { return a > b })
    print("byDesc " + arr_joinInts(bys, ","))

    // ---- crypto
    print("sha256 " + crypto_sha256("abc"))
    print("sha256empty " + crypto_sha256(""))
    print("sha256long " + crypto_sha256("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
    print("hmac " + crypto_hmacSha256("key", "The quick brown fox jumps over the lazy dog"))
    print("crc32 " + (string)crypto_crc32("123456789") + " adler " +
          (string)crypto_adler32("Wikipedia") + " fnv " + fmt_hex(crypto_fnv1a("abc"), 8))
    var x1 = bytes_fromString("hello")
    var x2 = bytes_fromString("world")
    print("xor " + bytes_toHex(crypto_xorBytes(x1, x2)) + " equal " +
          (string)crypto_equalBytes(x1, bytes_copy(x1)))

    // ---- compress
    var data = bytes_fromString("aaaabbbcccccd")
    var rle = comp_rleEncode(data)
    print("rle " + (string)rle.length + " rt " + bytes_toString(comp_rleDecode(rle)))
    var z = comp_deflateStore(bytes_fromString("hello zlib"))
    print("zlib " + (string)z.length + " is " + (string)comp_isZlib(z) + " rt " +
          bytes_toString(comp_zlibDecode(z)) + " ratio " + comp_ratioText(20, 7))

    // ---- html
    print("html esc " + html_escape("<a href=\"x\">&'"))
    print("html unesc " + html_unescape("&lt;b&gt; &amp; &#39;q&#39; &#x4E2D;"))
    print("html strip " + html_stripTags("<p>hello <b>world</b></p>"))
    print("html collapse [" + html_collapseWhitespace("  a   b \n c ") + "]")
    print("html elem " + html_element("p", "a<b>") + " attr " + html_attr("title", "a\"b") +
          " link " + html_link("/x?a=1&b=2", "go"))
}
