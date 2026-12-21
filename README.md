# YI Language 编译器（自举工程）

YI 是一门静态类型的编译型语言。本仓库是它的**完整自举工程**：初代编译器用 C 写
（stage-0，只用来启动自举），正式编译器、运行时、标准库、调试器全部用 YI 自己写，
最终 `y` 能编译自己，且 stage-2 与 stage-3 产物**字节一致**。

| 目录 | 内容 | 说明 |
| --- | --- | --- |
| [bootstrap/](bootstrap/README.md) | 初代编译器（C11） | `bootstrap/by.exe`，stage-0；运行时 `bootstrap/runtime/*.c` |
| [compiler/](compiler/README.md) | **正式编译器（YI 实现）** | `bin/y.exe`，自带五架构汇编器与 PE/ELF 链接器，可自举 |
| [debugger/](debugger/README.md) | 调试器 | `bin/ydb.exe`（前端）+ `bin/ydbd.exe`（远程代理） |
| [modules/runtime/](modules/runtime/) | 运行时（YI，基础库） | `Array/Error/Event`、`String/Object`、`Buffer`、裸内存、打印、panic、启动 |
| [modules/collection/](modules/collection/) | 集合（YI，基础库） | `Vector/Set/Map/List` |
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

`modules/runtime/` 与 `modules/collection/` 是**基础库**，编译任何程序时都自动并入
（**不需要 import**）；其余包（`os`/`fs`/`io`/`strconv`/`math`/`reflect`/`log`…）都要用
`import` 引入，语法模仿 ES6：

```yi
import "fs"                                      // 整体导入：fs.file_exists(...)
import * as fs2 from "fs"                        // 别名导入：fs2.file_exists(...)
import "net/http"                                // 子包导入（整个子目录）：http.http_reason(...)
import { file_exists, file_rename as rn } from "fs"   // 选择性导入：file_exists(...) / rn(...)
```

**整体导入/别名导入时，成员一律用「模块名.」做前缀**（模块名 = 包路径末段：`"fs"` → `fs.`，
`"net/http"` → `http.`）；裸写模块里的符号会报 `S0068`/`S0069` 并提示改法。选择性导入后的
裸名才可直接使用，函数、变量、类和枚举都能选择性导入。**这条规则对 `modules/` 下的库代码
同样适用**：只有本包内可以裸写，跨包（除 runtime/collection 基础库）一律写前缀。前缀后面
可以取包里的函数、变量和类，类还能出现在类型位置与 `new` 里，枚举写成 `包名.枚举名.成员`：

```yi
import "fs"
import "log"

var f: fs.File = fs.File.open("a.txt")   // fs.File：模块里的类
print(fs.file_exists("a.txt"))           // fs.file_exists：模块里的函数
print((int)log.LogLevel.WARN)            // log.LogLevel.WARN：模块里的枚举

// 也可以选择性导入，之后写裸名
import { file_write_text, File } from "fs"
```

包路径只用于**定位目录**：`import "fs"` 取 `modules/fs/` 整个包，`import "net/http"` 取
`modules/net/http/` 整个子包（该目录下所有 `.y` 一起编译，但不递归子目录）。指向包内某个
文件的写法（如 `import "reflect/type"`）是错的——同一包里的文件本就互相可见，直接
`import "reflect"` 即可。包目录先查当前工程的 `modules/`，找不到再查编译器目录的
`modules/`；`./`、`../` 开头或以 `.y` 结尾的字符串按**相对文件**并入。`runtime` 内部
会 import `os`/`strconv`/`reflect`，这些依赖会跟着运行时自动进来。

**同目录即同一工程单元**：入口文件所在目录若存在 `y.mod`（或 `yi.mod`），该目录下的
所有 `.y` 会一起编译，文件之间不需要互相 `import` 就能使用对方的非 `private` 定义
（类似 Go 的包内可见性）。没有 `y.mod` 的目录（如 `examples/`）不做自动并入，避免
多个示例的 `main` 互相冲突。

`runtime` 提供 `Object`（所有类的隐式基类）、`String`（基础类型
`string` 的运行时类，构造用 `String.fromCString/alloc`，数值/布尔与文本互转在
`strconv` 包）、
`Array<T>`（原生数组 `type[]` / `type[n]`）、`Error`、`Event`、`Any`（`any` 的装箱值类，实例方法 `tag/value/set/copy/setAuto/text`）、裸内存原语（`mem.y` 的 `rt_mem_*`，由编译器直接内联成机器
指令）、`panic/assert`、打印、`--memleak` 泄漏检测（`memleak.y`）、引用计数回收
（`gc.y` 的 `rt_retain/rt_release/rt_destroy`）、启动与参数解析；`collection` 提供容器类
`Vector<T>`（装箱动态数组）、`Set<T>`、`Map<K,V>`、`List<T>`。这些基础包编进各自单元、
符号按包前缀区分，因此每个程序都是"自带基础库"的独立产物。

