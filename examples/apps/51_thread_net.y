// 综合测试：多线程 + 互斥锁 + 信号量 + 事件 + TCP 回环


import "sync"
import "net"
import "thread"

var g_counter: int = 0
var g_mtx: sync.Mutex
var g_sem: sync.Semaphore
var g_evt: sync.SyncEvent
var g_server_ready: sync.SyncEvent
var g_echo: string = ""

function workerAdd(): void {
    var i = 0
    while i < 20000 {
        g_mtx.lock()
        g_counter = g_counter + 1
        g_mtx.unlock()
        i += 1
    }
    g_sem.post(1)
}

function serverThread(): void {
    var srv = net.Net.listen(8899, 4)
    if srv < 0 {
        print("listen failed")
        g_server_ready.set()
        return
    }
    g_server_ready.set()
    var c = net.Net.accept(srv)
    if c >= 0 {
        var got = net.Net.recv(c, 256)
        net.Net.send(c, "echo:" + got)
        net.Net.close(c)
    }
    net.Net.close(srv)
}

function main(): void {
    // --- 1) 互斥锁 + 4 个线程各加 20000 次
    g_mtx = new sync.Mutex()
    g_sem = new sync.Semaphore(0, 8)
    var hs: Vector<int> = []
    var t = 0
    while t < 4 {
        var h = thread.Thread.start(function(): void { workerAdd() })
        if h == 0 {
            print("thread start failed")
            return
        }
        hs.add(h)
        t += 1
    }
    // 用信号量等 4 个线程都结束
    t = 0
    while t < 4 {
        g_sem.wait()
        t += 1
    }
    t = 0
    while t < hs.length {
        thread.Thread.join(hs[t])
        t += 1
    }
    print("counter", g_counter)
    g_mtx.dispose()

    // --- 2) 事件：置位/等待/复位
    g_evt = new sync.SyncEvent(true, false)
    print("event before", g_evt.wait(0))
    g_evt.set()
    print("event after", g_evt.wait(0))
    g_evt.reset()
    print("event reset", g_evt.wait(0))
    g_evt.dispose()

    // --- 3) 线程 + TCP 回环：服务端线程 accept，主线程收发
    net.Net.startup()
    g_server_ready = new sync.SyncEvent(false, false)
    var sh = thread.Thread.start(function(): void { serverThread() })
    if sh == 0 {
        print("server thread failed")
        return
    }
    g_server_ready.wait(2000)
    thread.Thread.sleep(50)
    var cli = net.Net.connect("127.0.0.1", 8899)
    if cli < 0 {
        print("connect failed")
        thread.Thread.join(sh)
        return
    }
    net.Net.send(cli, "hello")
    g_echo = net.Net.recv(cli, 256)
    net.Net.close(cli)
    thread.Thread.join(sh)
    print("echo", g_echo)
    g_server_ready.dispose()
    print("done")
}
