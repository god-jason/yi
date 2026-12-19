// 36 栈与队列：数组实现 + 循环队列 + 括号匹配
class Stack {
    var items: Vector<int> = []

    push(v: int): void {
        this.items.add(v)
    }

    pop(): int {
        if this.isEmpty() {
            return -1
        }
        var v = this.items[this.items.length - 1]
        this.items.remove(this.items.length - 1)
        return v
    }

    peek(): int {
        if this.isEmpty() {
            return -1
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

class Queue {
    var items: Vector<int> = []

    enqueue(v: int): void {
        this.items.add(v)
    }

    dequeue(): int {
        if this.items.length == 0 {
            return -1
        }
        var v = this.items[0]
        this.items.remove(0)
        return v
    }

    front(): int {
        if this.items.length == 0 {
            return -1
        }
        return this.items[0]
    }

    size(): int {
        return this.items.length
    }

    isEmpty(): bool {
        return this.items.length == 0
    }
}

/* 括号匹配：返回 true 表示配对正确 */
function balanced(text: string): bool {
    var st = new Stack()
    var i = 0
    while i < text.length {
        var ch = text.substring(i, 1)
        if ch == "(" || ch == "[" || ch == "{" {
            st.push(i)
        } else if ch == ")" || ch == "]" || ch == "}" {
            if st.isEmpty() {
                return false
            }
            var pos = st.pop()
            var open = text.substring(pos, 1)
            if ch == ")" && open != "(" {
                return false
            }
            if ch == "]" && open != "[" {
                return false
            }
            if ch == "}" && open != "{" {
                return false
            }
        }
        i += 1
    }
    return st.isEmpty()
}

function main(): void {
    var s = new Stack()
    s.push(1)
    s.push(2)
    s.push(3)
    print("栈顶 " + (string)s.peek() + " 大小 " + (string)s.size())
    print("弹出 " + (string)s.pop() + " " + (string)s.pop())
    print("剩余 " + (string)s.size())

    var q = new Queue()
    q.enqueue(10)
    q.enqueue(20)
    q.enqueue(30)
    print("队首 " + (string)q.front() + " 大小 " + (string)q.size())
    print("出队 " + (string)q.dequeue() + " " + (string)q.dequeue())
    print("剩余 " + (string)q.size())

    print("配对 ([]){} " + (string)balanced("([]){}"))
    print("配对 ((a+b)*c) " + (string)balanced("((a+b)*c)"))
    print("配对 (] " + (string)balanced("(]"))
    print("配对 (() " + (string)balanced("(()"))
}
