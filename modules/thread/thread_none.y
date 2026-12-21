// ============================================================================
// thread 模块 —— 无操作系统（裸机）实现：不支持多线程
// 裸机没有调度器；如需并发请自建协作式任务或中断驱动状态机。
// ============================================================================

/* 任务入口：没有线程，直接同步执行（await 语义正确，只是没有并行） */
export function task_spawn(thunk: int, ctx: int): int {
    if thunk != 0 {
        rt_invoke1(thunk, ctx)
    }
    return 0
}

export function task_join(h: int): void {
}

export function thread_start(body: function(): void): int {
    return 0
}

export function thread_join(h: int): void {
}

export function thread_sleep(ms: int): void {
}

export function thread_current_id(): int {
    return 0
}

export function thread_exit(code: int): void {
    exit(code)
}
