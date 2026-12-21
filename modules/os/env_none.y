// ============================================================================
// YI 标准库 —— os/env（裸机）
//
// 没有环境表：getenv 恒为空串，setenv 恒失败。
// ============================================================================

export function getenv(name: string): string {
    return ""
}

export function setenv(name: string, value: string): bool {
    return false
}

export function tempdir(): string {
    return ""
}

export function homedir(): string {
    return ""
}
