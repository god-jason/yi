// 类：继承、override、属性访问器、静态成员、接口分发、ARC
interface Reader {
    read(): int
}

interface Writer {
    write(value: int): void
}

interface ReadWriter {
    Reader
    Writer
}

struct Point {
    x: int32 = 0
    y: int32 = 0
}

enum Color: uint8 {
    RED = 1
    GREEN = 2
    BLUE = 3
}

class Device {
    var id: int = 0

    init(id: int = 0) {
        this.id = id
    }

    start(): void {
        print("device start", this.id)
    }

    describe(): string {
        return "Device(" + (string)this.id + ")"
    }
}

class Motor extends Device {
    private var _speed: int = 0

    init(id: int = 0, speed: int = 0) {
        super.init(id)
        this._speed = speed
    }

    get speed(): int {
        return this._speed
    }

    set speed(value: int) {
        if value < 0 {
            throw new RangeError("negative speed")
        }
        this._speed = value
    }

    override start(): void {
        print("motor start", this.id, this._speed)
    }

    override describe(): string {
        return "Motor(" + (string)this.id + ", " + (string)this._speed + ")"
    }

    read(): int {
        return this._speed
    }

    write(value: int): void {
        this._speed = value
    }
}

class Counter {
    static var count: int = 0

    static bump(): void {
        Counter.count += 1
    }
}

function main(): void {
    var d = new Device(1)
    d.start()
    print(d.describe())

    var m = new Motor(2, 100)
    m.start()
    m.speed = 250
    print(m.speed, m.describe())

    var base: Device = m
    base.start()

    var rw: ReadWriter = m
    print("iface read", rw.read())
    rw.write(300)
    print("iface after", rw.read())

    print(m is Device, m is Motor, d is Motor)
    var back = base as Motor
    print("as cast", back.speed)

    Counter.bump()
    Counter.bump()
    print("static", Counter.count)

    var p: Point
    p.x = 7
    p.y = 9
    var q = p
    q.x = 100
    print("struct value", p.x, q.x)
    print("sizeof", sizeof(Point), offsetof(Point, y))
    print("enum", Color.GREEN, (int)Color.BLUE)

    var c = Color.RED
    switch c {
        case Color.RED, Color.GREEN:
            print("warm")
            break
        default:
            print("other")
            break
    }

    try {
        var bad = new Motor(3, 10)
        bad.speed = -1
        print("unreachable")
    } catch (e: RangeError) {
        print("caught range:", e.message)
    } finally {
        print("finally")
    }
}
