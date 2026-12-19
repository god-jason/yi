// 15 枚举：显式取值、switch 分支、名称映射
enum Color: int {
    Red = 1,
    Green = 2,
    Blue = 4,
    White = 8
}

enum Status: int {
    Idle,
    Running,
    Stopped
}

function colorName(c: Color): string {
    var name = ""
    switch c {
        case Color.Red:
            name = "红"
        case Color.Green:
            name = "绿"
        case Color.Blue:
            name = "蓝"
        case Color.White:
            name = "白"
        default:
            name = "未知"
    }
    return name
}

function statusText(s: Status): string {
    var text = ""
    switch s {
        case Status.Idle:
            text = "空闲"
        case Status.Running:
            text = "运行中"
        case Status.Stopped:
            text = "已停止"
        default:
            text = "?"
    }
    return text
}

function main(): void {
    print("Red=" + (string)Color.Red + " Blue=" + (string)Color.Blue)
    print(colorName(Color.Red))
    print(colorName(Color.Green))
    print(colorName(Color.Blue))
    print(colorName(Color.White))

    print(statusText(Status.Idle))
    print(statusText(Status.Running))
    print(statusText(Status.Stopped))

    // 枚举数组与遍历
    var all: Vector<Color> = [Color.Red, Color.Green, Color.Blue, Color.White]
    var mask = 0
    for c in all {
        mask = mask | (int)c
        print("  颜色 " + colorName(c) + " 位 " + (string)(int)c)
    }
    print("位掩码 " + (string)mask)

    var s = Status.Running
    print("状态比较 " + (string)(s == Status.Running))
    print("状态不等 " + (string)(s != Status.Stopped))
}
