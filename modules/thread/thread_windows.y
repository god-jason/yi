// ============================================================================
// thread 模块 —— Windows 实现（kernel32）
//
// CreateThread 需要一个 LPTHREAD_START_ROUTINE；YI 的线程体是闭包值
// （函数类型，env 指针），交给 os 包平台层的 task_start/task_entry
// 以闭包方式调用（语言层不暴露裸函数地址）。
// ============================================================================

import "os"
extern function CreateThread(attr: int, stackSize: int, start: int, param: int,
                             flags: int, tidPtr: int): int
extern function WaitForSingleObject(h: int, ms: int): int
extern function CloseHandle(h: int): int
extern function GetCurrentThreadId(): int
extern function Sleep(ms: int): void
extern function ExitThread(code: int): void
/* 任务线程入口：闭包 env → 线程（async 任务与 Thread.start 共用） */
export function task_entry(env: int): int {
    rt_invoke0(env)
    return 0
}

/* async 任务：thunk 的签名是 (ctx: int): int，与线程过程 (LPVOID): DWORD 的
 * 寄存器约定一致（Win64 第 1 个整型实参都在 rcx），可直接作为线程入口。 */
export function task_spawn(thunk: int, ctx: int): int {
    if thunk == 0 {
        return 0
    }
    os.heap_mutex_init()
    return CreateThread(0, 0, thunk, ctx, 0, 0)
}

export function task_start(env: int): int {
    if env == 0 {
        return 0
    }
    os.heap_mutex_init()
    return CreateThread(0, 0, rt_mem_fnaddr(task_entry), env, 0, 0)
}

export function task_join(h: int): void {
    if h == 0 {
        return
    }
    /* INFINITE = 0xFFFFFFFF */
    WaitForSingleObject(h, 4294967295)
    CloseHandle(h)
}

export function thread_start(body: function(): void): int {
    return task_start(rt_mem_ptr(body))
}

export function thread_join(h: int): void {
    task_join(h)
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
