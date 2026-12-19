// ============================================================================
// sync 模块 —— 无操作系统（裸机）实现：单线程，无保护降级
// ============================================================================

export function sync_mutex_new(): int {
    var p = rt_alloc(8)
    Memory.store(p, 0, 0)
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
    Memory.store(p, 0, initial)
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
        Memory.store(p, 0, 1)
    } else {
        Memory.store(p, 0, 0)
    }
    return p
}

export function sync_event_set(h: int): void {
    if h != 0 {
        Memory.store(h, 0, 1)
    }
}

export function sync_event_reset(h: int): void {
    if h != 0 {
        Memory.store(h, 0, 0)
    }
}

export function sync_event_wait(h: int, ms: int): int {
    if h == 0 {
        return 0
    }
    return Memory.load(h, 0)
}

export function sync_event_free(h: int): void {
}
