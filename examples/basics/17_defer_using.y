// 17 defer 与 using：确定性清理（后进先出）
class FileHandle {
    var name: string = ""
    var closed: bool = false

    init(name: string) {
        this.name = name
        print("打开 " + this.name)
    }

    write(text: string): void {
        if this.closed {
            print("写入失败：已关闭")
            return
        }
        print("写入 " + this.name + "：" + text)
    }

    dispose(): void {
        this.closed = true
        print("关闭 " + this.name)
    }
}

class Mutex {
    var name: string = ""

    init(name: string) {
        this.name = name
        print("加锁 " + this.name)
    }

    unlock(): void {
        print("解锁 " + this.name)
    }
}

function work(): void {
    defer print("收尾 A（最后执行）")
    defer print("收尾 B")
    print("工作开始")
    print("工作中")
}

function guarded(): void {
    defer print("释放资源（即使提前 return 也执行）")
    print("进入 guarded")
    var i = 0
    while i < 3 {
        if i == 1 {
            print("提前返回")
            return
        }
        i += 1
    }
    print("不会到这里")
}

function main(): void {
    work()
    print("---")
    guarded()

    print("--- using 自动释放 ---")
    using f = new FileHandle("config.txt") {
        f.write("端口=8080")
        f.write("主机=localhost")
    }

    using m = new Mutex("全局") {
        print("临界区代码")
        using inner = new FileHandle("inner.log") {
            inner.write("嵌套资源")
        }
        print("内层已释放")
    }
    print("全部结束")
}
