// 35 标准库 sort / crypto / compress / html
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

    // ---- html
    print("html esc " + escape("<a href=\"x\">&'"))
    print("html unesc " + unescape("&lt;b&gt; &amp; &#39;q&#39; &#x4E2D;"))
    print("html strip " + strip_tags("<p>hello <b>world</b></p>"))
    print("html collapse [" + collapse_whitespace("  a   b \n c ") + "]")
    print("html elem " + element("p", "a<b>") + " attr " + attr("title", "a\"b") +
          " link " + link("/x?a=1&b=2", "go"))
}
