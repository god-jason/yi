// 仅 linux 目标参与编译
function platform_name(): string {
    return "Linux"
}

function platform_sep(): string {
    return "/"
}

function platform_feature(): string {
    return "ELF + POSIX 系统调用"
}
