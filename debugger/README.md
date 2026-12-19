# debugger —— YI 调试器（`ydb` 前端 + `ydbd` 远程代理）

`debugger/` 用 YI 语言实现了一个轻量调试器，两种工作方式：

| 程序 | 程序入口 | 作用 |
| --- | --- | --- |
| `bin/ydb.exe`（`ydb`） | [yidbg.y](yidbg.y) | 调试器前端：命令行交互、断点、寄存器、栈回溯、内存查看 |
| `bin/ydbd.exe`（`ydbd`） | [yidbgd.y](yidbgd.y) | 远端调试代理（gdbserver 风格）：在被调试机器上启动目标，经 TCP 文本协议供前端驱动 |

```
本地调试：  ydb 目标.exe [参数...]                    后端 = dbg_local_windows.y / dbg_local_linux.y
远程调试：  ydb --remote 127.0.0.1:9000 目标.exe      后端 = dbg_remote.y（TCP）
                ▲ TCP 文本行协议
            ydbd 9000            ── 在目标机器启动并控制被调试进程
```

## 一、构建

```bash
bash debugger/build.sh            # 本机平台 → bin/ydb(.exe) + bin/ydbd(.exe)
bash debugger/build.sh linux      # 交叉编译 → bin/ydb-linux + bin/ydbd-linux
bash debugger/build.sh windows    # 显式构建 Windows 版
bash build.sh                     # 根目录一键构建（编译器 + 调试器）
```

`build.sh` 里真实执行的编译命令（便于手工复现）：

```bash
bin/y.exe debugger/yidbg.y \
    debugger/dbg_sym.y debugger/dbg_backend.y debugger/dbg_remote.y \
    debugger/dbg_local_windows.y \
    modules/stream/stream.y modules/stream/buffered_stream.y \
    modules/net/net.y modules/net/net_stream.y modules/net/net_windows.y \
    -o bin/ydb.exe
```

调试器依赖：`stream`（缓冲读入）、`net`（远程调试的 TCP 通道）。
平台后端按文件后缀选择：`dbg_local_windows.y`（Win32 调试 API）、
`dbg_local_linux.y`（ptrace）。

## 二、用法

```bash
# 1) 本地调试（需要编译器生成的 .dbg 符号文件）
bin/y.exe examples/apps/35_rpn.y -o out/rpn.exe      # 同时产出 out/rpn.dbg
bin/ydb.exe out/rpn.exe

# 2) 远程调试：目标机器上先起代理，再在本机连过去（.dbg 需放到本机同目录）
bin/ydbd.exe 9000
bin/ydb.exe --remote 127.0.0.1:9000 out/rpn.exe
```

交互命令（`(yidbg)` 提示符）：

| 命令 | 说明 |
| --- | --- |
| `b <符号\|0x地址>` | 下断点（符号来自 `.dbg`；也可直接给虚拟地址） |
| `bl` / `bd <序号>` | 列出断点 / 删除断点 |
| `c` / `continue` | 继续运行（停在断点、异常或退出） |
| `s` / `step` / `n` | 单步（一次指令） |
| `r` / `regs` | 打印 rip/rsp/rbp/rax…r15 |
| `bt` | 栈回溯（返回地址链，最多 20 层，符号化显示） |
| `x <符号\|0x地址> [n]` | 按 8 字节字打印 n 个字 |
| `q` / `quit` | 结束目标并退出 |
| `h` | 帮助 |

启动后会先打印符号数量/后端类型，再在入口断点处停下：

```
[yidbg] 符号 12 个；后端 windows
[yidbg] 已启动（windows），当前 _YI_F_main
```

## 三、结构

```
yidbg.y          前端：命令解析、符号化显示、栈回溯         ┐
yidbgd.y         远程代理：接受连接、转发请求/事件           │ 平台无关
dbg_sym.y        .dbg 解析 + 文本/十六进制工具              ┘
dbg_backend.y    be_* 统一入口：按 g_remote 分派 ─┬─ dbg_remote.y      rbe_*：TCP 文本协议客户端
                                                  └─ dbg_local_*.y     lbe_*：本地调试后端
```

