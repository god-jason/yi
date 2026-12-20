// 34 标准库 strconv / fmt / bytes / unicode
function main(): void {
    // ---- strconv：整数解析与进制转换
    print("parseInt " + (string)sc_parseInt("  -0x1f ", 0) + " " + (string)sc_parseInt("1011", 2) +
          " " + (string)sc_atoi("42abc") + " " + (string)sc_parseInt("777", 8))
    print("itoa " + sc_itoa(-12345) + " base2 " + sc_itoaBase(10, 2) + " base36 " + sc_itoaBase(35, 36))

    // ---- strconv：浮点、布尔与引号
    print("float " + sc_formatFloat(3.14159, 3) + " " + sc_formatFloat(-0.5, 2) +
          " sci " + sc_formatSci(12345.0, 2) + " " + sc_formatSci(0.00042, 1))
    print("parseFloat " + sc_formatFloat(sc_parseFloat("-2.5e3"), 1) +
          " bool " + sc_boolText(sc_parseBool("YES")))
    print("isInt " + (string)sc_isInt(" -12 ") + " " + (string)sc_isInt("1a") +
          " isFloat " + (string)sc_isFloat("1e3") + " " + (string)sc_isFloat("abc"))
    print("quote " + sc_quote("a\"b\\c") + " unquote " + sc_unquote("\"hi\""))
    print("digits " + (string)sc_intDigits(-9876) + " pow10 " + sc_formatFloat(sc_pow10(3), 1))

    // ---- fmt：宽度、进制、千分位、单位
    print("fmt int " + fmt_intZero(-7, 5) + "|" + fmt_intLeft(42, 5) + "|" + fmt_intRight(42, 5) +
          "|" + fmt_hex(255, 4) + " " + fmt_bin(10, 8))
    print("fmt float " + fmt_float(2.5, 2) + " sci " + fmt_sci(1234.5, 2) +
          " thou " + fmt_thousands(-1234567) + " " + fmt_floatThousands(1234.567, 2))
    print("fmt bytes " + fmt_bytes(512) + " " + fmt_bytes(1536) + " " + fmt_bytes(1048576) +
          " " + fmt_bytes(1073741824))
    print("fmt pct " + fmt_percent(0.256, 1) + " dur " + fmt_duration(3723) + " " +
          fmt_duration(65) + " " + fmt_duration(9))
    print("fmt align [" + fmt_center("ab", 6) + "][" + fmt_rightAlign("x", 4) + "][" +
          fmt_leftAlign("x", 4) + "]")
    print("fmt row [" + fmt_row2("name", "42", 12) + "]")

    // ---- bytes：查找、比较、编解码
    var b = bytes_fromString("banana")
    print("bytes len " + (string)b.length + " hex " + bytes_toHex(bytes_slice(b, 0, 3)) +
          " fromHex " + bytes_toString(bytes_fromHex("68656c6c6f")))
    print("bytes idx " + (string)bytes_indexOf(b, bytes_fromString("na")) + " last " +
          (string)bytes_lastIndexOf(b, bytes_fromString("na")) + " cnt " +
          (string)bytes_count(b, bytes_fromString("a")))
    print("bytes cmp " + (string)bytes_compare(bytes_fromString("abc"), bytes_fromString("abd")) +
          " eq " + (string)bytes_equals(b, bytes_copy(b)) + " starts " +
          (string)bytes_startsWith(b, bytes_fromString("ban")))
    var rv = bytes_copy(b)
    bytes_reverse(rv)
    print("bytes rev " + bytes_toString(rv) + " rep " +
          bytes_toString(bytes_repeat(bytes_fromString("ab"), 3)) + " concat " +
          bytes_toString(bytes_concat(bytes_fromString("x"), bytes_fromString("y"))))
    var dst = new byte[](5)
    bytes_fill(dst, 65)
    var wrote = bytes_copyInto(dst, 1, bytes_fromString("hi"))
    print("bytes fill " + bytes_toString(dst) + " wrote " + (string)wrote)

    // ---- unicode：分类、大小写、UTF-8
    print("uni class " + (string)uni_isLetter(65) + " " + (string)uni_isDigit(48) + " " +
          (string)uni_isSpace(32) + " " + (string)uni_isPunct(33) + " upper " +
          (string)uni_toUpper(97) + " lower " + (string)uni_toLower(65))
    var u = uni_utf8Encode(0x4E2D) + uni_utf8Encode(0x6587)
    print("utf8 bytes " + bytes_toHex(bytes_ofString(u)) + " count " +
          (string)uni_utf8Count(u) + " cps " + arr_joinInts(uni_utf8DecodeStr(u), ","))
    print("rune " + uni_runeName(0x4E2D) + " len " + (string)uni_runeLen(0x4E2D) +
          " upperStr " + uni_upperStr("aBc") + " lowerStr " + uni_lowerStr("AbC"))
}
