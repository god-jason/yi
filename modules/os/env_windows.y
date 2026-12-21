// ============================================================================
// YI 标准库 —— os/env（Windows / msvcrt）
//
//   getenv / setenv     环境变量（msvcrt getenv / _putenv_s）
//   tempdir             TEMP，退而求其次 TMP
//   homedir             USERPROFILE
// ============================================================================

/* C 符号名 getenv 带 c_ 前缀声明：避开本包同名的 YI 函数 getenv(string) */
extern function c_getenv(name: int): int
extern function _putenv_s(name: int, value: int): int

export function getenv(name: string): string {
    var p = c_getenv(name.cstr())
    if p == 0 {
        return ""
    }
    return String.fromCString(p)
}

export function setenv(name: string, value: string): bool {
    return _putenv_s(name.cstr(), value.cstr()) == 0
}

export function tempdir(): string {
    var t = getenv("TEMP")
    if t.length == 0 {
        t = getenv("TMP")
    }
    return t
}

export function homedir(): string {
    return getenv("USERPROFILE")
}
