// 35 标准库 排序（core）/ crypto / compress / encoding.xml / html


import "encoding"
import "core"
import "bytes"
import "crypto"
import "compress"
import "html"
import "strconv"
import "fmt"

function main(): void {
    // ---- sort
    var xs: Vector<int> = [5, 3, 9, 1, 7]
    print("sort " + core.arr_join_ints(core.arr_sort(xs), ",") + " desc " + core.arr_join_ints(core.arr_sort_desc(xs), ","))
    core.arr_sort_in_place(xs)
    print("inplace " + core.arr_join_ints(xs, ",") + " sorted " + (string)core.arr_is_sorted(xs) +
          " find9 " + (string)core.arr_binary_search(xs, 9) + " lb4 " +
          (string)core.arr_lower_bound(xs, 4))
    var fl: Vector<float> = [2.5, -1.25, 3.0]
    var fls = core.arr_sort_floats(fl)
    core.arr_sort_floats_in_place(fls)
    var fmin = fls[0]
    var fmax = fls[2]
    print("floats " + strconv.format_float(fmin, 2) + ".." + strconv.format_float(fmax, 2))
    var ss: Vector<string> = ["pear", "apple", "fig"]
    print("strs " + core.str_join(core.arr_sort_strings(ss), ",") + " desc " +
          core.str_join(core.arr_sort_strings_desc(ss), ",") + " find " +
          (string)core.arr_binary_search_str(core.arr_sort_strings(ss), "fig"))
    var bys: Vector<int> = [3, 1, 2]
    core.arr_sort_by(bys, function(a: int, b: int): bool { return a > b })
    print("byDesc " + core.arr_join_ints(bys, ","))

    // ---- crypto
    print("crypto.sha256 " + crypto.sha256("abc"))
    print("sha256empty " + crypto.sha256(""))
    print("sha256long " + crypto.sha256("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
    print("hmac " + crypto.hmac_sha256("key", "The quick brown fox jumps over the lazy dog"))
    print("crypto.md5 " + crypto.md5("abc") + " empty " + crypto.md5(""))
    print("base64 " + crypto.base64_encode("YI") + " hex " + crypto.hex_encode("AB"))
    print("crypto.crc32 " + (string)crypto.crc32("123456789") + " adler " +
          (string)crypto.adler32("Wikipedia") + " fnv " + fmt.num_hex(crypto.fnv1a("abc"), 8))
    var x1 = bytes.from_string("hello")
    var x2 = bytes.from_string("world")
    print("xor " + bytes.to_hex(crypto.xor_bytes(x1, x2)) + " equal " +
          (string)crypto.equal_bytes(x1, bytes.copy(x1)))

    // ---- compress
    var data = bytes.from_string("aaaabbbcccccd")
    var rle = compress.rle_encode(data)
    print("rle " + (string)rle.length + " rt " + bytes.to_string(compress.rle_decode(rle)))
    var z = compress.deflate(bytes.from_string("hello zlib"))
    print("zlib " + (string)z.length + " is " + (string)compress.is_zlib(z) + " rt " +
          bytes.to_string(compress.inflate(z)) + " ratio " + compress.ratio_text(20, 7))

    var zw = new ZipWriter()
    zw.add("a.txt", bytes.from_string("hello"))
    zw.add("b.txt", bytes.from_string("world"))
    var zb = zw.bytes()
    print("zip " + core.str_join(compress.zip_entries(zb), ",") + " read " +
          bytes.to_string(compress.zip_read(zb, "b.txt")) + " has " + (string)compress.zip_has(zb, "a.txt"))
    var gz = compress.gzip_encode(bytes.from_string("gzip body"))
    print("gzip " + (string)compress.is_gzip(gz) + " rt " + bytes.to_string(compress.gzip_decode(gz)) + " size " +
          (string)compress.gzip_size(gz))
    var tw = new TarWriter()
    tw.add("x/y.txt", bytes.from_string("tar body"))
    var tb = tw.bytes()
    print("tar " + core.str_join(compress.tar_entries(tb), ",") + " rt " +
          bytes.to_string(compress.tar_read(tb, "x/y.txt")))

    // ---- xml
    var doc = encoding.xml_document("user", [encoding.xml_element("name", "A&B"), encoding.xml_tag("tag", [encoding.xml_attr("id", "7")], [])])
    print("xml esc " + encoding.xml_escape("<a&b>"))
    print("xml get " + encoding.xml_get(doc, "name") + " has " + (string)encoding.xml_has(doc, "tag"))
    print("xml text " + encoding.xml_text("<p>a &amp; b</p>"))

    // ---- html
    print("html esc " + html.escape("<a href=\"x\">&'"))
    print("html unesc " + html.unescape("&lt;b&gt; &amp; &#39;q&#39; &#x4E2D;"))
    print("html strip " + html.strip_tags("<p>hello <b>world</b></p>"))
    print("html collapse [" + html.collapse_whitespace("  a   b \n c ") + "]")
    print("html elem " + html.element("p", "a<b>") + " html.attr " + html.attr("title", "a\"b") +
          " html.link " + html.link("/x?a=1&b=2", "go"))
}