| 文件 | 职责 |
| --- | --- |
| [yidbg.y](yidbg.y) | 前端主循环、命令分派、寄存器/回溯/内存显示 |
| [yidbgd.y](yidbgd.y) | 代理主循环：`S` 启动目标、把本地事件转成 `EV` 行 |
| [dbg_backend.y](dbg_backend.y) | `beStart/beContinue/beStep/beRegs/beRead/beWrite/beBreak/beBt/beRip/...` 统一入口 |
| [dbg_sym.y](dbg_sym.y) | 加载 `.dbg`（IMAGEBASE/FILE/SYM/LINE），地址 → `函数+偏移` 符号化 |
| [dbg_remote.y](dbg_remote.y) | 远程后端：握手 + 逐行请求/应答 |
| [dbg_local_windows.y](dbg_local_windows.y) | Windows 本地后端：`CreateProcessA` / `WaitForDebugEvent` / `GetThreadContext` / 软件断点（`0xCC`） |
| [dbg_local_linux.y](dbg_local_linux.y) | Linux 本地后端：`ptrace`（`PTRACE_PEEKDATA/POKEDATA/GETREGS/...`） |
| [y.mod](y.mod) | 前端工程说明（`entry: yidbg.y`，输出 `../bin/ydb.exe`） |
| [build.sh](build.sh) | 构建 ydb / ydbd（本机或 `linux` 交叉） |

后端事件统一成字符串：

```
"stop"               停在断点或初始断点
"exit <code>"        进程退出
"exc <code> <addr>"  异常（前端负责符号化并打印回溯）
```

## 四、`.dbg` 符号文件

编译器在写出可执行文件时同时写出 `<目标>.dbg`（文本，按目标机器字宽与基址寻址）：

```
# YI DEBUG 1
IMAGEBASE 0x140000000
FILE 0 examples/apps/35_rpn.y
SYM 0x1400012a0 _YI_F_main
LINE 0x1400012a0 0 41
LINE 0x1400012b4 0 42
```

- `SYM` 是函数级符号（断点按它解析）；
- `LINE` 是地址 → 源文件/行号映射（当前用于 `bt` 的辅助显示，尚无源码列表窗口）；
- 没有 `.dbg` 时前端仍可工作，只是只能按 `0x` 地址下断点/查看。

## 五、远程协议（ydbd ↔ ydb）

TCP，一行一请求、一行一应答（`\n` 结尾）。连接建立后服务端先发
`OK ydbd <版本>` 作为握手。

| 请求 | 应答 | 说明 |
| --- | --- | --- |
| `S <路径>\|<参数>` | `OK <pid> <imageBase> <符号数>` | 启动目标并加载 `.dbg` |
| `C` / `N` | `EV stop <rip>` / `EV exit <code>` / `EV exc <sig> <rip>` | 继续 / 单步 |
| `R` | `OK <rip rsp rbp rax rbx rcx rdx rsi rdi r8..r15>` | 读寄存器 |
| `M <addr> <n>` | `OK <hex 字节串>` | 读内存 |
| `W <addr> <hex>` | `OK` | 写内存 |
| `B <addr> <0\|1>` | `OK` | 断点开关（软件断点 `0xCC`） |
| `T <n>` | `OK <addr,addr,...>` | 栈回溯 |
| `K` / `Q` | `OK` | 终止目标 / 断开 |

前端在远程模式下使用同一套 `be_*` 接口，因此本地/远程的交互完全一致。

## 六、限制

- 只有 x86-64 后端（寄存器名、断点、回溯都是 x64 约定）；
- 断点是单字节 `0xCC`，对只读代码段需要先改页保护（Windows 后端已处理，
  Linux 后端用 `PTRACE_POKEDATA`）；
- 没有源码级单步、条件断点、watchpoint、多线程切换；
- `.dbg` 的 `LINE` 只覆盖部分函数（代码生成里带 `src` 信息的节点）；
- `ydbd` 不做鉴权（仅限本机/可信网络使用）。
