// 37 链表：单链表（节点类 + 头指针），插入/删除/反转/查找
class Node {
    var value: int = 0
    var next: Node = nil

    init(value: int) {
        this.value = value
    }
}

class LinkedList {
    var head: Node
    var size: int = 0

    init() {
        this.head = nil
    }

    /* 追加到尾部 */
    append(v: int): void {
        var n = new Node(v)
        if this.head == nil {
            this.head = n
            this.size = 1
            return
        }
        var cur = this.head
        while cur.next != nil {
            cur = cur.next
        }
        cur.next = n
        this.size += 1
    }

    /* 头插 */
    prepend(v: int): void {
        var n = new Node(v)
        n.next = this.head
        this.head = n
        this.size += 1
    }

    contains(v: int): bool {
        var cur = this.head
        while cur != nil {
            if cur.value == v {
                return true
            }
            cur = cur.next
        }
        return false
    }

    removeValue(v: int): bool {
        if this.head == nil {
            return false
        }
        if this.head.value == v {
            this.head = this.head.next
            this.size -= 1
            return true
        }
        var prev = this.head
        var cur = prev.next
        while cur != nil {
            if cur.value == v {
                prev.next = cur.next
                this.size -= 1
                return true
            }
            prev = cur
            cur = cur.next
        }
        return false
    }

    reverse(): void {
        var prev: Node = nil
        var cur = this.head
        while cur != nil {
            var nxt = cur.next
            cur.next = prev
            prev = cur
            cur = nxt
        }
        this.head = prev
    }

    toText(): string {
        var out = ""
        var cur = this.head
        while cur != nil {
            if out.length > 0 {
                out = out + " -> "
            }
            out = out + (string)cur.value
            cur = cur.next
        }
        return out
    }
}

function main(): void {
    var list = new LinkedList()
    list.append(1)
    list.append(2)
    list.append(3)
    print("链表 " + list.toText() + " 大小 " + (string)list.size)

    list.prepend(0)
    print("头插后 " + list.toText())

    print("包含 2 " + (string)list.contains(2))
    print("包含 9 " + (string)list.contains(9))

    list.removeValue(2)
    print("删除 2 后 " + list.toText())
    print("删除 9 " + (string)list.removeValue(9))

    list.reverse()
    print("反转后 " + list.toText())

    var big = new LinkedList()
    for i in 1..=6 {
        big.append(i * 10)
    }
    print("批量 " + big.toText())
    big.reverse()
    print("批量反转 " + big.toText())
}
