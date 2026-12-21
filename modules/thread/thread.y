// ============================================================================
// thread 模块 —— 线程（多线程支持）
//
// API：
//   Thread.start(body: function(): void): int   启动线程执行闭包，返回句柄；失败 0
//   Thread.join(h: int): void                   等待线程结束（并释放句柄）
//   Thread.sleep(ms: int): void                 休眠
//   Thread.currentId(): int                     当前线程 id
//   Thread.exit(code: int): void                结束当前线程
//
// 用法：
//   var h = Thread.start(function(): void {
//       print("在线程里")
//   })
//   Thread.join(h)
//
// 线程体是**函数类型值**（闭包），由运行时入口 task_entry 以闭包方式调用；
// 语言层不暴露"裸函数地址"。
//
// 平台实现：thread_windows.y（kernel32 CreateThread）/ thread_linux.y /
//           thread_none.y。公共层只做转发。
// ============================================================================

/* 任务上下文：{状态, 结果, 参数...}，由 codegen 在 async 调用点创建 */
export function rt_task_new(n: int): int {
    var ctx = rt_alloc(8 * (n + 2))
    rt_mem_store(ctx, 0, 0)
    rt_mem_store(ctx, 8, 0)
    return ctx
}

export class Thread {
    static start(body: function(): void): int {
        return thread_start(body)
    }

    static join(h: int): void {
        thread_join(h)
    }

    static sleep(ms: int): void {
        thread_sleep(ms)
    }

    static currentId(): int {
        return thread_current_id()
    }

    static exit(code: int): void {
        thread_exit(code)
    }
}
