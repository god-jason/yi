// 43 图形面积：枚举 + 接口 + 工厂 + 多态汇总
enum ShapeKind: int {
    Circle,
    Rectangle,
    Triangle
}

interface Shape {
    function kindName(): string
    function area2x(): int
    function describe(): string
}

class Circle implements Shape {
    var r: int = 0

    init(r: int) {
        this.r = r
    }

    function kindName(): string {
        return "圆形"
    }

    /* 面积 * 100（避免浮点的固定点表示）：πr² * 100 ≈ 314 * r² / 100 */
    function area2x(): int {
        return 314 * this.r * this.r / 100
    }

    function describe(): string {
        return "半径 " + (string)this.r
    }
}

class Rectangle implements Shape {
    var w: int = 0
    var h: int = 0

    init(w: int, h: int) {
        this.w = w
        this.h = h
    }

    function kindName(): string {
        return "矩形"
    }

    function area2x(): int {
        return this.w * this.h
    }

    function describe(): string {
        return (string)this.w + "x" + (string)this.h
    }
}

class Triangle implements Shape {
    var base: int = 0
    var height: int = 0

    init(base: int, height: int) {
        this.base = base
        this.height = height
    }

    function kindName(): string {
        return "三角形"
    }

    function area2x(): int {
        return this.base * this.height / 2
    }

    function describe(): string {
        return "底 " + (string)this.base + " 高 " + (string)this.height
    }
}

function make(kind: ShapeKind, a: int, b: int): Shape {
    var s: Shape = nil
    switch kind {
        case ShapeKind.Circle:
            s = new Circle(a)
        case ShapeKind.Rectangle:
            s = new Rectangle(a, b)
        case ShapeKind.Triangle:
            s = new Triangle(a, b)
        default:
            s = new Rectangle(0, 0)
    }
    return s
}

function main(): void {
    var shapes: Vector<Shape> = []
    shapes.add(make(ShapeKind.Circle, 10, 0))
    shapes.add(make(ShapeKind.Rectangle, 6, 7))
    shapes.add(make(ShapeKind.Triangle, 8, 5))
    shapes.add(make(ShapeKind.Circle, 3, 0))
    shapes.add(make(ShapeKind.Rectangle, 10, 10))

    var total = 0
    for s in shapes {
        print(s.kindName() + "(" + s.describe() + ") 面积 " + (string)s.area2x())
        total += s.area2x()
    }
    print("总面积 " + (string)total)

    var maxShape = shapes[0]
    for s in shapes {
        if s.area2x() > maxShape.area2x() {
            maxShape = s
        }
    }
    print("最大面积 " + maxShape.kindName() + " " + (string)maxShape.area2x())

    var counts = new Map<string, int>()
    for s in shapes {
        var k = s.kindName()
        if counts.has(k) {
            counts.set(k, counts[k] + 1)
        } else {
            counts.set(k, 1)
        }
    }
    for k in counts.keys() {
        print("  统计 " + k + " " + (string)counts[k])
    }
}
