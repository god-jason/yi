// ============================================================================
// 示例：集合、类、接口与 ARC
//   build/yi.exe examples/collections.y -o build/collections.exe
// ============================================================================

interface Shape {
    area(): float64
    name(): string
}

class Rect {
    var w: float64 = 0.0
    var h: float64 = 0.0

    init(w: float64, h: float64) {
        this.w = w
        this.h = h
    }

    area(): float64 {
        return this.w * this.h
    }

    name(): string {
        return "rect"
    }
}

class Square extends Rect {
    init(side: float64) {
        super.init(side, side)
    }

    override name(): string {
        return "square"
    }
}

class Inventory {
    var items: Map<string, int>
    var order: Vector<string>

    init() {
        this.items = new Map<string, int>()
        this.order = []
    }

    push(name: string, qty: int) {
        if !this.items.has(name) {
            this.items[name] = 0
            this.order.push(name)
        }
        this.items[name] = this.items[name] + qty
    }

    total(): int {
        var sum = 0
        for k, v in this.items {
            sum += v
        }
        return sum
    }

    report() {
        print("库存明细：")
        for k, v in this.items {
            print("  " + k + " x " + (string)v)
        }
        print("  合计 " + (string)this.total() + " 件，" + (string)this.order.length + " 类")
    }
}

function main() {
    var shapes: Vector<Shape> = []
    shapes.push(new Rect(3.0, 4.0))
    shapes.push(new Square(5.0))

    var i = 0
    while i < shapes.length {
        var s = shapes[i]
        print(s.name() + " 面积 " + (string)s.area())
        i += 1
    }

    var nums: Vector<int> = [5, 3, 9, 1]
    var total = 0
    for v in nums {
        total += v
    }
    print("数组", nums.length, "合计", total, "最大值", maxOf(nums))

    var tags: Set<string> = Set.from(["a", "b", "a"])
    print("集合元素", tags.size, tags.has("a"))

    var inv = new Inventory()
    inv.push("螺丝", 120)
    inv.push("垫片", 300)
    inv.push("螺丝", 30)
    inv.report()
}

function maxOf(xs: Vector<int>): int {
    var best = xs[0]
    for v in xs {
        if v > best {
            best = v
        }
    }
    return best
}
