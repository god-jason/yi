// 仅 windows 目标参与编译
function platform_name(): string {
    return "Windows"
}

function platform_sep(): string {
    return "\\"
}

function platform_feature(): string {
    return "Win32 控制台 + COFF 目标文件"
}
