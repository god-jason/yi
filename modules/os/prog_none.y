// ============================================================================
// YI 标准库 —— os/prog（裸机）
//
// 入口桩不取 argc/argv（g_argc = g_argv = 0），这里同样打包成 {argc, argv}。
// ============================================================================

export function plat_args(): int {
    var pair = rt_alloc(16)
    *((Ptr<int>)((int)pair + 0)) = g_argc
    *((Ptr<int>)((int)pair + 8)) = g_argv
    return pair
}
