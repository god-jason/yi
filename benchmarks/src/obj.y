// 对象分配 + 接口派发（每个对象一次面积调用），与 obj.c / obj.go 算法一致
import "os"
import "strconv"

interface Shape {
    function area(): int
}

class Rect implements Shape {
    var w: int = 0
    var h: int = 0

    init(w: int, h: int) {
        this.w = w
        this.h = h
    }

    function area(): int {
        return this.w * this.h
    }
}

class Tri implements Shape {
    var w: int = 0
    var h: int = 0

    init(w: int, h: int) {
        this.w = w
        this.h = h
    }

    function area(): int {
        return this.w * this.h / 2
    }
}

class Sq implements Shape {
    var side: int = 0

    init(side: int) {
        this.side = side
    }

    function area(): int {
        return this.side * this.side
    }
}

function main(): int {
    var n = 1000000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var acc = 0
    var i = 0
    while i < n {
        var m = i % 3
        var s: Shape = nil
        if m == 0 {
            s = new Rect(i % 97 + 1, i % 89 + 2)
        } else if m == 1 {
            s = new Tri(i % 83 + 1, i % 79 + 2)
        } else {
            s = new Sq(i % 71 + 3)
        }
        acc = acc + s.area()
        i += 1
    }
    print("RESULT", acc)
    return 0
}
