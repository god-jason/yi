// 34 标准库 strconv / fmt / bytes / unicode
function main(): void {
    // ---- strconv：整数解析与进制转换
    print("parseInt " + (string)parse_int("  -0x1f ", 0) + " " + (string)parse_int("1011", 2) +
          " " + (string)atoi("42abc") + " " + (string)parse_int("777", 8))
    print("itoa " + itoa(-12345) + " base2 " + itoa_base(10, 2) + " base36 " + itoa_base(35, 36))

    // ---- strconv：浮点、布尔与引号
    print("float " + format_float(3.14159, 3) + " " + format_float(-0.5, 2) +
          " sci " + format_sci(12345.0, 2) + " " + format_sci(0.00042, 1))
    print("parseFloat " + format_float(parse_float("-2.5e3"), 1) +
          " bool " + bool_text(parse_bool("YES")))
    print("isInt " + (string)is_int(" -12 ") + " " + (string)is_int("1a") +
          " isFloat " + (string)is_float("1e3") + " " + (string)is_float("abc"))
    print("quote " + quote("a\"b\\c") + " unquote " + unquote("\"hi\""))
    print("digits " + (string)int_digits(-9876) + " pow10 " + format_float(pow10(3), 1))

    // ---- fmt：宽度、进制、千分位、单位
    print("fmt int " + int_zero(-7, 5) + "|" + int_left(42, 5) + "|" + int_right(42, 5) +
          "|" + num_hex(255, 4) + " " + num_bin(10, 8))
    print("fmt float " + num_float(2.5, 2) + " sci " + num_sci(1234.5, 2) +
          " thou " + num_thousands(-1234567) + " " + num_float_thousands(1234.567, 2))
    print("fmt bytes " + num_bytes(512) + " " + num_bytes(1536) + " " + num_bytes(1048576) +
          " " + num_bytes(1073741824))
    print("fmt pct " + num_percent(0.256, 1) + " dur " + duration_text(3723) + " " +
          duration_text(65) + " " + duration_text(9))
    print("fmt align [" + center("ab", 6) + "][" + right_align("x", 4) + "][" +
          left_align("x", 4) + "]")
    print("fmt row [" + row2("name", "42", 12) + "]")
    print("sprintf d/s/f " + sprintf("%d|%s|%.2f", 42, "ok", 3.14159))
    print("sprintf pad " + sprintf("[%5d][%-5s][%05d][%x][%o][%b]", 42, "ab", 42, 255, 8, 5))
    print("sprintf pct " + sprintf("%d%% %q", 99, "a\\\"b"))
    printf("printf %s %d %c\n", "ok", 7, "@")

    // ---- bytes：查找、比较、编解码
    var b = from_string("banana")
    print("bytes len " + (string)b.length + " hex " + to_hex(slice(b, 0, 3)) +
          " fromHex " + to_string(from_hex("68656c6c6f")))
    print("bytes idx " + (string)index_of(b, from_string("na")) + " last " +
          (string)last_index_of(b, from_string("na")) + " cnt " +
          (string)count(b, from_string("a")))
    print("bytes cmp " + (string)compare(from_string("abc"), from_string("abd")) +
          " eq " + (string)equals(b, copy(b)) + " starts " +
          (string)starts_with(b, from_string("ban")))
    var rv = copy(b)
    reverse(rv)
    print("bytes rev " + to_string(rv) + " rep " +
          to_string(repeat(from_string("ab"), 3)) + " concat " +
          to_string(concat(from_string("x"), from_string("y"))))
    var dst = new byte[](5)
    fill(dst, 65)
    var wrote = copy_into(dst, 1, from_string("hi"))
    print("bytes fill " + to_string(dst) + " wrote " + (string)wrote)

    // ---- unicode：分类、大小写、UTF-8
    print("uni class " + (string)uni_is_letter(65) + " " + (string)uni_is_digit(48) + " " +
          (string)uni_is_space(32) + " " + (string)uni_is_punct(33) + " upper " +
          (string)uni_to_upper(97) + " lower " + (string)uni_to_lower(65))
    var u = uni_utf8_encode(0x4E2D) + uni_utf8_encode(0x6587)
    print("utf8 bytes " + to_hex(of_string(u)) + " count " +
          (string)uni_utf8_count(u) + " cps " + arr_join_ints(uni_utf8_decode_str(u), ","))
    print("rune " + uni_rune_name(0x4E2D) + " len " + (string)uni_rune_len(0x4E2D) +
          " upperStr " + uni_upper_str("aBc") + " lowerStr " + uni_lower_str("AbC"))
}
