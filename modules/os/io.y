// ============================================================================
// YI 标准库 —— os/io：标准输入 / 输出 / 错误的文件描述符封装
//
// 平台层只提供字节级读写 `read(fd, buf, n)` / `write(fd, buf, n)`（见
// plat_<os>.y），fd 约定：-10 = 标准输入，-11 = 标准输出，-12 = 标准错误。
//
// 两层接口：
//   * write_stdout(s) / write_stderr(s)   字符串直接落盘，运行时与标准库统一入口；
//     它们不走 Stdio 对象，启动早期（全局初始化之前）输出 OOM/panic 也安全。
//   * Stdio / stdin / stdout / stderr     面向使用者的对象封装：read/write 收
//     byte[]，writeString 收字符串，返回值是实际读写的字节数。
// ============================================================================

export function write_stdout(s: string): void {
    if s == nil {
        return
    }
    write(-11, *((Ptr<int>)((int)s + 48)), *((Ptr<int>)((int)s + 32)))
}

export function write_stderr(s: string): void {
    if s == nil {
        return
    }
    write(-12, *((Ptr<int>)((int)s + 48)), *((Ptr<int>)((int)s + 32)))
}

/* ---------------------------------------------------------------- Stdio */

export class Stdio {
    var fd: int

    init(fd: int) {
        this.fd = fd
    }

    /* 按数组容量读：最多写入 b.cap 字节，读完后把 b 的长度改成实际读到的字节数。
     * 返回实际读到的字节数（0 = EOF，负数 = 出错）。 */
    read(b: byte[]): int {
        if b == nil {
            return 0
        }
        var cap = *((Ptr<int>)((int)b + 40))
        if cap <= 0 {
            return 0
        }
        var got = read(this.fd, *((Ptr<int>)((int)b + 48)), cap)
        if got > 0 {
            *((Ptr<int>)((int)b + 32)) = got
        }
        return got
    }

    /* 写出整个字节数组：返回实际写出的字节数 */
    write(b: byte[]): int {
        if b == nil || b.length <= 0 {
            return 0
        }
        return write(this.fd, *((Ptr<int>)((int)b + 48)), b.length)
    }

    /* 写字符串（按数据指针 + 字节长度写出，不复制） */
    writeString(s: string): int {
        if s == nil {
            return 0
        }
        return write(this.fd, *((Ptr<int>)((int)s + 48)), *((Ptr<int>)((int)s + 32)))
    }
}

export const stdin: Stdio = new Stdio(-10)
export const stdout: Stdio = new Stdio(-11)
export const stderr: Stdio = new Stdio(-12)
