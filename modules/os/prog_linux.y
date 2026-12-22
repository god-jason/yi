// ============================================================================
// YI 标准库 —— os/prog（Linux / 裸机共用）
//
// 入口桩先调用 rt_set_args(argc, argv)，plat_args() 把它们包成 {argc, argv}。
// ============================================================================

export function plat_args(): int {
    var pair = rt_alloc(16)
    *((Ptr<int>)((int)pair + 0)) = g_argc
    *((Ptr<int>)((int)pair + 8)) = g_argv
    return pair
}
