// 35 标准库 排序（core）/ crypto / compress / encoding.xml / html
function main(): void {
    // ---- sort
    var xs: Vector<int> = [5, 3, 9, 1, 7]
    print("sort " + arr_join_ints(arr_sort(xs), ",") + " desc " + arr_join_ints(arr_sort_desc(xs), ","))
    arr_sort_in_place(xs)
    print("inplace " + arr_join_ints(xs, ",") + " sorted " + (string)arr_is_sorted(xs) +
          " find9 " + (string)arr_binary_search(xs, 9) + " lb4 " +
          (string)arr_lower_bound(xs, 4))
    var fl: Vector<float> = [2.5, -1.25, 3.0]
    var fls = arr_sort_floats(fl)
    arr_sort_floats_in_place(fls)
    var fmin = fls[0]
    var fmax = fls[2]
    print("floats " + format_float(fmin, 2) + ".." + format_float(fmax, 2))
    var ss: Vector<string> = ["pear", "apple", "fig"]
    print("strs " + str_join(arr_sort_strings(ss), ",") + " desc " +
          str_join(arr_sort_strings_desc(ss), ",") + " find " +
          (string)arr_binary_search_str(arr_sort_strings(ss), "fig"))
    var bys: Vector<int> = [3, 1, 2]
    arr_sort_by(bys, function(a: int, b: int): bool { return a > b })
    print("byDesc " + arr_join_ints(bys, ","))

    // ---- crypto
    print("sha256 " + sha256("abc"))
    print("sha256empty " + sha256(""))
    print("sha256long " + sha256("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
    print("hmac " + hmac_sha256("key", "The quick brown fox jumps over the lazy dog"))
    print("md5 " + md5("abc") + " empty " + md5(""))
    print("base64 " + base64_encode("YI") + " hex " + hex_encode("AB"))
    print("crc32 " + (string)crc32("123456789") + " adler " +
          (string)adler32("Wikipedia") + " fnv " + num_hex(fnv1a("abc"), 8))
    var x1 = from_string("hello")
    var x2 = from_string("world")
    print("xor " + to_hex(xor_bytes(x1, x2)) + " equal " +
          (string)equal_bytes(x1, copy(x1)))

    // ---- compress
    var data = from_string("aaaabbbcccccd")
    var rle = rle_encode(data)
    print("rle " + (string)rle.length + " rt " + to_string(rle_decode(rle)))
    var z = deflate(from_string("hello zlib"))
    print("zlib " + (string)z.length + " is " + (string)is_zlib(z) + " rt " +
          to_string(inflate(z)) + " ratio " + ratio_text(20, 7))

    var zw = new ZipWriter()
    zw.add("a.txt", from_string("hello"))
    zw.add("b.txt", from_string("world"))
    var zb = zw.bytes()
    print("zip " + str_join(zip_entries(zb), ",") + " read " +
          to_string(zip_read(zb, "b.txt")) + " has " + (string)zip_has(zb, "a.txt"))
    var gz = gzip_encode(from_string("gzip body"))
    print("gzip " + (string)is_gzip(gz) + " rt " + to_string(gzip_decode(gz)) + " size " +
          (string)gzip_size(gz))
    var tw = new TarWriter()
    tw.add("x/y.txt", from_string("tar body"))
    var tb = tw.bytes()
    print("tar " + str_join(tar_entries(tb), ",") + " rt " +
          to_string(tar_read(tb, "x/y.txt")))

    // ---- xml
    var doc = xml_document("user", [xml_element("name", "A&B"), xml_tag("tag", [xml_attr("id", "7")], [])])
    print("xml esc " + xml_escape("<a&b>"))
    print("xml get " + xml_get(doc, "name") + " has " + (string)xml_has(doc, "tag"))
    print("xml text " + xml_text("<p>a &amp; b</p>"))

    // ---- html
    print("html esc " + escape("<a href=\"x\">&'"))
    print("html unesc " + unescape("&lt;b&gt; &amp; &#39;q&#39; &#x4E2D;"))
    print("html strip " + strip_tags("<p>hello <b>world</b></p>"))
    print("html collapse [" + collapse_whitespace("  a   b \n c ") + "]")
    print("html elem " + element("p", "a<b>") + " attr " + attr("title", "a\"b") +
          " link " + link("/x?a=1&b=2", "go"))
}
