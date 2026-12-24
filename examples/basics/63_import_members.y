// ============================================================================
// 63 分组导入：import "pkg" { member, member as alias }
//
// 只把用到的成员按别名引入当前文件，不引入整包前缀。
// ============================================================================

import "math" { abs }
import "strconv" { itoa as int_text, atoi }

function main() {
    print(int_text(abs(-12)))
    print(int_text(atoi("31") + 1))
}
