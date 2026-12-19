// ============================================================================
// thread 模块 —— Windows 实现（kernel32）
//
// CreateThread 需要一个 LPTHREAD_START_ROUTINE；YI 的线程体是无参函数，
// 因此统一经由 thread_entry(param) 中转到用户函数地址（Call 内建）。
// ============================================================================

extern function CreateThread(attr: int, stackSize: int, start: int, param: int,
                             flags: int, tidPtr: int): int
extern function WaitForSingleObject(h: int, ms: int): int
extern function CloseHandle(h: int): int
extern function GetCurrentThreadId(): int
extern function Sleep(ms: int): void
extern function ExitThread(code: int): void

/* 线程入口：param 是用户函数地址 */
function thread_entry(param: int): int {
    Call(param)
    return 0
}

function thread_start(body: int): int {
    if body == 0 {
        return 0
    }
    return CreateThread(0, 0, thread_entry, body, 0, 0)
}

function thread_join(h: int): void {
    if h == 0 {
        return
    }
    /* INFINITE = 0xFFFFFFFF */
    WaitForSingleObject(h, 4294967295)
    CloseHandle(h)
}

function thread_sleep(ms: int): void {
    if ms < 0 {
        return
    }
    Sleep(ms)
}

function thread_current_id(): int {
    return GetCurrentThreadId()
}

function thread_exit(code: int): void {
    ExitThread(code)
}
