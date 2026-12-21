// ============================================================================
// thread 模块 —— Linux 实现（暂不支持）
//
// 原因：没有 libc/pthread，clone 出来的子线程与父线程共享同一指令流，
// 可靠地把"本次要执行的函数地址"交给子线程需要线程局部存储（TLS）或
// futex 同步，当前运行时代码生成不支持 FS 基址的 TLS 访问，
// 因此这里明确返回失败（0），避免给出不可靠的并发语义。
// 需要 Linux 多线程时请用 --platform windows 或在宿主侧改用 pthread。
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
    if ms < 0 {
        return
    }
    var ts = rt_alloc(16)
    rt_mem_store(ts, 0, ms / 1000)
    rt_mem_store(ts, 8, (ms - (ms / 1000) * 1000) * 1000000)
    rt_sys_call(35, ts, 0, 0, 0, 0, 0)
}

export function thread_current_id(): int {
    return rt_sys_call(186, 0, 0, 0, 0, 0, 0)
}

export function thread_exit(code: int): void {
    rt_sys_call(231, code, 0, 0, 0, 0, 0)
}
