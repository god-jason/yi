// ============================================================================
// 示例：_unix.y 后缀（linux 与 darwin 共用）
//   unixdemo_unix.y 只在 linux/darwin 目标参与编译；
//   windows 目标会跳过它，因此该示例仅用于跨目标前端检查：
//     build/yi.exe --target=x64-linux --emit=check -v examples/unixdemo.y
//     build/yi.exe --target=x64-windows-gnu --emit=check -v examples/unixdemo.y
// ============================================================================

function main(): void {
    print("unix 家族：" + unix_family())
    print("换行风格：" + unix_newline())
}
