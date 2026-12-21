// ============================================================================
// net 模块 —— 无操作系统（裸机）实现：没有网络栈，全部返回失败
// 需要网络时请自带网卡驱动并在其上实现 net_* 接口。
// ============================================================================

export function net_startup(): void {
}

export function net_connect(host: string, port: int): int {
    return -1
}

export function net_listen(port: int, backlog: int): int {
    return -1
}

export function net_accept(s: int): int {
    return -1
}

export function net_send(s: int, text: string): int {
    return -1
}

export function net_recv(s: int, maxBytes: int): string {
    return ""
}

export function net_close(s: int): void {
}

/* 流式收发原语：裸机没有网络栈 */
export function net_send_bytes(s: int, buf: int, n: int): int {
    return -1
}

export function net_recv_bytes(s: int, buf: int, n: int): int {
    return -1
}

/* 地址文本 / 本地端口：没有网络栈 */
export function net_addr_text(addr: int, buf: int): int {
    return 0
}

export function net_addr_port(addr: int): int {
    return 0
}

export function net_local_port(s: int): int {
    return -1
}

/* UDP：不支持 */
export function net_udp_open(): int {
    return -1
}

export function net_udp_bind(s: int, host: string, port: int): int {
    return -1
}

export function net_udp_send(s: int, host: string, port: int, buf: int, n: int): int {
    return -1
}

export function net_udp_recv(s: int, buf: int, n: int, hostBuf: int, hostLen: int, portPtr: int): int {
    return -1
}

/* Unix 域套接字：不支持 */
export function net_unix_listen(path: string, backlog: int): int {
    return -1
}

export function net_unix_connect(path: string): int {
    return -1
}
