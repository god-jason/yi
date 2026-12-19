// 24 属性访问器：get / set 与 obj.prop 读写、复合赋值
class Temperature {
    var celsius: int = 0

    get fahrenheit(): int {
        return this.celsius * 9 / 5 + 32
    }

    set fahrenheit(v: int) {
        this.celsius = (v - 32) * 5 / 9
    }

    get label(): string {
        return (string)this.celsius + "C"
    }
}

class Counter {
    var n: int = 0

    get value(): int {
        return this.n
    }

    set value(v: int) {
        if v < 0 {
            this.n = 0
        } else {
            this.n = v
        }
    }
}

function main(): void {
    var t = new Temperature()
    t.celsius = 100
    print("华氏 " + (string)t.fahrenheit)
    print("标签 " + t.label)

    t.fahrenheit = 32
    print("摄氏 " + (string)t.celsius)

    // 复合赋值：先 get 再 set
    t.fahrenheit += 18
    print("自增后 " + (string)t.celsius + " 摄氏 / " + (string)t.fahrenheit + " 华氏")

    var c = new Counter()
    c.value = 5
    c.value += 3
    print("计数 " + (string)c.value)
    c.value = -9
    print("钳位 " + (string)c.value)

    // 属性读出来可以参与普通运算
    var sum = c.value + t.fahrenheit
    print("求和 " + (string)sum)
}
