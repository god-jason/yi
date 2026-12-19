// ============================================================================
// thread 模块 —— 线程（多线程支持）
//
// API：
//   Thread.start(body: int): int      启动线程执行 body（函数地址），返回句柄；失败 0
//   Thread.join(h: int): void         等待线程结束（并释放句柄）
//   Thread.sleep(ms: int): void       休眠
//   Thread.currentId(): int           当前线程 id
//   Thread.exit(code: int): void      结束当前线程
//
// 用法：
//   function worker(): void { ... }
//   var h = Thread.start(worker)   // 函数名当值 = 函数地址
//   Thread.join(h)
//
// 平台实现：thread_windows.y（kernel32 CreateThread）/ thread_linux.y /
//           thread_none.y。公共层只做转发。
// ============================================================================

class Thread {
    static start(body: int): int {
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
