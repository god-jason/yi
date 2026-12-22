// ============================================================================
// sync 模块 —— Linux 实现（暂不支持）
//
// 原因：正确实现互斥需要原子 CAS/futex，当前语言没有原子内建与内联汇编；
// 这里只提供"无保护"的降级实现，仅保证单线程调用不崩溃。
// 多线程场景请使用 --platform windows，或在宿主侧用 pthread。
// ============================================================================

export function sync_mutex_new(): int {
    var p = rt_alloc(8)
    *((Ptr<int>)((int)p + 0)) = 0
    return p
}

export function sync_mutex_lock(h: int): void {
}

export function sync_mutex_unlock(h: int): void {
}

export function sync_mutex_free(h: int): void {
}

export function sync_sem_new(initial: int, max: int): int {
    var p = rt_alloc(8)
    *((Ptr<int>)((int)p + 0)) = initial
    return p
}

export function sync_sem_wait(h: int): void {
}

export function sync_sem_post(h: int, n: int): void {
}

export function sync_sem_free(h: int): void {
}

export function sync_event_new(manual: bool, initial: bool): int {
    var p = rt_alloc(8)
    if initial {
        *((Ptr<int>)((int)p + 0)) = 1
    } else {
        *((Ptr<int>)((int)p + 0)) = 0
    }
    return p
}

export function sync_event_set(h: int): void {
    if h != 0 {
        *((Ptr<int>)((int)h + 0)) = 1
    }
}

export function sync_event_reset(h: int): void {
    if h != 0 {
        *((Ptr<int>)((int)h + 0)) = 0
    }
}

export function sync_event_wait(h: int, ms: int): int {
    if h == 0 {
        return 0
    }
    return *((Ptr<int>)((int)h + 0))
}

export function sync_event_free(h: int): void {
}
