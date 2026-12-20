# YI 语言调试器 v1.0

本文描述 YI 调试器的**内部设计**。语言规范见 [YI语言设计文档v1.0.md](YI语言设计文档v1.0.md)，
编译器见 [YI语言编译器v1.0.md](YI语言编译器v1.0.md)。

YI 调试器由 YI 语言实现（`debugger/*.y`），支持**本地调试**与经代理的**远程调试**。
仅支持 x86-64 目标。

---

## 1. 整体架构

```
yidbg（调试器前端，CLI）
   ↓ be_* 统一接口
dbg_backend.y（分发层）
   ├── 本地：lbe_*（dbg_local_windows.y / dbg_local_linux.y）
   └── 远程：rbe_*（dbg_remote.y，TCP 客户端）
                           ↑
yidbgd（远程调试代理，服务端）
   ↓ 本地后端 lbe_*
   被调试进程
```

| 文件 | 职责 |
| --- | --- |
| `yidbg.y` | 前端：参数解析、命令主循环、断点表、显示 |
| `dbg_backend.y` | 分发层：`be_*` 按 `g_remote` 选择本地/远程 |
| `dbg_local_windows.y` | Windows 本地后端（Win32 Debug API） |
| `dbg_local_linux.y` | Linux 本地后端（ptrace） |
| `dbg_remote.y` | 远程后端客户端（TCP） |
| `yidbgd.y` | 远程调试代理（服务端） |
| `dbg_sym.y` | 符号表加载（`.dbg`）、地址符号化、解析工具 |

---

## 2. 构建

```bash
bash debugger/build.sh            # 构建 ydb.exe + ydbd.exe
# 或
cd debugger && ../../bin/y.exe    # 按 y.mod 构建 ../bin/ydb.exe
```

产物：`bin/ydb.exe`（前端）、`bin/ydbd.exe`（远程代理）。

---

## 3. 使用

### 3.1 本地调试

```bash
yidbg <目标> [参数...]
```

Windows 走 Debug API，Linux 走 ptrace。

### 3.2 远程调试

```bash
# 目标机（运行被调试程序）
ydbd <端口>

# 本机（运行调试器）
yidbg --remote <host:port> [目标] [参数...]
```

远程调试时请把 `<目标>.dbg` 一并放到本机。

---

## 4. 命令

| 命令 | 说明 |
| --- | --- |
| `b <符号\|0x地址>` | 设置断点 |
| `bl` | 列出断点 |
| `bd <序号>` | 删除断点 |
| `c` | 继续 |
| `s` | 单步 |
| `r` | 读寄存器 |
| `bt` | 栈回溯 |
| `x <地址\|符号> [n]` | 查看内存 |
| `q` | 退出 |
| `h` | 帮助 |

符号来自 `<目标>.dbg`；没有 `.dbg` 时只能按 `0x` 地址下断点/查看。

---

## 5. 远程协议

TCP，一行一请求、一行一应答（`\n` 结尾）。连接建立后服务端先发
`OK ydbd <版本>` 作为握手。

| 请求 | 应答 | 说明 |
| --- | --- | --- |
| `S <路径>\|<参数>` | `OK <pid> <imageBase> <符号数>` | 启动目标并加载 `.dbg` |
| `C` / `N` | `EV stop <rip>` / `EV exit <code>` / `EV exc <sig> <rip>` | 继续 / 单步 |
| `R` | `OK <rip rsp rbp rax rbx rcx rdx rsi rdi r8..r15>` | 读寄存器 |
| `M <addr> <n>` | `OK <hex 字节串>` | 读内存 |
| `W <addr> <hex>` | `OK` | 写内存 |
| `B <addr> <0\|1>` | `OK` | 断点开关 |
| `T <n>` | `OK <addr,addr,...>` | 栈回溯 |
| `K` / `Q` | `OK` | 终止目标 / 断开 |

前端在远程模式下使用同一套 `be_*` 接口，因此本地/远程交互完全一致。

---

## 6. `.dbg` 符号文件

编译器在写出可执行文件时同时写出 `<目标>.dbg`（文本）：

```
# YI DEBUG 1
IMAGEBASE 0x140000000
FILE 0 examples/apps/35_rpn.y
SYM 0x1400012a0 _YI_F_main
LINE 0x1400012a0 0 41
LINE 0x1400012b4 0 42
```

- `SYM`：函数级符号（断点按它解析）
- `LINE`：地址 → 源文件/行号映射（当前用于 `bt` 的辅助显示）
- `IMAGEBASE`：映像基址
- `FILE`：源文件表

---

## 7. 断点机制

- 软件断点：单字节 `0xCC`（INT3），命中后恢复原字节。
- 命中时修正 PC（`rip - 1`），因 INT3 后 PC 指向下一条指令。
- 单步：Windows 设 EFLAGS 的 TF 位，Linux 用 `PTRACE_SINGLESTEP`。

---

## 8. 寄存器与平台差异

x86-64 寄存器顺序（前后端一致）：`rip rsp rbp rax rbx rcx rdx rsi rdi r8..r15`。

| 维度 | Windows | Linux |
| --- | --- | --- |
| 启动 | `CreateProcessA` | `fork` + `execve` |
| 等待事件 | `WaitForDebugEvent` | `wait4` + 状态字解码 |
| 寄存器 | `Get/SetThreadContext` | `PTRACE_GETREGS/SETREGS` |
| 内存 | `Read/WriteProcessMemory` | `PTRACE_PEEKDATA/POKEDATA` |
| 单步 | EFLAGS.TF | `PTRACE_SINGLESTEP` |
| 终止 | `TerminateProcess` | `kill(pid, 9)` |

---

## 9. 已知限制

- 只有 x86-64 后端（寄存器名、断点、回溯都是 x64 约定）。
- 断点对只读代码段需先改页保护（Windows 后端已处理，Linux 用 `PTRACE_POKEDATA`）。
- 无源码级单步、条件断点、watchpoint、多线程切换。
- `.dbg` 的 `LINE` 只覆盖部分函数。
- 远程模式依赖 `.dbg` 文件放在本机。
