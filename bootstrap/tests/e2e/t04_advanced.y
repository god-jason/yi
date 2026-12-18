// 异常、defer、using、泛型、Lambda
class Resource {
    var name: string = ""
    var closed: bool = false

    init(name: string) {
        this.name = name
    }

    dispose(): void {
        if !this.closed {
            this.closed = true
            print("dispose", this.name)
        }
    }
}

interface Comparable {
    compare(other: any): int
}

class Num {
    var v: int = 0
    init(v: int) {
        this.v = v
    }
    compare(other: any): int {
        return 0
    }
}

function identity<T>(value: T): T {
    return value
}

class Box<T> {
    var value: T

    init(value: T) {
        this.value = value
    }

    get(): T {
        return this.value
    }
}

function apply(cb: callback, v: int): void {
    cb(v)
}

alias callback function(int): void

function nested(): void {
    defer print("defer 2")
    defer print("defer 1")
    print("body")
}

function thrower(): void {
    throw new RuntimeError("boom")
}

function main(): void {
    nested()

    using r = new Resource("db") {
        print("using", r.name)
    }

    try {
        thrower()
        print("unreachable")
    } catch (e: RuntimeError) {
        print("caught:", e.message)
    } finally {
        print("cleanup")
    }

    var box: Box<int> = new Box<int>(42)
    print("generic class", box.get())
    print("generic fn", identity("hello"), identity(7))

    var cb: callback = function(v: int): void {
        print("lambda", v * 2)
    }
    apply(cb, 21)

    var add = (a: int, b: int): int => a + b
    print("lambda expr", add(3, 4))

    var c: Comparable = new Num(1)
    print("iface any", c.compare(nil))
}
