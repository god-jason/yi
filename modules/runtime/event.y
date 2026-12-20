// ============================================================================
// YI 运行时（YI 语言实现）—— 事件类 Event
//
// 单线程轮询实现的信号：kind 24（9） aux 56 为置位标志。
// ============================================================================

export class Event {
    var kind: int = 9
    var len: int = 0
    var cap: int = 0
    var data: int = 0
    var aux: int = 0

    set(): void {
        this.aux = 1
    }

    reset(): void {
        this.aux = 0
    }

    isSet(): bool {
        return this.aux != 0
    }

    wait(): void {
        while this.aux == 0 {
            rt_plat_sleep(1)
        }
    }

    /* 限时等待（毫秒），超时返回 false */
    waitTimeout(ms: int): bool {
        var left = ms
        while this.aux == 0 {
            if left <= 0 {
                return false
            }
            rt_plat_sleep(1)
            left -= 1
        }
        return true
    }
}
