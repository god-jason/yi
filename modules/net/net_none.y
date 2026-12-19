// ============================================================================
// net 模块 —— 无操作系统（裸机）实现：没有网络栈，全部返回失败
// 需要网络时请自带网卡驱动并在其上实现 net_* 接口。
// ============================================================================

function net_startup(): void {
}

function net_connect(host: string, port: int): int {
    return -1
}

function net_listen(port: int, backlog: int): int {
    return -1
}

function net_accept(s: int): int {
    return -1
}

function net_send(s: int, text: string): int {
    return -1
}

function net_recv(s: int, maxBytes: int): string {
    return ""
}

function net_close(s: int): void {
}
