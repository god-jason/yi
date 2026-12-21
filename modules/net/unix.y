// ============================================================================
// YI 标准库 —— net/unix
//
// Unix 域套接字（本机进程间通信），数据收发同样走 NetStream。
// Windows 10 1803+ 与 Linux 都支持；裸机（net_none.y）下创建必失败。
//
//   var l = new UnixListener("demo.sock", 8)
//   if l.isOpen() {
//       ... 另一个线程 unix_connect("demo.sock") ...
//       var st = l.accept()
//       st.write(buf) / st.read(buf)
//       st.close()
//   }
//   l.close()                    // 关闭并删除套接字文件
//
//   var st = unix_connect("demo.sock")     // 失败返回 nil
//
// sockaddr_un = u16 family(AF_UNIX=1) + 108 字节路径，平台布局一致。
// ============================================================================

import "fs"
export class UnixListener {
    var s: int = -1
    var closed: bool = false
    var path: string = ""

    init(path: string, backlog: int) {
        this.path = path
        /* 上次异常退出可能留下孤立的套接字文件，先尝试删掉 */
        if fs.file_exists(path) != 0 {
            fs.file_remove(path)
        }
        this.s = net_unix_listen(path, backlog)
    }

    isOpen(): bool {
        return !this.closed && this.s >= 0
    }

    /* 等待一个连接（异步）；失败返回 nil */
    async accept(): NetStream {
        return this.acceptSync()
    }

    /* 阻塞等待一个连接（同步）；失败返回 nil */
    acceptSync(): NetStream {
        if !this.isOpen() {
            return nil
        }
        var c = net_accept(this.s)
        if c < 0 {
            return nil
        }
        return new NetStream(c)
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        if this.s >= 0 {
            net_close(this.s)
        }
        this.s = -1
        if this.path.length > 0 && fs.file_exists(this.path) != 0 {
            fs.file_remove(this.path)
        }
    }
}

/* 监听 Unix 域路径，失败时返回 isOpen() 为 false 的监听器 */
export function unix_listen(path: string, backlog: int): UnixListener {
    return new UnixListener(path, backlog)
}

/* 连接 Unix 域路径（异步），失败返回 nil */
export async function unix_connect(path: string): NetStream {
    return unix_connect_sync(path)
}

/* 连接 Unix 域路径（同步），失败返回 nil */
export function unix_connect_sync(path: string): NetStream {
    var s = net_unix_connect(path)
    if s < 0 {
        return nil
    }
    return new NetStream(s)
}
