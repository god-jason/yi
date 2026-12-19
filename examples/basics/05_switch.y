// 05 switch：整数多值分支、字符串分支、default、不贯穿
function grade(score: int): string {
    var out = ""
    switch score / 10 {
        case 10, 9:
            out = "A"
        case 8:
            out = "B"
        case 7:
            out = "C"
        case 6:
            out = "D"
        default:
            out = "F"
    }
    return out
}

function commandName(cmd: string): string {
    var name = ""
    switch cmd {
        case "start", "run", "go":
            name = "启动"
        case "stop", "halt":
            name = "停止"
        case "reset":
            name = "重置"
        default:
            name = "未知"
    }
    return name
}

function main(): void {
    print("95 -> " + grade(95))
    print("85 -> " + grade(85))
    print("73 -> " + grade(73))
    print("60 -> " + grade(60))
    print("12 -> " + grade(12))

    print("run -> " + commandName("run"))
    print("start -> " + commandName("start"))
    print("halt -> " + commandName("halt"))
    print("other -> " + commandName("other"))

    // case 内使用 break 提前结束
    var n = 3
    switch n {
        case 3:
            print("命中 3")
        default:
            print("不会执行")
    }
}
