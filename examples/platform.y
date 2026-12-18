// ============================================================================
// 示例：平台后缀选择（Go 风格）
//   platform_windows.y  仅 windows 目标编译
//   platform_linux.y    仅 linux 目标编译
//   platform_darwin.y   仅 darwin 目标编译
//   platform_test.y     仅 --test 时编译
//
//   build/yi.exe examples/platform.y -o build/platform.exe
//   build/yi.exe examples/platform.y --test -o build/platform_test.exe
//   build/yi.exe --target=x64-linux --emit=check -v examples/platform.y   （查看选中的文件）
// ============================================================================

function main(): void {
    print("当前平台：" + platform_name())
    print("路径分隔符：'" + platform_sep() + "'")
    print("平台特性：" + platform_feature())
}
