# YI Language 编译器（自举工程）

YI 是一门静态类型的编译型语言。本仓库是它的**完整自举工程**：初代编译器用 C 写
（stage-0，只用来启动自举），正式编译器、运行时、标准库、调试器全部用 YI 自己写，
最终 `y` 能编译自己，且 stage-2 与 stage-3 产物**字节一致**。

| 目录 | 内容 | 说明 |
| --- | --- | --- |
| [bootstrap/](bootstrap/README.md) | 初代编译器（C11） | `bootstrap/by.exe`，stage-0；运行时 `bootstrap/runtime/*.c` |
| [compiler/](compiler/README.md) | **正式编译器（YI 实现）** | `bin/y.exe`，自带五架构汇编器与 PE/ELF 链接器，可自举 |
| [debugger/](debugger/README.md) | 调试器 | `bin/ydb.exe`（前端）+ `bin/ydbd.exe`（远程代理） |
| [modules/runtime/](modules/runtime/) | 内置类型运行时（YI） | `Vector/Array/Map/Set/List/Buffer/Error/Event`、打印、panic、启动 |
| [modules/](modules/) | 标准库（YI） | 流/文件/编码/日志/网络/线程/同步… 按一级目录分包 |
| [examples/](examples/) | 示例与回归用例 | 80 个示例，`expect/*.expect` 逐行比对输出 |
| [benchmarks/](benchmarks/) | 跨语言基准 | 同一算法 C / Go / YI 三实现 |
| [docs/](docs/) | 设计文档 | `YI语言设计文档v1.0.md` 等 |

## 一、自举链

```
bootstrap/src/*.c + bootstrap/runtime/*.c
        │  xmake -P bootstrap（或 build.sh 的 gcc 流程）
        ▼
   bootstrap/libyirt.a + bootstrap/by.exe          ← stage-0（C 实现）
        │  by.exe compiler/*.y → y0
        ▼
   y0 → y1 → y2 → y3（cmp y2 y3 校验）→ bin/y.exe  ← 正式编译器（YI 实现）
```

- 仓库**不携带任何预编译二进制库**：`libyirt.a` 由 `bootstrap/runtime/*.c`
  现场编译（xmake 的 `target("yirt")`），被 `.gitignore` 的 `*.a` 排除在版本库外。
- `y` 自己做词法、语法、语义、类型布局、五个架构的机器码编码（各架构自带汇编器）、
  COFF 读写，以及 Windows PE32+ / Linux ELF64 链接 —— 不调用 gcc、不依赖外部汇编器。
- 示例与编译器产物的导入表只含系统 DLL（`kernel32` / `msvcrt` / `ws2_32`），
  不含任何 YI 运行时符号；Linux 产物是无动态依赖的静态 ELF64。

## 二、快速开始

```bash
# 一键构建：stage-0 → 自举编译器 → 调试器（产物统一在 bin/）
bash build.sh

# 只构建编译器（自举链）
bash compiler/build.sh

# 只构建调试器（需要 bin/y.exe）
bash debugger/build.sh                 # bin/ydb.exe + bin/ydbd.exe
bash debugger/build.sh linux           # 另出 bin/ydb-linux + bin/ydbd-linux

# stage-0（如已删除产物）：xmake -P bootstrap
```

产物：`bin/by.exe`（stage-0）、`bin/y.exe`（正式编译器）、`bin/ydb.exe`（调试器前端）、
`bin/ydbd.exe`（远程调试服务）。中间产物与库缓存在 `compiler/build/`
（`y0..y3`、`cache/`、`tmp/`）。

```bash
./bin/y.exe run examples/hello.y                                # 编译并直接运行
./bin/y.exe run examples/hello.y --memleak                      # 运行 + 内存泄漏检测
./bin/y.exe examples/hello.y -o out/hello.exe                  # 自带汇编 + 自带链接
./bin/y.exe examples/hello.y --platform linux -o out/hello      # 静态 ELF64
./bin/y.exe build                                               # 按当前目录的 y.mod 编译工程
./bin/y.exe clean                                               # 清理库缓存、输出与中间产物
./bin/y.exe --emit=ast examples/collections.y                  # 查看 AST
./bin/y.exe --lib modules/log/log.y -o out/log.yo              # 编译成目标文件
./bin/y.exe --list-targets
```

