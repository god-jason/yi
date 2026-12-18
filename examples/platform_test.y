// 仅 --test 时参与编译：test 块由测试运行器依次执行
test "平台名非空" {
    assert(platform_name().length > 0, "平台名为空")
}

test "分隔符唯一" {
    assert(platform_sep().length == 1, "分隔符长度应为 1")
}

test "特性描述非空" {
    assert(platform_feature().length > 0, "特性描述为空")
}
