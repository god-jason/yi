// 55 deinit / weak：
//   deinit()  对象局部变量离开作用域（块结束或 return）时自动调用，逆序释放
//   weak      非拥有引用：可指向对象或 nil，离开作用域不触发 deinit
class Res {
    var name: string = ""

    init(name: string) {
        this.name = name
        print("open " + name)
    }

    deinit() {
        print("close " + this.name)
    }
}

function scopeDemo(): int {
    var a = new Res("a")
    var b = new Res("b")
    if a.name == "a" {
        var c = new Res("c")
        print("inner")
    }
    print("leave block")
    return 7
}

function earlyReturn(n: int): int {
    var r = new Res("early")
    if n > 0 {
        return 1
    }
    return 0
}

function weakDemo(): void {
    var owner = new Res("owner")
    weak var w = owner
    print("weak -> " + w.name)
    weak var empty: Res = nil
    if empty == nil {
        print("weak empty")
    }
}

function main(): int {
    var r = new Res("main")
    print(scopeDemo())
    print(earlyReturn(1))
    weakDemo()
    print("end")
    return 0
}
