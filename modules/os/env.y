// ============================================================================
// YI 标准库 —— os/env
//
// 环境相关（平台无关部分）。具体实现在 env_<os>.y：
//   getenv / setenv          环境变量读写
//   tempdir / homedir        临时目录与用户主目录
// 这里只保留与平台无关的辅助函数。
// ============================================================================

/* 读环境变量，不存在时返回 fallback */
export function env_or(name: string, fallback: string): string {
    var v = getenv(name)
    if v.length == 0 {
        return fallback
    }
    return v
}
