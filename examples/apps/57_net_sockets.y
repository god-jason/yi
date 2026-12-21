// 57 网络传输层：TCP 监听/连接、UDP 数据报、Unix 域套接字（本机回环）
// 每种方式都用「服务端线程 + 主线程客户端」验证一次收发。


import "net"
import "fs"
import "thread"

var g_tcp: net.TcpListener
var g_udp: net.UdpSocket
var g_unix: net.UnixListener
var g_udp_seen: string = ""
var g_unix_path: string = ""

function tcpServer(): void {
    var st = g_tcp.acceptSync()
    if st == nil {
        return
    }
    var line = net.net_stream_read_line(st)
    net.net_stream_write_text(st, "tcp:" + line + "\n")
    st.close()
}

function udpServer(): void {
    var p = g_udp.recv(1024)
    if p == nil {
        return
    }
    g_udp_seen = p.host + "|" + p.text() + "|" + (string)p.size()
    g_udp.sendTo(p.host, p.port, "udp:" + p.text())
}

function clientServer(l: net.TcpListener): void {
    var st = l.acceptSync()
    if st == nil {
        return
    }
    var line = net.net_stream_read_line(st)
    net.net_stream_write_text(st, "client:" + line + "\n")
    st.close()
}

function unixServer(): void {
    var st = g_unix.acceptSync()
    if st == nil {
        return
    }
    var line = net.net_stream_read_line(st)
    net.net_stream_write_text(st, "unix:" + line + "\n")
    st.close()
}

function main(): void {
    /* --- 1) TCP：监听 0 端口（系统分配），线程里 accept，主线程连接收发 */
    g_tcp = new net.TcpListener(0, 4)
    print("tcp listen " + (string)g_tcp.isOpen())
    var tcpPort = g_tcp.port()
    print("tcp port allocated " + (string)(tcpPort > 0))
    var th = thread.Thread.start(function(): void { tcpServer() })
    var cli = net.tcp_connect_sync("127.0.0.1", tcpPort)
    print("tcp connected " + (string)(cli != nil))
    if cli != nil {
        net.net_stream_write_text(cli, "ping\n")
        print("tcp reply " + net.net_stream_read_line(cli))
        cli.close()
    }
    thread.Thread.join(th)
    g_tcp.close()
    print("tcp listener closed " + (string)!g_tcp.isOpen())

    /* --- 1b) TCPClient：面向对象客户端 */
    var l2 = new net.TcpListener(0, 4)
    var th2 = thread.Thread.start(function(): void { clientServer(l2) })
    var cst = new TCPClient("127.0.0.1", l2.port())
    print("client connected " + (string)cst.isOpen())
    cst.writeText("hello\n")
    print("client reply " + cst.readLine())
    cst.close()
    thread.Thread.join(th2)
    l2.close()
    print("client closed " + (string)!cst.isOpen())

    /* --- 2) UDP：服务端回显，客户端收到来源地址与端口 */
    g_udp = new net.UdpSocket("0.0.0.0", 0)
    print("udp open " + (string)g_udp.isOpen())
    var udpPort = g_udp.localPort()
    print("udp port allocated " + (string)(udpPort > 0))
    var uh = thread.Thread.start(function(): void { udpServer() })
    var peer = new net.UdpSocket("0.0.0.0", 0)
    peer.sendTo("127.0.0.1", udpPort, "hello")
    var reply = peer.recv(1024)
    thread.Thread.join(uh)
    if reply != nil {
        print("udp reply " + reply.text())
        print("udp reply host " + reply.host)
    }
    print("udp seen " + g_udp_seen)
    peer.close()
    g_udp.close()

    /* --- 3) Unix 域套接字：路径通信，close 时删除套接字文件 */
    g_unix_path = "examples/build/57_unix.sock"
    g_unix = new net.UnixListener(g_unix_path, 4)
    print("unix listen " + (string)g_unix.isOpen())
    var xh = thread.Thread.start(function(): void { unixServer() })
    var us = net.unix_connect_sync(g_unix_path)
    print("unix connected " + (string)(us != nil))
    if us != nil {
        net.net_stream_write_text(us, "ping\n")
        print("unix reply " + net.net_stream_read_line(us))
        us.close()
    }
    thread.Thread.join(xh)
    g_unix.close()
    print("unix socket file removed " + (string)!fs.file_exists_sync(g_unix_path))
    print("done")
}
