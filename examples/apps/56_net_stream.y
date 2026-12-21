// 56 网络流：NetStream（TCP 连接的字节流）
//   服务端：accept → NetStream → 按行读请求 → BufferedWriter 写回
//   客户端：net.NetStream.connect → 分批写出 → 按行读回（含 3000 字节大块）
// 需要多线程（Windows 线程库），因此与 51 一样不进入跨平台回归。


import "sync"
import "net"
import "thread"

var g_ready: sync.SyncEvent
var g_port: int = 8903
var g_srvErr: string = ""

function serverThread(): void {
    var l = net.Net.listen(g_port, 4)
    if l < 0 {
        g_srvErr = "listen failed"
        g_ready.set()
        return
    }
    g_ready.set()
    var c = net.Net.accept(l)
    if c >= 0 {
        var st = net.Net.stream(c)
        var line = net.net_stream_read_line(st)
        var big = ""
        var i = 0
        while i < 300 {
            big = big + "0123456789"
            i += 1
        }
        var w = new BufferedWriter(st, 64)
        stream_write_text(w, "echo:" + line + "\n")
        stream_write_text(w, "len:" + (string)line.length + "\n")
        stream_write_text(w, "big:" + (string)big.length + "\n")
        stream_write_text(w, big + "\n")
        w.flush()
        w.close()
    }
    net.Net.close(l)
}

function main(): void {
    net.Net.startup()
    g_ready = new sync.SyncEvent(false, false)
    var sh = thread.Thread.start(function(): void { serverThread() })
    if sh == 0 {
        print("server thread failed")
        return
    }
    g_ready.wait(2000)
    thread.Thread.sleep(50)
    if g_srvErr.length > 0 {
        print(g_srvErr)
        thread.Thread.join(sh)
        return
    }

    /* --- 连接流：请求分两批写（跨 flush 边界），响应按行读回 */
    var st = net.NetStream.connect("127.0.0.1", g_port)
    print("connected " + (string)st.isOpen())
    if !st.isOpen() {
        thread.Thread.join(sh)
        return
    }
    var w = new BufferedWriter(st, 8)
    stream_write_text(w, "hello")
    stream_write_text(w, "-stream\n")
    w.flush()
    print("request sent")

    print("reply1 " + net.net_stream_read_line(st))
    print("reply2 " + net.net_stream_read_line(st))
    var head = net.net_stream_read_line(st)
    print("reply3 " + head)
    var payload = stream_read_line(st)
    print("payload " + (string)payload.length + " " + payload.substring(0, 10))
    st.close()
    print("phase1 closed")
    thread.Thread.join(sh)

    /* --- 便捷接口（内部同样是流）：net.Net.send / net.Net.recv + 读流 */
    g_ready = new sync.SyncEvent(false, false)
    g_srvErr = ""
    var sh2 = thread.Thread.start(function(): void { serverThread() })
    if sh2 == 0 {
        print("server thread2 failed")
        return
    }
    g_ready.wait(2000)
    thread.Thread.sleep(50)
    if g_srvErr.length > 0 {
        print(g_srvErr)
        thread.Thread.join(sh2)
        return
    }
    var c = net.Net.connect("127.0.0.1", g_port)
    if c >= 0 {
        net.Net.send(c, "conv" + "\n")
        var rs = net.Net.stream(c)
        print("conv1 " + net.net_stream_read_line(rs))
        print("conv2 " + net.net_stream_read_line(rs))
        rs.close()
    }
    thread.Thread.join(sh2)
    print("done")
}
