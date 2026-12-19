// ============================================================================
// sync 模块 —— 互斥锁 / 信号量 / 事件
//
//   var m = new Mutex()            互斥锁（临界区）
//   m.lock(); ...; m.unlock()
//   m.dispose()
//
//   var s = new Semaphore(1, 4)     计数信号量（初始值, 上限）
//   s.wait(); s.post(1); s.dispose()
//
//   var e = new SyncEvent(false, false)  事件（手动重置?, 初始置位?）
//   e.set(); e.reset(); e.wait(ms); e.dispose()
//
// 平台实现：sync_windows.y（CRITICAL_SECTION / Semaphore / Event），
//           sync_linux.y、sync_none.y 为明确的不支持实现。
// ============================================================================

export class Mutex {
    var h: int = 0

    init() {
        this.h = sync_mutex_new()
    }

    lock(): void {
        sync_mutex_lock(this.h)
    }

    unlock(): void {
        sync_mutex_unlock(this.h)
    }

    dispose(): void {
        if this.h != 0 {
            sync_mutex_free(this.h)
            this.h = 0
        }
    }
}

export class Semaphore {
    var h: int = 0

    init(initial: int, max: int) {
        this.h = sync_sem_new(initial, max)
    }

    wait(): void {
        sync_sem_wait(this.h)
    }

    post(n: int): void {
        sync_sem_post(this.h, n)
    }

    dispose(): void {
        if this.h != 0 {
            sync_sem_free(this.h)
            this.h = 0
        }
    }
}

export class SyncEvent {
    var h: int = 0

    init(manual: bool, initial: bool) {
        this.h = sync_event_new(manual, initial)
    }

    set(): void {
        sync_event_set(this.h)
    }

    reset(): void {
        sync_event_reset(this.h)
    }

    /* 等待事件，毫秒；返回 0 表示超时，非 0 表示已置位 */
    wait(ms: int): int {
        return sync_event_wait(this.h, ms)
    }

    dispose(): void {
        if this.h != 0 {
            sync_event_free(this.h)
            this.h = 0
        }
    }
}
