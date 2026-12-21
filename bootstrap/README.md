# bootstrap —— 初代编译器（stage-0，C 实现）

`bootstrap/` 是 **只用来启动自举** 的初代编译器 `by`（可执行名 `bs-yi`）：
它用 C11 + 手写 x86-64 汇编生成 + 系统 `gcc` 完成"YI 源码 → 可执行文件"，
把 [compiler/](../compiler/README.md) 的 YI 源码编译成第一个正式编译器 `y0.exe`；
之后的自举（y0 → y1 → y2 → y3）全部由 `y` 自己完成，`by` 不再参与。

```
YI 源码 ──by.exe──► 汇编(.s) ──gcc -c──► 目标文件(.o) ──gcc──► 可执行文件
                                                            └─ bootstrap/libyirt.a
```

## 一、构建

```bash
# 在仓库根目录执行（推荐）
xmake -P bootstrap            # 生成 bootstrap/libyirt.a、bootstrap/by.exe、bootstrap/build/bin/unit_tests.exe
xmake -P bootstrap -r         # 强制重建

# 或者直接跑根构建脚本：缺少 by.exe/libyirt.a 时会自动调用上面的命令
bash build.sh
```

没有 `xmake` 时可用 gcc 等价流程（`build.sh` 里也是这套，作为 fallback）：

```bash
cd bootstrap
mkdir -p build/obj
CFLAGS="-O2 -std=c11 -D_CRT_SECURE_NO_WARNINGS"

# 1) stage-0 运行时静态库（由 runtime/*.c 现场编译，仓库不存任何 .a/.lib）
gcc $CFLAGS -Iruntime -c runtime/yi_rt.c   -o build/obj/yi_rt.o
gcc $CFLAGS -Iruntime -c runtime/yi_jump.c -o build/obj/yi_jump.o
ar rcs libyirt.a build/obj/yi_rt.o build/obj/yi_jump.o

# 2) 初代编译器
gcc $CFLAGS -Isrc -Iruntime src/*.c -L. -lyirt -o by.exe
```

> **不再依赖预编译二进制**：`bootstrap/libyirt.a` 是构建产物，由
> `runtime/yi_rt.c` + `runtime/yi_jump.c` 编译得到（`.gitignore` 里的 `*.a`
> 保证它不进版本库）。`xmake.lua` 里对应 `target("yirt")`（`set_kind("static")`），
> `by` / `unit_tests` 通过 `add_deps("yirt") + add_links("yirt")` 链接。
>
> `driver.c` 在链接**它生成的程序**时，会按 `by.exe` 所在目录查找 `libyirt.a`
> （`yi_path_join(exedir, "libyirt.a")`），所以这个静态库必须与 `by.exe` 同目录。

## 二、目录

| 文件 | 职责 |
| --- | --- |
| [src/common.c](src/common.c) | arena 分配器、字符串/文件工具、诊断（Diag）与彩色输出 |
| [src/lexer.c](src/lexer.c) | 词法：注释、字符串转义、0x/浮点、区间、运算符 |
| [src/ast.c](src/ast.c) | AST 节点模型与打印/遍历 |
| [src/parser.c](src/parser.c) | 递归下降解析（声明、语句、表达式优先级） |
| [src/sema.c](src/sema.c) | 语义（一）：类型系统、作用域、内置类型/函数、类与接口布局、泛型单态化 |
| [src/sema_decl.c](src/sema_decl.c) | 语义（二）：声明收集、类型布局、函数签名、泛型实例调度 |
| [src/sema_body.c](src/sema_body.c) | 语义（三）：表达式/语句检查、隐式转换、重载解析、调用绑定 |
| [src/yir.c](src/yir.c) | YIR（中间表示）构造与校验 pass |
| [src/gen.c](src/gen.c) | AST → YIR 的代码生成（try/defer/using、闭包、泛型实例） |
| [src/x64.c](src/x64.c) | YIR → x86-64（Win64）汇编文本，含异常帧（`YI_TRY_BEGIN`）与 `yi_rt_*` 调用 |
| [src/driver.c](src/driver.c) | 命令行、源文件组装（平台后缀 + 多文件合并）、调用 gcc 汇编/链接 |
| [src/yir.h](src/yir.h) | YIR 指令定义（与 `x64.c`、`yir.c` 共享） |
| [runtime/yi_rt.c](runtime/yi_rt.c) | stage-0 运行时：字符串、Vector/Map/Set/Buffer/Bytes、对象模型、异常、打印、测试运行器 |
| [runtime/yi_jump.c](runtime/yi_jump.c) | `yi_jump_ctx`：恢复 `{rsp, rbp, rip}` 跳到 catch 入口（异常展开，x86-64 内联汇编） |
| [tests/unit/unit_main.c](tests/unit/unit_main.c) | 单元测试：arena / 容器 / 词法 / 语法 / 语义 / YIR 校验（43 项断言） |
| [tests/e2e/](tests/e2e/) | 端到端用例：`t01_basic` ~ `t04_advanced`（编译 + 运行 + 比对 `.expect`） |

