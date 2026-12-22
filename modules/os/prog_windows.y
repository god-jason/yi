// ============================================================================
// YI 标准库 —— os/prog（Windows）
//
// 入口桩调用 plat_args()：解析 GetCommandLineA 并把 argc/argv 写进运行时全局，
// 返回 {argc, argv} 指针（自研入口桩不经过 C 运行时启动代码）。
// 缓冲区按"超长命令行"预留：编译器一次会收到几十个源文件路径，
// 以前 4096/512/62 的上限会截断参数（表现为 "-o 需要文件名"）。
// ============================================================================

extern function GetCommandLineA(): int

export function plat_args(): int {
    var cap = 65536
    var buf = rt_alloc(cap)
    var argv = rt_alloc(8192)
    var cmd = GetCommandLineA()
    var i = 0
    var k = 0
    while k < cap - 1 {
        var c = *((Ptr<byte>)((int)cmd + i))
        if c == 0 {
            break
        }
        *((Ptr<byte>)((int)buf + k)) = c
        i += 1
        k += 1
    }
    *((Ptr<byte>)((int)buf + k)) = 0
    var n = 0
    i = 0
    while n < 1024 {
        while 1 == 1 {
            var cc = *((Ptr<byte>)((int)buf + i))
            if cc == ' ' || cc == '\t' {
                i += 1
            } else {
                break
            }
        }
        if *((Ptr<byte>)((int)buf + i)) == 0 {
            break
        }
        var start = i
        if *((Ptr<byte>)((int)buf + i)) == '"' {
            i += 1
            start = i
            while 1 == 1 {
                var cq = *((Ptr<byte>)((int)buf + i))
                if cq == 0 || cq == '"' {
                    break
                }
                i += 1
            }
        } else {
            while 1 == 1 {
                var cs = *((Ptr<byte>)((int)buf + i))
                if cs == 0 || cs == ' ' || cs == '\t' {
                    break
                }
                i += 1
            }
        }
        *((Ptr<int>)((int)argv + (n * 8))) = buf + start
        n += 1
        if *((Ptr<byte>)((int)buf + i)) != 0 {
            *((Ptr<byte>)((int)buf + i)) = 0
            i += 1
        }
    }
    *((Ptr<int>)((int)argv + (n * 8))) = 0
    g_argc = n
    g_argv = argv
    var pair = rt_alloc(16)
    *((Ptr<int>)((int)pair + 0)) = n
    *((Ptr<int>)((int)pair + 8)) = argv
    return pair
}
