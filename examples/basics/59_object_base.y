// 59 Object：所有类的隐式基类（无字段，只有默认方法）
class Animal {
    var name: string = "?"

    function describe(): string {
        return this.name
    }
}

class Dog extends Animal {
    var breed: string = "?"

    /* 覆盖 Object.toString：默认实现返回类型名 */
    function toString(): string {
        return "Dog(" + this.name + ")"
    }
}

function show(o: Object): string {
    return o.typeName() + ":" + o.toString()
}

function main(): void {
    var d = new Dog()
    d.name = "wang"
    print("is Object " + (string)(d is Object) + " is Animal " + (string)(d is Animal))
    print("typeName " + d.typeName())
    print("toString " + d.toString() + " describe " + d.describe())
    print("show " + show(d))
    print("equals " + (string)d.equals(d) + " " + (string)d.equals(new Dog()))

    // 字符串 / 容器同样是 Object 的实例
    var s: String = "abc"
    var v: Vector<int> = [1, 2]
    print("string " + (string)(s is Object) + " " + s.typeName())
    print("vector " + (string)(v is Object) + " " + v.typeName())

    // Object 作为形参/变量类型
    var p: Object = new Animal()
    print("object param " + p.typeName() + " toString " + p.toString())
}
