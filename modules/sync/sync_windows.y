// ============================================================================
// sync 模块 —— Windows 实现
//   Mutex     → CRITICAL_SECTION（40 字节，按 64 字节分配）
//   Semaphore → CreateSemaphoreA / WaitForSingleObject / ReleaseSemaphore
//   Event     → CreateEventA / SetEvent / ResetEvent / WaitForSingleObject
// ============================================================================

extern function InitializeCriticalSection(p: int): void
extern function EnterCriticalSection(p: int): void
extern function LeaveCriticalSection(p: int): void
extern function DeleteCriticalSection(p: int): void
extern function CreateSemaphoreA(attr: int, initial: int, max: int, name: int): int
extern function ReleaseSemaphore(h: int, n: int, prev: int): int
extern function CreateEventA(attr: int, manual: int, initial: int, name: int): int
extern function SetEvent(h: int): int
extern function ResetEvent(h: int): int
extern function WaitForSingleObject(h: int, ms: int): int
extern function CloseHandle(h: int): int

/* ---------------------------------------------------------------- Mutex */

export function sync_mutex_new(): int {
    var p = rt_alloc(64)
    *((Ptr<int>)((int)p + 0)) = 0
    InitializeCriticalSection(p)
    return p
}

export function sync_mutex_lock(h: int): void {
    if h == 0 {
        return
    }
    EnterCriticalSection(h)
}

export function sync_mutex_unlock(h: int): void {
    if h == 0 {
        return
    }
    LeaveCriticalSection(h)
}

export function sync_mutex_free(h: int): void {
    if h == 0 {
        return
    }
    DeleteCriticalSection(h)
}

/* ---------------------------------------------------------------- Semaphore */

export function sync_sem_new(initial: int, max: int): int {
    var hi = max
    if hi <= 0 {
        hi = 1
    }
    var st = initial
    if st < 0 {
        st = 0
    }
    if st > hi {
        st = hi
    }
    return CreateSemaphoreA(0, st, hi, 0)
}

export function sync_sem_wait(h: int): void {
    if h == 0 {
        return
    }
    WaitForSingleObject(h, 4294967295)
}

export function sync_sem_post(h: int, n: int): void {
    if h == 0 || n <= 0 {
        return
    }
    ReleaseSemaphore(h, n, 0)
}

export function sync_sem_free(h: int): void {
    if h == 0 {
        return
    }
    CloseHandle(h)
}

/* ---------------------------------------------------------------- Event */

export function sync_event_new(manual: bool, initial: bool): int {
    var mr = 0
    if manual {
        mr = 1
    }
    var iset = 0
    if initial {
        iset = 1
    }
    return CreateEventA(0, mr, iset, 0)
}

export function sync_event_set(h: int): void {
    if h == 0 {
        return
    }
    SetEvent(h)
}

export function sync_event_reset(h: int): void {
    if h == 0 {
        return
    }
    ResetEvent(h)
}

export function sync_event_wait(h: int, ms: int): int {
    if h == 0 {
        return 0
    }
    var waitMs = ms
    if waitMs < 0 {
        waitMs = 4294967295
    }
    var r = WaitForSingleObject(h, waitMs)
    if r == 0 {
        return 1
    }
    return 0
}

export function sync_event_free(h: int): void {
    if h == 0 {
        return
    }
    CloseHandle(h)
}
