// 20 标准库 string_ext：补充字符串工具


import "core"

function main(): void {
    print("repeat: " + core.str_repeat("ab", 3))
    print("padLeft: " + core.str_pad_left("7", 4, "0"))
    print("padRight: " + core.str_pad_right("7", 4, "-"))
    print("padCenter: " + core.str_pad_center("中", 7, "*"))
    print("trimLeft: [" + core.str_trim_left("   x") + "]")
    print("trimRight: [" + core.str_trim_right("x   ") + "]")
    print("capitalize: " + core.str_capitalize("hello"))
    print("upper/lower: " + core.str_upper("YI") + "/" + core.str_lower("YI"))
    print("count: " + (string)core.str_count("banana", "na"))
    print("countWords: " + (string)core.str_count_words("a bb  ccc"))
    print("reverse: " + core.str_reverse("abc"))
    print("slice: " + core.str_slice("abcdef", 2, 3))
    print("charAt: " + core.str_char_at("xyz", 1))
    print("hex: " + core.str_hex(48879, 4))
    print("hexToInt: " + (string)core.str_hex_to_int("0xbeef"))
    print("isDigit: " + (string)core.str_is_digit("12345") + " " + (string)core.str_is_digit("12a"))
    print("isAlpha: " + (string)core.str_is_alpha("abcXYZ") + " " + (string)core.str_is_alpha("ab1"))
    print("isUpper: " + (string)core.str_is_upper("ABC") + " isLower: " + (string)core.str_is_lower("abc"))
    print("equalsIgnoreCase: " + (string)core.str_equals_ignore_case("Yi", "yI"))
    print("stripZeros: " + core.str_strip_leading_zeros("00042"))
    print("splitTo: " + (string)core.str_split_to("a-b-c", "-").length)
    print("join: " + core.str_join(["a", "b", "c"], "+"))
    print("indexOf: " + (string)core.str_index_of("hello", "ll"))
    print("contains: " + (string)core.str_contains("hello", "ell"))
    print("startsWith/endsWith: " + (string)core.str_starts_with("hello", "he") + "/" +
          (string)core.str_ends_with("hello", "lo"))
    print("replace: " + core.str_replace("a-b-c", "-", ""))
    print("toInt: " + (string)core.str_to_int("1024") + " toFloat: " + (string)core.str_to_float("2.5"))
}
