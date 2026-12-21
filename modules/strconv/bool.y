// ============================================================================
// YI 标准库 —— strconv/bool
//
// 布尔文本（纯 YI 实现）：
//   parse_bool(s)   "true/1/yes/on/y" → true（其它 false）
//   bool_text(b)    true/false
//   is_bool(s)      是否布尔字面量
// ============================================================================

export function parse_bool(s: string): bool {
    var t = s.trim().toLowerCase()
    if t == "true" || t == "1" || t == "yes" || t == "on" || t == "y" {
        return true
    }
    return false
}

export function bool_text(b: bool): string {
    if b {
        return "true"
    }
    return "false"
}

/* 文本判定：可选符号 + 十进制数字 */
export function is_bool(s: string): bool {
    var t = s.trim().toLowerCase()
    return t == "true" || t == "false" || t == "1" || t == "0"
}

/* 生成带引号、带转义的文本（"a\nb" 之类） */
