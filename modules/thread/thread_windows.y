// ============================================================================
// thread 模块 —— Windows 实现（kernel32）
//
// CreateThread 需要一个 LPTHREAD_START_ROUTINE；YI 的线程体是闭包值
// （函数类型，env 指针），交给 runtime 的 rt_task_start/rt_task_entry
// 以闭包方式调用（语言层不暴露裸函数地址）。
// ============================================================================

extern function CreateThread(attr: int, stackSize: int, start: int, param: int,
                             flags: int, tidPtr: int): int
extern function WaitForSingleObject(h: int, ms: int): int
extern function CloseHandle(h: int): int
extern function GetCurrentThreadId(): int
extern function Sleep(ms: int): void
extern function ExitThread(code: int): void
/* runtime/plat_windows.y 提供：闭包 env → 线程 */
extern function rt_task_start(env: int): int

export function thread_start(body: function(): void): int {
    return rt_task_start(Memory.ptr(body))
}

export function thread_join(h: int): void {
    if h == 0 {
        return
    }
    /* INFINITE = 0xFFFFFFFF */
    WaitForSingleObject(h, 4294967295)
    CloseHandle(h)
}

export function thread_sleep(ms: int): void {
    if ms < 0 {
        return
    }
    Sleep(ms)
}

export function thread_current_id(): int {
    return GetCurrentThreadId()
}

export function thread_exit(code: int): void {
    ExitThread(code)
}
