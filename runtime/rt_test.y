// ============================================================================
// YI 运行时（YI 语言实现）—— 断言与测试运行器
//
// panic/assert 与 --test 模式的用例登记、统计与报告。
// ============================================================================

/* ---------------------------------------------------------------- 断言 */

export function rt_panic(msg: int): void {
    rt_write_err("panic: ")
    if msg != 0 {
        rt_write_err(msg)
    }
    rt_write_err("\n")
    rt_plat_exit(2)
}

export function rt_assert(cond: int, msg: int): void {
    if cond != 0 {
        return
    }
    rt_write_err("assertion failed: ")
    if msg != 0 {
        rt_write_err(msg)
    }
    rt_write_err("\n")
    rt_plat_exit(1)
}

/* ---------------------------------------------------------------- 测试运行器 */

export function rt_test_begin(total: int): void {
    g_test_total = total
    g_test_done = 0
    rt_write_out("运行测试 ")
    rt_write_out(rt_string_from_i64(total))
    rt_write_out(" 个")
    rt_print_nl()
}

export function rt_test_step(): void {
    g_test_done += 1
    rt_write_out(".")
}

export function rt_test_end(): void {
    rt_print_nl()
    rt_write_out("通过 ")
    rt_write_out(rt_string_from_i64(g_test_done))
    rt_write_out(" 个测试")
    rt_print_nl()
}

/* ---------------------------------------------------------------- 启动 */

export function rt_set_args(argc: int, argv: int): void {
    g_argc = argc
    g_argv = argv
}

/* 入口桩调用：解析命令行并返回 {argc, argv} 指针
 * 平台差异：Windows 解析 GetCommandLineA（rt_plat_windows.y），
 *           Linux 直接使用入口桩通过 rt_set_args 传入的 argc/argv。 */

export function rt_os_argc(): int {
    return g_argc
}

export function rt_os_argv(i: int): int {
    if i < 0 || i >= g_argc {
        return ""
    }
    return rt_string_new_static(Memory.load(g_argv, i * 8))
}
