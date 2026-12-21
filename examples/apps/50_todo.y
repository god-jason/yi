// 50 待办清单：CRUD + 过滤 + 排序 + 持久化（文本格式）


import "strconv"
import "fs"

class Task {
    var id: int = 0
    var title: string = ""
    var done: bool = false
    var priority: int = 2

    init(id: int, title: string, priority: int) {
        this.id = id
        this.title = title
        this.priority = priority
    }

    text(): string {
        var mark = "[ ]"
        if this.done {
            mark = "[x]"
        }
        return mark + " #" + (string)this.id + " " + this.title + " P" + (string)this.priority
    }

    serialize(): string {
        var d = "0"
        if this.done {
            d = "1"
        }
        return (string)this.id + "|" + d + "|" + (string)this.priority + "|" + this.title
    }
}

class TodoList {
    var tasks: Vector<Task> = []
    var nextId: int = 1

    add(title: string, priority: int): Task {
        var t = new Task(this.nextId, title, priority)
        this.nextId += 1
        this.tasks.add(t)
        return t
    }

    find(id: int): Task {
        for t in this.tasks {
            if t.id == id {
                return t
            }
        }
        return nil
    }

    complete(id: int): bool {
        var t = this.find(id)
        if t == nil {
            return false
        }
        t.done = true
        return true
    }

    remove(id: int): bool {
        var i = 0
        while i < this.tasks.length {
            if this.tasks[i].id == id {
                this.tasks.remove(i)
                return true
            }
            i += 1
        }
        return false
    }

    pending(): Vector<Task> {
        var out: Vector<Task> = []
        for t in this.tasks {
            if !t.done {
                out.add(t)
            }
        }
        return out
    }

    /* 按优先级升序（P1 最高）排序副本 */
    sortedByPriority(): Vector<Task> {
        var out: Vector<Task> = []
        for t in this.tasks {
            out.add(t)
        }
        var i = 0
        while i < out.length {
            var best = i
            var j = i + 1
            while j < out.length {
                if out[j].priority < out[best].priority {
                    best = j
                }
                j += 1
            }
            if best != i {
                var tmp = out[i]
                out[i] = out[best]
                out[best] = tmp
            }
            i += 1
        }
        return out
    }

    dump(label: string): void {
        print(label + "（" + (string)this.tasks.length + " 项）")
        for t in this.sortedByPriority() {
            print("  " + t.text())
        }
    }

    save(path: string): void {
        var lines: Vector<string> = []
        for t in this.tasks {
            lines.add(t.serialize())
        }
        fs.file_write_lines_sync(path, lines)
    }

    load(path: string): void {
        this.tasks = []
        var lines = fs.file_read_lines_sync(path)
        var maxId = 0
        for line in lines {
            var cells = line.split("|")
            if cells.length < 4 {
                continue
            }
            var id = strconv.atoi(cells[0])
            var t = new Task(id, cells[3], strconv.atoi(cells[2]))
            if cells[1] == "1" {
                t.done = true
            }
            if id > maxId {
                maxId = id
            }
            this.tasks.add(t)
        }
        this.nextId = maxId + 1
    }
}

function main(): void {
    var list = new TodoList()
    list.add("写设计文档", 1)
    list.add("实现解析器", 1)
    list.add("补充测试", 2)
    list.add("整理示例", 3)
    list.dump("初始")

    print("完成 #2 " + (string)list.complete(2))
    print("完成 #99 " + (string)list.complete(99))
    print("删除 #4 " + (string)list.remove(4))
    list.dump("变更后")

    print("未完成 " + (string)list.pending().length)
    for t in list.pending() {
        print("  " + t.title)
    }

    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "todo.txt")
    list.save(path)
    print("保存行数 " + (string)fs.file_line_count_sync(path))

    var other = new TodoList()
    other.load(path)
    other.dump("重新加载")
    print("下一个 id " + (string)other.nextId)
}
