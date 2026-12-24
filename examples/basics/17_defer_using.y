// 17 资源清理：defer/using 已删除，改由 ARC + deinit 自动完成
//
// 语言不再提供 defer / using：局部对象离开作用域时由引用计数调用 deinit，
// 需要"作用域结束即关闭"的资源，把关闭逻辑写进 deinit（或显式调用 close）。

class FileHandle {
    var name: string = ""
    var closed: bool = false

    init(name: string) {
        this.name = name
        print("打开 " + this.name)
    }

    write(text: string) {
        if this.closed {
            print("写入失败：已关闭")
            return
        }
        print("写入 " + this.name + "：" + text)
    }

    close() {
        if this.closed {
            return
        }
        this.closed = true
        print("关闭 " + this.name)
    }

    /* 析构：引用计数归零前自动调用，等价于原来的 using 清理 */
    deinit() {
        this.close()
    }
}

class Mutex {
    var name: string = ""

    init(name: string) {
        this.name = name
        print("加锁 " + this.name)
    }

    unlock() {
        print("解锁 " + this.name)
    }

    deinit() {
        this.unlock()
    }
}

/* 显式关闭：与 defer 等效，只是把顺序写在代码里 */
function work() {
    print("工作开始")
    var tmp = new FileHandle("tmp.log")
    tmp.write("第一阶段")
    tmp.close()
    print("工作中")
    tmp.write("第二阶段")
}

/* 提前返回也会触发 deinit（作用域结束即释放） */
function guarded() {
    var guard = new Mutex("守卫")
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

/* 作用域块结束 → 引用计数归零 → deinit 自动关闭 */
function scoped() {
    var f = new FileHandle("config.txt")
    f.write("端口=8080")
    f.write("主机=localhost")
    print("作用域即将结束")
}

function main() {
    work()
    print("---")
    guarded()
    print("---")

    scoped()
    print("--- ARC 自动释放 ---")

    var outer = new Mutex("全局")
    print("临界区代码")
    var inner = new FileHandle("inner.log")
    inner.write("嵌套资源")
    print("全部结束")
}
