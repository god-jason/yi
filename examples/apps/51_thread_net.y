// 综合测试：多线程 + 互斥锁 + 信号量 + 事件 + TCP 回环
var g_counter: int = 0
var g_mtx: Mutex
var g_sem: Semaphore
var g_evt: SyncEvent
var g_server_ready: SyncEvent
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
    var srv = Net.listen(8899, 4)
    if srv < 0 {
        print("listen failed")
        g_server_ready.set()
        return
    }
    g_server_ready.set()
    var c = Net.accept(srv)
    if c >= 0 {
        var got = Net.recv(c, 256)
        Net.send(c, "echo:" + got)
        Net.close(c)
    }
    Net.close(srv)
}

function main(): void {
    // --- 1) 互斥锁 + 4 个线程各加 20000 次
    g_mtx = new Mutex()
    g_sem = new Semaphore(0, 8)
    var hs: Vector<int> = []
    var t = 0
    while t < 4 {
        var h = Thread.start(function(): void { workerAdd() })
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
        Thread.join(hs[t])
        t += 1
    }
    print("counter", g_counter)
    g_mtx.dispose()

    // --- 2) 事件：置位/等待/复位
    g_evt = new SyncEvent(true, false)
    print("event before", g_evt.wait(0))
    g_evt.set()
    print("event after", g_evt.wait(0))
    g_evt.reset()
    print("event reset", g_evt.wait(0))
    g_evt.dispose()

    // --- 3) 线程 + TCP 回环：服务端线程 accept，主线程收发
    Net.startup()
    g_server_ready = new SyncEvent(false, false)
    var sh = Thread.start(function(): void { serverThread() })
    if sh == 0 {
        print("server thread failed")
        return
    }
    g_server_ready.wait(2000)
    Thread.sleep(50)
    var cli = Net.connect("127.0.0.1", 8899)
    if cli < 0 {
        print("connect failed")
        Thread.join(sh)
        return
    }
    Net.send(cli, "hello")
    g_echo = Net.recv(cli, 256)
    Net.close(cli)
    Thread.join(sh)
    print("echo", g_echo)
    g_server_ready.dispose()
    print("done")
}
