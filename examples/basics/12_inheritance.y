// 12 继承与多态：extends、override、super、虚方法派发
class Animal {
    var name: string = ""

    init(name: string) {
        this.name = name
    }

    function speak(): string {
        return this.name + " 发出声音"
    }

    function kind(): string {
        return "动物"
    }
}

class Dog extends Animal {
    init(name: string) {
        super(name)
    }

    function speak(): string {
        return this.name + " 汪汪"
    }

    function kind(): string {
        return "狗"
    }

    function fetch(): string {
        return this.name + " 叼回了球"
    }
}

class Cat extends Animal {
    init(name: string) {
        super(name)
    }

    function speak(): string {
        return this.name + " 喵喵"
    }

    function kind(): string {
        return "猫"
    }
}

class Puppy extends Dog {
    init(name: string) {
        super(name)
    }

    function speak(): string {
        return this.name + " 呜汪（幼犬）"
    }

    function parentSpeak(): string {
        return super.speak()
    }
}

function main(): void {
    var a = new Animal("未知")
    var d = new Dog("旺财")
    var c = new Cat("咪咪")
    var p = new Puppy("小白")

    print(a.speak())
    print(d.speak())
    print(c.speak())
    print(p.speak())
    print(p.parentSpeak())

    // 通过父类类型持有子类对象，方法按实际类型派发
    var zoo: Vector<Animal> = [a, d, c, p]
    for animal in zoo {
        print(animal.kind() + "：" + animal.speak())
    }

    // 子类特有方法需要子类类型（或 as 转换）
    print(d.fetch())
    var d2 = p as Dog
    print(d2.fetch())
}
