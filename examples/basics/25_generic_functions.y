// 25 泛型函数：function name<T>(...) 按实参推断类型参数（擦除实现）
// 类型参数 T 在运行期是 16 字节装箱值的地址，可以原样传递和返回；
// 函数体内不能直接对 T 做算术/比较（需要先转成具体类型）。
class Point {
    var x: int = 0
    var y: int = 0

    init(x: int, y: int) {
        this.x = x
        this.y = y
    }

    text(): string {
        return "(" + (string)this.x + "," + (string)this.y + ")"
    }
}

function firstOf<T>(a: Vector<T>): T {
    if a.isEmpty() {
        return nil
    }
    return a[0]
}

function lastOf<T>(a: Vector<T>): T {
    if a.isEmpty() {
        return nil
    }
    return a[a.length - 1]
}

function pickSecond<T>(a: T, b: T): T {
    return b
}

function main(): void {
    var ints: Vector<int> = [3, 1, 4, 1]
    print("首 " + (string)firstOf(ints) + " 尾 " + (string)lastOf(ints))
    print("第二个 " + (string)pickSecond(7, 9))

    var names: Vector<string> = ["甲", "乙", "丙"]
    print("首 " + firstOf(names) + " 尾 " + lastOf(names))
    print("第二个 " + pickSecond("左", "右"))

    var pts: Vector<Point> = []
    pts.add(new Point(1, 2))
    pts.add(new Point(3, 4))
    print("首个点 " + firstOf(pts).text())
    print("末个点 " + lastOf(pts).text())
}