完整命令行、目标矩阵、语言子集、优化器与缓存机制见
[compiler/README.md](compiler/README.md)。

## 三、运行时与标准库

`modules/runtime/*.y` 是**内置类型的运行时**（不是编译器内建）：`Object`（所有类的隐式基类，
提供 `toString/typeName/equals`）、`String`（基础类型 `string` 的运行时类，字符串对象都是它的
实例，构造用 `String.fromInt/fromFloat/fromCString` 等静态方法）、`Vector<T>`（装箱动态数组）、
`Array<T>`（原生数组 `type[]` / `type[n]`，元素不装箱、长度不可变、`+` 拼接产生新数组）、`Map<K,V>`、
`Set<T>`、`List<T>`、`Buffer`、`Error`、`Event`、字符串与打印、`panic/assert`、
`memory.y` 的裸内存原语（`rt_mem_load/store/load8/store8/f64_bits/bits_f64/as_string/ptr`，
由编译器直接内联成机器指令）、
测试运行器、启动与参数解析，以及按目标系统选择的 `plat_<os>.y` / `sys_<os>.y`
（Windows 走 msvcrt/kernel32 导入；Linux 走 `rt_sys_call` 系统调用；裸机为静态堆 + 内存输出）。
编译任何程序时都会自动并入，因此每个程序都是"自带运行时"的独立产物。

`modules/` 下每个一级目录是一个**包**，符号带包名前缀（`_YI_F_<包>_<名>` 等），
跨包同名不冲突。**除 `runtime` 外，顶层声明默认只在包内可见，跨包使用必须显式
`export`**（`export function` / `export class` / `export interface` / `export enum` /
`export var`），未导出符号被外部引用会报 `S0060`：

| 包 | 内容 |
| --- | --- |
| `core` | `string_ext` / `array_ext` 字符串与数组工具 |
| `math` / `time` | C 库风格数学接口（`math_floor/ceil/sqrt/pow/exp/log/log10/sin/cos/tan`，平台文件提供实现）+ 整数算法/取整/插值（素数、阶乘…）/ 时间与格式化 |
| `log` | `LogLevel` + **`Logger` 接口** + `DefaultLogger`，`log_setDefault` 可替换全局默认 |
| `fs` | `path` 路径工具、`FileStream` 文件流、`file_*` 流式文件操作（含 `file_readText_sync`、`file_writeText_sync`、`file_exists_sync`、`file_remove_sync`、`file_listDir_sync`） |
| `io` | `Reader/Writer/Seeker/Flusher/Closer/Stream` 接口、`MemoryStream`、缓冲流 |
| `os` | 平台信息、`os_argc/argv/getenv/getcwd/getpid/exit/run/mkdir/setenv/sleep`、`os_info_*` 平台实现 |
| `encoding` | **`Encoder`/`Decoder` 接口** + raw/base64/json/yaml 编解码、JSON 与 YAML 工具 |
| `strconv` | 数字/布尔/引号转换：`sc_parseInt`（任意进制）/`sc_formatFloat`/`sc_quote`/`sc_unquote` |
| `fmt` | 文本格式化：宽度对齐、进制、千分位、字节单位、百分比、科学计数法、时长 |
| `bytes` | `byte[]` 工具：查找/比较/切片/拼接/反转/十六进制编解码 |
| `unicode` | 码点分类与大小写、UTF-8 编解码（`uni_utf8Encode`/`uni_utf8Decode`） |
| `sort` | 排序与二分查找：`sort_ints`/`sort_floats`/`sort_strings` + 自定义比较 |
| `crypto` | CRC-32、Adler-32、FNV-1a、SHA-256、HMAC-SHA256 与字节异或 |
| `compress` | 游程编码、zlib 存储块（`comp_deflateStore`/`comp_zlibDecode`，PNG 复用） |
| `html` | HTML 转义/还原/去标签/空白折叠/元素与属性构造 |
| `image` | `Image` 位图 + PPM/BMP/PNG 编解码、反色/灰度/翻转/裁剪 |
| `reflect` | **`@meta` 注解 + 反射**：元数据/字段读写（`meta_*`）、反射版 JSON/YAML 编解码（`json_encodeAny`/`json_decodeInto`） |
| `testing` | `TestRun`：`expectTrue/Int/Str/...` + `section/report` |
| `thread` / `sync` | 线程（`Thread.start/join/sleep`）、`Mutex`/`Semaphore`/`SyncEvent` |
| `net` | `NetStream` 字节流、TCP（`TcpListener`/`tcp_connect`）、UDP（`UdpSocket`）、Unix 域（`UnixListener`）、HTTP（客户端 + 服务器）、MQTT 3.1.1 客户端 |