## 三、用法

```bash
./bootstrap/by.exe examples/hello.y -o out/hello.exe
./bootstrap/by.exe --list-targets
./bootstrap/by.exe --emit=ast examples/collections.y
./bootstrap/by.exe --lib modules/log/log.y -o out/log.yo
./bootstrap/by.exe --test examples/platform.y -o out/platform_test.exe
./bootstrap/by.exe -v --keep examples/calc.y -o out/calc.exe
```

| 选项 | 说明 |
| --- | --- |
| `--target <三元组>` / `--target=<三元组>` | 目标平台（默认 `x86_64-windows-gnu`），`--list-targets` 查看全部 |
| `--emit=token\|ast\|yir\|asm\|obj` | 输出中间结果（其它架构只能到 `yir`/`asm`，代码生成会明确报错） |
| `--verify-only` | 只跑到 YIR 校验 |
| `--lib` | 以库方式编译：不要求 `main`，产出 `.yo` 目标文件 |
| `--test` | 编译测试文件（额外纳入 `<base>_test.y`，由测试运行器接管入口） |
| `--opt-level=<0-2>` | 优化级别（保留参数） |
| `--ldflags "..."` | 追加链接参数 |
| `--keep` / `-v` / `--no-color` | 保留中间 `.s/.o` / 显示执行的命令 / 关闭彩色诊断 |

生成的可执行文件用 `gcc -Wl,--stack,67108864` 链接（前端递归下降 + 大栈帧，
默认 2 MiB 栈会溢出）。

## 四、支持的语言子集

`by` 的子集比正式编译器 `y` **更宽**（它是"完整版"的种子）：

- 声明：`var/let/const`、`function`（默认参数、命名实参、泛型函数）、`class`/`struct`
  （继承、`override`、静态方法、属性访问器）、`interface`、`enum`、`alias`、`extern`、`import`、`export`
- 语句：`if/else`、`while`、C 风格 `for`、`for in`、`switch`、`try/catch/finally`、
  `throw`、`defer`、`using`、`break/continue/return`、`test "..."`
- 表达式：完整算术/比较/逻辑/位运算、三元、强转、`is/as`、下标、调用、`new`、
  数组/映射字面量、**Lambda 与捕获闭包**
- 类型：泛型（单态化）、`Ptr<T>` 概形、`struct` 固定布局检查

> stage-0 仍保留早期的内建命名空间（`Math` / `Number` / `Date` / `Timer` / `os` / `File` /
> `Memory` / `Sys`），因为它是固定不动的种子编译器。正式编译器源码已改用运行时函数名
> （`rt_os_*` / `rt_file_*` / `rt_mem_*`），`src/sema.c` 里为这些名字登记了指向同一 C
> 符号的**兼容别名**，保证 stage-0 能编译新版编译器源码。

## 五、测试

```bash
xmake -P bootstrap
./bootstrap/build/bin/unit_tests.exe      # 单元测试：通过 43，失败 0
bash bootstrap/tests/e2e/run_tests.sh     # 端到端：通过 4，失败 0
```

> `bootstrap/by.exe` 与 `bootstrap/libyirt.a` 都是构建产物，不进版本库
> （`.gitignore` 里的 `*.exe` / `*.a`）。
