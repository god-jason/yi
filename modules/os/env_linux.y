// ============================================================================
// YI 标准库 —— os/env（Linux / 原始环境表）
//
// 环境变量表：入口桩给的 argv 之后就是 envp（sys_linux.y 的 envp()）。
//   getenv       线性扫描 NAME=VALUE
//   setenv       静态链接进程无法修改环境表，恒失败
//   tempdir      /tmp
//   homedir      HOME
// ============================================================================

export function getenv(name: string): string {
    var p = envp()
    var want = name.cstr()
    var wl = strlen(want)
    var i = 0
    while 1 == 1 {
        var e = *((Ptr<int>)((int)p + (i * 8)))
        if e == 0 {
            return ""
        }
        var j = 0
        while j < wl {
            if *((Ptr<byte>)((int)e + j)) != *((Ptr<byte>)((int)want + j)) {
                break
            }
            j += 1
        }
        if j == wl && *((Ptr<byte>)((int)e + j)) == '=' {
            return String.fromCString(e + wl + 1)
        }
        i += 1
    }
    return ""
}

export function setenv(name: string, value: string): bool {
    return false
}

export function tempdir(): string {
    return "/tmp"
}

export function homedir(): string {
    return getenv("HOME")
}
