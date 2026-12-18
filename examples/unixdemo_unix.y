// linux 与 darwin 共用（_unix 后缀）
function unix_family(): string {
    return "unix"
}

function unix_newline(): string {
    return "LF"
}