`modules/` 下每个一级目录是一个**包**，编译生成的符号一律带包名：
函数 `_YI_F_<包>_<名>`、方法 `_YI_M_<包>_<类>_<方法>`、类型描述符 `_YI_T_<包>_<类>`、
虚表 `_YI_VT_<包>_<类>`、接口表 `_YI_IF_<包>_<接口>`、全局 `_YI_G_<包>_<名>`，
接口 id 也用"`包名.接口名`"的哈希。只有 `runtime`（含并入其中的 `collection`）
不加包前缀。跨包同名互不冲突，因此访问时也必须写 `包名.` 前缀。
**除 `runtime` 外，顶层声明默认只在包内可见，跨包使用必须显式
`export`**（`export function` / `export class` / `export interface` / `export enum` /
`export var`），未导出符号被外部引用会报 `S0060`：

| 包 | 内容 |
| --- | --- |
| `collection` | **基础库（无需 import）**：`Vector<T>` / `Set<T>` / `Map<K,V>` / `List<T>`（含容器公共逻辑 `common.y`），随程序自动并入 |
| `core` | `string_ext` / `array_ext` / `sort_ext`：字符串、数组与排序（`arr_sort/arr_binary_search/arr_is_sorted`）工具 |
| `math` | 纯 YI 数学库（不依赖 libm）：`floor/ceil/round/sqrt/pow/exp/log/log10/sin/cos/tan/atan/atan2/cbrt/log2`、整数工具（`gcd/lcm/ipow/fib/factorial/is_prime`）、插值与常量（`lerp/clamp/pi/euler`） |
| `log` | `LogLevel` + **`Logger` 接口** + `DefaultLogger`；变参入口 `debug/info/warn/error("格式串", ...)`（any 实参），`set_default`/`set_level` 管理全局日志 |
| `fs` | `fs.y`（`file_exists/read_text/write_text/read_bytes/...`）+ 平台实现 `fs_<os>.y`（`fs_open/fs_read/...` 原始操作）；`file.y`（`File` 文件流：`readText/readAll/writeText/appendText/pipe/lines`）、`ops.y`（`file_*_sync` 高层接口）、`path` 路径工具（`PATH_SEP`） |
| `io` | `Reader/Writer/Seeker/Flusher/Closer/Stream` 接口、`MemoryStream`、缓冲流 |
| `os` | `env`（`getenv/setenv/tempdir/homedir/env_or`）、`prog`（`argc/argv/args`）、`sys`（`exec/cwd/pid/now/sleep/rand_*`）、`io`（`write_stdout/write_stderr` + `Stdio` 封装与 `stdin/stdout/stderr`）、`plat`（分配/读写/退出），每个都有 `_<os>` 平台实现 |
| `encoding` | 子包：`codec.y`（**`Encoder`/`Decoder` 接口** + 注册表 `formats/encoder_for/transcode`）、`util.y`、`json` / `yaml` / `xml` |
| `strconv` | 子包：`int.y`（`parse_int/atoi/itoa/itoa_base/is_int`）、`float.y`（`parse_float/atof/format_float/format_float6/format_float_g/format_sci/is_float`）、`bool.y`（`parse_bool/bool_text/is_bool`）、`quote.y`（`quote/unquote`）；数值/布尔与文本互转统一走这里 |
| `fmt` | `printf` / `sprintf` + 宽度对齐、进制、千分位、字节单位、百分比、科学计数法、时长 |
| `bytes` | `byte[]` 工具：查找/比较/切片/拼接/反转/十六进制编解码 |
| `unicode` | 码点分类与大小写、UTF-8 编解码（`uni_utf8_encode`/`uni_utf8_decode`） |
| `crypto` | 子包：`crc`（CRC-32/Adler-32/FNV-1a）、`sha256`（含 HMAC）、`md5`、`base64`（Base64 与十六进制）、`tls`（记录层/握手消息编解码）+ 字节异或 |
| `compress` | 子包：`deflate`（zlib 存储块，PNG 复用）、`gzip`、`zip`、`tar`（产物可被标准 gzip/unzip/tar 解开）、`rle`（游程编码）、`util` |
| `html` | HTML 转义/还原/去标签/空白折叠/元素与属性构造（`escape/unescape/strip_tags/element/attr`） |
| `image` | `Image` 位图 + PPM/BMP/PNG 编解码、反色/灰度/翻转/裁剪 |
| `reflect` | **`@meta` 注解 + 反射**：反射版 JSON/YAML 编解码（`json_encode_any`/`json_decode_into`）、元数据/字段读写（`meta_*`）；基础库 `type.y`（`RtKind/RtOff/RtTag/RtMetaTag` + 类型判定） |
| `testing` | `TestRun`：`expectTrue/Int/Str/...` + `section/report` |
| `thread` / `sync` | 线程（`Thread.start/join/sleep`）、`Mutex`/`Semaphore`/`SyncEvent` |
| `net` | `NetStream` 字节流、TCP（`TcpListener` / **`TCPClient`** / `tcp_connect`）、UDP（`UdpSocket`）、Unix 域（`UnixListener`）、HTTP（客户端 + 服务器）、MQTT 3.1.1 客户端 |

**命名约定**：包内全局函数一律 snake_case 且尽量不带包名前缀（`sqrt`、`parse_int`、
`file_read_text_sync`）；成员方法一律 camelCase（`st.readLine()`、`zw.bytes()`）。

所有文件与网络 IO 都收敛到统一的**字节流**抽象（`io` 包的 `io.y`），`File`、`MemoryStream`、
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
