// 11 类：字段、构造、方法、this、值传递的对象引用
class Counter {
    var name: string = ""
    var value: int = 0
    var step: int = 1

    init(name: string) {
        this.name = name
    }

    inc(): void {
        this.value += this.step
    }

    addBy(n: int): void {
        this.value += n
    }

    reset(): void {
        this.value = 0
    }

    describe(): string {
        return this.name + "=" + (string)this.value
    }
}

class Point {
    var x: int = 0
    var y: int = 0

    init(x: int, y: int) {
        this.x = x
        this.y = y
    }

    move(dx: int, dy: int): void {
        this.x += dx
        this.y += dy
    }

    /* 返回新对象，不修改自身 */
    shifted(dx: int, dy: int): Point {
        return new Point(this.x + dx, this.y + dy)
    }

    text(): string {
        return "(" + (string)this.x + "," + (string)this.y + ")"
    }
}

function main(): void {
    var c = new Counter("点击")
    c.inc()
    c.inc()
    c.addBy(10)
    print(c.describe())
    c.reset()
    print(c.describe())
    c.step = 5
    c.inc()
    print(c.describe())

    var p = new Point(1, 2)
    print("初始 " + p.text())
    p.move(3, 4)
    print("移动 " + p.text())
    var q = p.shifted(10, 20)
    print("原对象 " + p.text() + " 新对象 " + q.text())

    // 对象是引用语义：两个变量指向同一对象
    var r = p
    r.move(1, 1)
    print("共享后 " + p.text())
}
