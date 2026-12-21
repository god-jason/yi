// ============================================================================
// YI 标准库 —— fs/fs_linux
//
// 原始文件操作（Linux / 原始系统调用，不链接 libc），供 fs.y 封装：
//   fs_open/fs_close/fs_read/fs_write/fs_seek/fs_flush
//   fs_exists/fs_remove/fs_rename/fs_size/fs_list/fs_mkdir
// 句柄是内核 fd（< 0 表示无效）；目录遍历用 getdents64（217），
// linux_dirent64 的 d_reclen 在偏移 16、d_name 在偏移 19。
// ============================================================================

/* 打开模式串 → open flags（按首字符与是否含 '+'）：w/a 默认带 O_CREAT */
function fs_mode_flags(mode: string): int {
    var n = mode.length
    var d = mode.cstr()
    var c = 0
    if n > 0 {
        c = rt_mem_load8(d, 0)
    }
    var plus = 0
    var i = 0
    while i < n {
        if rt_mem_load8(d, i) == '+' {
            plus = 1
        }
        i += 1
    }
    if c == 'w' {
        /* 'w'：O_RDWR/O_WRONLY | O_CREAT | O_TRUNC */
        if plus == 1 {
            return 578
        }
        return 577
    }
    if c == 'a' {
        /* 'a'：O_RDWR/O_WRONLY | O_CREAT | O_APPEND */
        if plus == 1 {
            return 1090
        }
        return 1089
    }
    if plus == 1 {
        return 2
    }
    return 0
}

/* 打开：失败返回 -1 */
export function fs_open(path: string, mode: string): int {
    return rt_sys_call(2, path.cstr(), fs_mode_flags(mode), 420, 0, 0, 0)
}

export function fs_close(h: int): int {
    if h < 0 {
        return -1
    }
    return rt_sys_call(3, h, 0, 0, 0, 0, 0)
}

export function fs_read(h: int, buf: int, n: int): int {
    if h < 0 || n <= 0 {
        return -1
    }
    return rt_sys_call(0, h, buf, n, 0, 0, 0)
}

export function fs_write(h: int, buf: int, n: int): int {
    if h < 0 || n <= 0 {
        return -1
    }
    var done = 0
    while done < n {
        var k = rt_sys_call(1, h, buf + done, n - done, 0, 0, 0)
        if k <= 0 {
            break
        }
        done = done + k
    }
    return done
}

export function fs_seek(h: int, off: int, whence: int): int {
    if h < 0 {
        return -1
    }
    return rt_sys_call(8, h, off, whence, 0, 0, 0)
}

export function fs_flush(h: int): int {
    /* 系统调用直接写内核，没有用户态缓冲 */
    return 0
}

export function fs_exists(path: string): int {
    var fd = fs_open(path, "rb")
    if fd < 0 {
        return 0
    }
    fs_close(fd)
    return 1
}

export function fs_remove(path: string): int {
    if rt_sys_call(87, path.cstr(), 0, 0, 0, 0, 0) == 0 {
        return 1
    }
    return 0
}

export function fs_rename(src: string, dst: string): int {
    if rt_sys_call(82, src.cstr(), dst.cstr(), 0, 0, 0, 0) == 0 {
        return 1
    }
    return 0
}

export function fs_size(path: string): int {
    var fd = fs_open(path, "rb")
    if fd < 0 {
        return -1
    }
    var n = rt_sys_call(8, fd, 0, 2, 0, 0, 0)
    fs_close(fd)
    return n
}

/* 列目录：返回以 "\n" 分隔的文件名（跳过 "." 与 ".."）；不可读返回 "" */
export function fs_list(path: string): string {
    var fd = rt_sys_call(2, path.cstr(), 65536, 0, 0, 0, 0)   /* O_RDONLY|O_DIRECTORY */
    if fd < 0 {
        return ""
    }
    var out = new Buffer()
    var buf = rt_alloc(4096)
    var first = 1
    var more = 1
    while more != 0 {
        var n = rt_sys_call(217, fd, buf, 4096, 0, 0, 0)
        if n <= 0 {
            more = 0
        } else {
            var off = 0
            while off < n {
                var reclen = (rt_mem_load8(buf, off + 16) & 255) +
                             ((rt_mem_load8(buf, off + 17) & 255) << 8)
                var np = buf + off + 19
                var nl = 0
                while rt_mem_load8(np, nl) != 0 {
                    nl += 1
                }
                var dotOne = nl == 1 && rt_mem_load8(np, 0) == '.'
                var dotTwo = nl == 2 && rt_mem_load8(np, 0) == '.' && rt_mem_load8(np, 1) == '.'
                if nl > 0 && !dotOne && !dotTwo {
                    if first == 0 {
                        out.writeUint8(10)
                    }
                    var k = 0
                    while k < nl {
                        out.writeUint8(rt_mem_load8(np, k))
                        k += 1
                    }
                    first = 0
                }
                off += reclen
            }
        }
    }
    fs_close(fd)
    return out.text()
}

/* 创建目录（不递归），成功返回 1 */
export function fs_mkdir(path: string): int {
    if rt_sys_call(83, path.cstr(), 493, 0, 0, 0, 0) == 0 {
        return 1
    }
    return 0
}
