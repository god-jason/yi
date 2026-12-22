// ============================================================================
// YI 标准库 —— os/prog
//
// 命令行参数（平台无关部分）：
//   argc()          参数个数（含程序名）
//   argv(i)         第 i 个参数（越界返回空串）
//   args()          除程序名之外的全部参数
// 入口桩先调用 rt_set_args(argc, argv) 写入 g_argc/g_argv；
// 平台相关的启动参数解析在 prog_<os>.y 的 plat_args()（入口桩调用）。
// ============================================================================

/* 不带初始化器：入口桩先写入，main 的全局初始化不能把它们清零 */
export var g_argc: int
export var g_argv: int

/* 入口桩调用：保存 argc/argv（argv 是 C 字符串指针数组） */
export function rt_set_args(argc: int, argv: int): void {
    g_argc = argc
    g_argv = argv
}

export function argc(): int {
    return g_argc
}

export function argv(i: int): string {
    if i < 0 || i >= g_argc {
        return ""
    }
    return String.fromCString(*((Ptr<int>)((int)g_argv + (i * 8))))
}

/* 命令行参数（不含程序名） */
export function args(): Vector<string> {
    var out: Vector<string> = []
    var i = 1
    while i < argc() {
        out.add(argv(i))
        i += 1
    }
    return out
}
