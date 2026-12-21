// 13 接口：interface、implements、结构匹配、多态调用


import "math"

interface Shape {
    function area(): int
    function perimeter(): int
    function label(): string
}

interface Named {
    function displayName(): string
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

    function perimeter(): int {
        return 2 * (this.w + this.h)
    }

    function label(): string {
        return "矩形"
    }
}

class Square implements Shape, Named {
    var side: int = 0

    init(side: int) {
        this.side = side
    }

    function area(): int {
        return this.side * this.side
    }

    function perimeter(): int {
        return 4 * this.side
    }

    function label(): string {
        return "正方形"
    }

    function displayName(): string {
        return "边长 " + (string)this.side + " 的正方形"
    }
}

class Triangle implements Shape {
    var a: int = 0
    var b: int = 0
    var c: int = 0

    init(a: int, b: int, c: int) {
        this.a = a
        this.b = b
        this.c = c
    }

    function area(): int {
        // 海伦公式的整数近似（仅示例）
        var s = (this.a + this.b + this.c) / 2
        var v = s * (s - this.a) * (s - this.b) * (s - this.c)
        return math.sqrt_int(v)
    }

    function perimeter(): int {
        return this.a + this.b + this.c
    }

    function label(): string {
        return "三角形"
    }
}

function main(): void {
    var shapes: Vector<Shape> = []
    shapes.add(new Rect(3, 4))
    shapes.add(new Square(5))
    shapes.add(new Triangle(3, 4, 5))

    var totalArea = 0
    var totalPeri = 0
    for s in shapes {
        print(s.label() + " 面积 " + (string)s.area() + " 周长 " + (string)s.perimeter())
        totalArea += s.area()
        totalPeri += s.perimeter()
    }
    print("总面积 " + (string)totalArea + " 总周长 " + (string)totalPeri)

    // 接口 instanceof 判定与接口转换
    var sq = shapes[1]
    print("是 Named " + (string)(sq is Named))
    print("是 Shape " + (string)(sq is Shape))
    var named = sq as Named
    print(named.displayName())
}
