// 仅 darwin 目标参与编译
function platform_name(): string {
    return "macOS"
}

function platform_sep(): string {
    return "/"
}

function platform_feature(): string {
    return "Mach-O + Darwin 内核"
}