所有文件与网络 IO 都收敛到统一的**字节流**抽象（`io` 包），`FileStream`、`MemoryStream`、
`NetStream` 可互相复制（`stream_copy`）。

## 四、示例与测试

```bash
bash examples/run_all.sh            # 编译 + 运行 + 与 expect 比对（80 个示例）
bash examples/run_all.sh --update   # 重新生成期望输出
bash bootstrap/tests/e2e/run_tests.sh   # 端到端（by.exe 与 y.exe 各 4 个用例）
./bootstrap/build/bin/unit_tests.exe    # 初代编译器单元测试（43 项断言）
bash benchmarks/run.sh                  # 跨语言基准
```

`examples/` 按用途分组：`basics/`（语法逐项）、`stdlib/`（每个标准库模块）、
`apps/`（综合应用，含多线程/TCP/UDP/Unix 域/HTTP/MQTT 回环）。线程与网络示例
依赖平台实现，只在 Windows 上进入回归，其它平台跳过。

## 五、平台与目标

- 平台后缀：`foo_windows.y` / `foo_linux.y` / `foo_darwin.y` / `foo_none.y`
  由源文件收集阶段按目标自动筛选（未带后缀的文件总是参与）。
- 目标选择：`--arch x64|x86|arm64|arm|riscv --platform windows|linux|darwin|none`，
  或 `--target=<arch>-<os>`；`--list-targets` 列出全部。
- 验证程度：`x86_64-windows-gnu` 全链路实测（汇编 + 链接 + 运行）；
  `x86_64-linux-gnu` 产出静态 ELF64（结构校验通过，本机无 Linux 环境未实机运行）；
  其余架构目前只产出 `.o`。详见 [compiler/README.md](compiler/README.md)。
- 裸机：`--noabi` 产出无 CRT/系统调用的 ELF，静态 bump 堆 + 内存输出。

## 六、当前限制（摘要）

- ARC 已生效：局部变量/字段/全局/闭包捕获/容器元素各自持有引用计数，归零即释放；
  分配器按 size class 复用空闲块（40 MiB 级压力测试曲线走平）。循环引用不会回收，
  需用 `weak` 手工断开；`any`/`ptr` 装箱值与泛型字段不参与计数。
- 无寄存器分配：每个表达式都落栈槽（`-O2` 只做 AST 级优化）。
- 泛型接口、`Ptr<T>`/`&`/`*`、ELF 导出表尚未实现。
- 命名函数不能直接赋给 `function(...)` 类型值（函数类型值按闭包表示；
  需要回调时用接口，或用匿名函数包装：`function(): void { f() }`）。
- 自研 PE 链接器不生成 `.reloc`（固定基址，不支持 ASLR）。

完整清单见 [compiler/README.md](compiler/README.md) 第五节。

## 七、文档

- [bootstrap/README.md](bootstrap/README.md)：stage-0 结构、构建、运行时与测试
- [compiler/README.md](compiler/README.md)：管线、汇编器/链接器、接口抽象、缓存、优化器、语言子集、限制
- [debugger/README.md](debugger/README.md)：调试器命令、`.dbg` 符号格式、远程协议
- [docs/YI语言说明.md](docs/YI语言说明.md)：**语法说明书**（逐项语法 + 示例 + 实现进度表）
- [docs/YI语言设计文档v1.0.md](docs/YI语言设计文档v1.0.md)：语言设计依据
