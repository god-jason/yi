// ============================================================================
// thread 模块 —— 无操作系统（裸机）实现：不支持多线程
// 裸机没有调度器；如需并发请自建协作式任务或中断驱动状态机。
// ============================================================================

function thread_start(body: int): int {
    return 0
}

function thread_join(h: int): void {
}

function thread_sleep(ms: int): void {
}

function thread_current_id(): int {
    return 0
}

function thread_exit(code: int): void {
    rt_plat_exit(code)
}
