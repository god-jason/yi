// 14 泛型：泛型类、类型参数擦除、容器组合
class Box<T> {
    var value: T

    init(value: T) {
        this.value = value
    }

    get(): T {
        return this.value
    }

    set(v: T): void {
        this.value = v
    }
}

class Pair<A, B> {
    var first: A
    var second: B

    init(a: A, b: B) {
        this.first = a
        this.second = b
    }

    text(): string {
        return "(" + (string)this.first + ", " + (string)this.second + ")"
    }
}

class Stack<T> {
    var items: Vector<T> = []

    push(v: T): void {
        this.items.add(v)
    }

    pop(): T {
        if this.items.length == 0 {
            return nil
        }
        var top = this.items[this.items.length - 1]
        this.items.remove(this.items.length - 1)
        return top
    }

    peek(): T {
        if this.items.length == 0 {
            return nil
        }
        return this.items[this.items.length - 1]
    }

    size(): int {
        return this.items.length
    }

    isEmpty(): bool {
        return this.items.length == 0
    }
}

function main(): void {
    var bi = new Box<int>(42)
    print("box int " + (string)bi.get())
    bi.set(7)
    print("box int " + (string)bi.get())

    var bs = new Box<string>("文本")
    print("box str " + bs.get())

    var p = new Pair<string, int>("成绩", 95)
    print("pair " + p.text())

    var st = new Stack<int>()
    st.push(1)
    st.push(2)
    st.push(3)
    print("栈大小 " + (string)st.size() + " 栈顶 " + (string)st.peek())
    while !st.isEmpty() {
        print("弹出 " + (string)st.pop())
    }

    var ss = new Stack<string>()
    ss.push("a")
    ss.push("b")
    print("字符串栈 " + ss.pop() + ss.pop())

    // 内建泛型容器
    var m = new Map<string, Vector<int>>()
    m.set("奇", [1, 3, 5])
    m.set("偶", [2, 4, 6])
    for k in m.keys() {
        var sum = 0
        for v in m[k] {
            sum += v
        }
        print(k + " 合计 " + (string)sum)
    }
}
