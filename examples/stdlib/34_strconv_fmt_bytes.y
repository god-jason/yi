// 34 标准库 strconv / fmt / bytes / unicode


import "bytes"
import "strconv"
import "math"
import "unicode"
import "core"
import "fmt"

function main(): void {
    // ---- strconv：整数解析与进制转换
    print("parseInt " + (string)strconv.parse_int("  -0x1f ", 0) + " " + (string)strconv.parse_int("1011", 2) +
          " " + (string)strconv.atoi("42abc") + " " + (string)strconv.parse_int("777", 8))
    print("strconv.itoa " + strconv.itoa(-12345) + " base2 " + strconv.itoa_base(10, 2) + " base36 " + strconv.itoa_base(35, 36))

    // ---- strconv：浮点、布尔与引号
    print("float " + strconv.format_float(3.14159, 3) + " " + strconv.format_float(-0.5, 2) +
          " sci " + strconv.format_sci(12345.0, 2) + " " + strconv.format_sci(0.00042, 1))
    print("parseFloat " + strconv.format_float(strconv.parse_float("-2.5e3"), 1) +
          " bool " + strconv.bool_text(strconv.parse_bool("YES")))
    print("isInt " + (string)strconv.is_int(" -12 ") + " " + (string)strconv.is_int("1a") +
          " isFloat " + (string)strconv.is_float("1e3") + " " + (string)strconv.is_float("abc"))
    print("strconv.quote " + strconv.quote("a\"b\\c") + " strconv.unquote " + strconv.unquote("\"hi\""))
    print("digits " + (string)strconv.int_digits(-9876) + " math.pow10 " + strconv.format_float(math.pow10(3), 1))

    // ---- fmt：宽度、进制、千分位、单位
    print("fmt int " + fmt.int_zero(-7, 5) + "|" + fmt.int_left(42, 5) + "|" + fmt.int_right(42, 5) +
          "|" + fmt.num_hex(255, 4) + " " + fmt.num_bin(10, 8))
    print("fmt float " + fmt.num_float(2.5, 2) + " sci " + fmt.num_sci(1234.5, 2) +
          " thou " + fmt.num_thousands(-1234567) + " " + fmt.num_float_thousands(1234.567, 2))
    print("fmt bytes " + fmt.num_bytes(512) + " " + fmt.num_bytes(1536) + " " + fmt.num_bytes(1048576) +
          " " + fmt.num_bytes(1073741824))
    print("fmt pct " + fmt.num_percent(0.256, 1) + " dur " + fmt.duration_text(3723) + " " +
          fmt.duration_text(65) + " " + fmt.duration_text(9))
    print("fmt align [" + fmt.center("ab", 6) + "][" + fmt.right_align("x", 4) + "][" +
          fmt.left_align("x", 4) + "]")
    print("fmt row [" + fmt.row2("name", "42", 12) + "]")
    print("fmt.sprintf d/s/f " + fmt.sprintf("%d|%s|%.2f", 42, "ok", 3.14159))
    print("fmt.sprintf pad " + fmt.sprintf("[%5d][%-5s][%05d][%x][%o][%b]", 42, "ab", 42, 255, 8, 5))
    print("fmt.sprintf pct " + fmt.sprintf("%d%% %q", 99, "a\\\"b"))
    fmt.printf("fmt.printf %s %d %c\n", "ok", 7, "@")

    // ---- bytes：查找、比较、编解码
    var b = bytes.from_string("banana")
    print("bytes len " + (string)b.length + " hex " + bytes.to_hex(bytes.slice(b, 0, 3)) +
          " fromHex " + bytes.to_string(bytes.from_hex("68656c6c6f")))
    print("bytes idx " + (string)bytes.index_of(b, bytes.from_string("na")) + " last " +
          (string)bytes.last_index_of(b, bytes.from_string("na")) + " cnt " +
          (string)bytes.count(b, bytes.from_string("a")))
    print("bytes cmp " + (string)bytes.compare(bytes.from_string("abc"), bytes.from_string("abd")) +
          " eq " + (string)bytes.equals(b, bytes.copy(b)) + " starts " +
          (string)bytes.starts_with(b, bytes.from_string("ban")))
    var rv = bytes.copy(b)
    bytes.reverse(rv)
    print("bytes rev " + bytes.to_string(rv) + " rep " +
          bytes.to_string(bytes.repeat(bytes.from_string("ab"), 3)) + " bytes.concat " +
          bytes.to_string(bytes.concat(bytes.from_string("x"), bytes.from_string("y"))))
    var dst = new byte[](5)
    bytes.fill(dst, 65)
    var wrote = bytes.copy_into(dst, 1, bytes.from_string("hi"))
    print("bytes bytes.fill " + bytes.to_string(dst) + " wrote " + (string)wrote)

    // ---- unicode：分类、大小写、UTF-8
    print("uni class " + (string)unicode.uni_is_letter(65) + " " + (string)unicode.uni_is_digit(48) + " " +
          (string)unicode.uni_is_space(32) + " " + (string)unicode.uni_is_punct(33) + " upper " +
          (string)unicode.uni_to_upper(97) + " lower " + (string)unicode.uni_to_lower(65))
    var u = unicode.uni_utf8_encode(0x4E2D) + unicode.uni_utf8_encode(0x6587)
    print("utf8 bytes " + bytes.to_hex(bytes.from(u)) + " bytes.count " +
          (string)unicode.uni_utf8_count(u) + " cps " + core.arr_join_ints(unicode.uni_utf8_decode_str(u), ","))
    print("rune " + unicode.uni_rune_name(0x4E2D) + " len " + (string)unicode.uni_rune_len(0x4E2D) +
          " upperStr " + unicode.uni_upper_str("aBc") + " lowerStr " + unicode.uni_lower_str("AbC"))
}
