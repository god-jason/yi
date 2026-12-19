// 18 struct：字段公开的数据结构（与 class 同一套布局与语义）
struct Point {
    var x: int = 0
    var y: int = 0

    init(x: int, y: int) {
        this.x = x
        this.y = y
    }

    text(): string {
        return "(" + (string)this.x + ", " + (string)this.y + ")"
    }

    plus(o: Point): Point {
        return new Point(this.x + o.x, this.y + o.y)
    }
}

struct Range {
    var lo: int = 0
    var hi: int = 0

    init(lo: int, hi: int) {
        this.lo = lo
        this.hi = hi
    }

    contains(v: int): bool {
        return v >= this.lo && v <= this.hi
    }

    length(): int {
        return this.hi - this.lo
    }
}

struct Employee {
    var name: string = ""
    var age: int = 0
    var salary: int = 0

    init(name: string, age: int, salary: int) {
        this.name = name
        this.age = age
        this.salary = salary
    }

    text(): string {
        return this.name + "/" + (string)this.age + "/" + (string)this.salary
    }
}

function main(): void {
    var a = new Point(1, 2)
    var b = new Point(10, 20)
    var c = a.plus(b)
    print("a=" + a.text() + " b=" + b.text() + " c=" + c.text())

    var r = new Range(10, 20)
    print("区间 " + (string)r.lo + ".." + (string)r.hi + " 长度 " + (string)r.length())
    print("含 15 " + (string)r.contains(15) + " 含 25 " + (string)r.contains(25))

    var staff: Vector<Employee> = []
    staff.add(new Employee("张三", 30, 12000))
    staff.add(new Employee("李四", 25, 9000))
    staff.add(new Employee("王五", 41, 21000))
    var total = 0
    for e in staff {
        print("  员工 " + e.text())
        total += e.salary
    }
    print("薪资合计 " + (string)total)
    print("平均 " + (string)(total / staff.length))
}
