// ============================================================================
// YI 标准库 —— compress/util
//
// 压缩辅助：
//   ratio_text(original, packed)   压缩率文本（如 "35.00%"）
// ============================================================================


import "fmt"
export function ratio_text(original: int, packed: int): string {
    if original <= 0 {
        return "0.00%"
    }
    return fmt.num_percent((float64)packed / (float64)original, 2)
}
