// echo_server：TCP 回显服务器
//
// 监听一个端口，把每条连接收到的字节原样写回；启动后最多运行 60 秒，
// 到时自动退出（即使没有任何客户端连接，进程也不会一直挂着）。
//
// 用法：
//   ./bin/y.exe run examples/echo_server.y            # 默认端口 7000
//   ./bin/y.exe run examples/echo_server.y -- 9000    # 指定端口
//
// 另开一个终端连上去，输入什么就回什么：
//   nc 127.0.0.1 7000

import "os"
import "net"
import "bytes"
import "thread"
import "strconv"

/* 服务最多运行的秒数 */
const MAX_SECONDS = 60
/* 每次读写用的缓冲区大小 */
const CHUNK = 4096

/* 回显一条连接：读到对端关闭为止（read 返回 0），再关闭连接 */
function echoLoop(st: net.NetStream): void {
    var buf = bytes.empty(CHUNK)
    while true {
        var n = st.read(buf)
        if n <= 0 {
            break
        }
        var out = bytes.slice(buf, 0, n)
        if st.write(out) < 0 {
            break
        }
    }
    st.close()
}

function main(): void {
    var port = 7000
    if os.argc() > 1 {
        var p = strconv.atoi(os.argv(1))
        if p > 0 {
            port = p
        }
    }
    var l = new net.TcpListener(port, 16)
    if !l.isOpen() {
        print("echo-server: 无法监听端口 " + (string)port)
        return
    }
    print("echo-server: 监听 127.0.0.1:" + (string)l.port() + "，最多运行 " +
          (string)MAX_SECONDS + " 秒")

    /* 看门狗：到点直接退出进程（主线程此刻可能正阻塞在 accept 上） */
    thread.Thread.start(function(): void {
        os.sleep(MAX_SECONDS * 1000)
        print("echo-server: 已到 " + (string)MAX_SECONDS + " 秒上限，退出")
        os.exit(0)
    })

    while true {
        var st = l.acceptSync()
        if st == nil {
            break
        }
        print("echo-server: 收到连接")
        echoLoop(st)
        print("echo-server: 连接已关闭，继续等待")
    }
    l.close()
}
