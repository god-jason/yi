# YI 与 Go 标准库对比

本文对比 YI 语言标准库（`modules/runtime/` + `modules/`）与 Go 语言标准库，定位差距与差异点，
为后续标准库建设提供参考。

---

## 一、总体定位差异

| 维度 | YI | Go |
| --- | --- | --- |
| 标准库规模 | 13 个包（`modules/`）+ 运行时（`modules/runtime/`） | 150+ 个包 |
| 归属 | 容器/字符串/对象模型在**运行时**（随程序编译），扩展在**标准库** | 全部在标准库，运行时极小 |
| 命名风格 | 全局函数 `snake_case`（尽量不带包名前缀，如 `sqrt`、`parse_int`）+ 领域前缀（`arr_*` `str_*` `file_*` `path_*`）；成员方法 `camelCase` | `CamelCase` 包式 API（`strings.` `slices.` `os.`） |
| 内存模型 | ARC + bump 分配器 + 泄漏检测（`rt_leak_*`） | 三色标记 GC |
| 并发模型 | `thread` 包（`Thread.start/join`，阻塞接口）；`async/await` 语法暂未实现 | goroutine + channel |
| 平台 | Windows 优先，Linux/裸机部分退化 | 全平台一致 |

YI 把很多 Go 放在标准库里的东西**下沉到运行时**（`Vector/Map/Set/Buffer`、字符串全套、
对象模型、装箱），这是自举语言的特征——编译器需要它们才能自我编译。

---

## 二、逐类别对比

### 1. 容器与数据结构

| 能力 | YI | Go |
| --- | --- | --- |
| 动态数组 | `Vector<T>`（16 字节装箱）、`List<T>` | 内置切片 `[]T` + `slices` 包 |
| 紧凑数组 | `Array<T>`（元素按宽度紧凑存放，不可变长） | 内置数组 `[N]T` |
| 哈希表 | `Map<K,V>` | 内置 `map` |
| 集合 | `Set<T>`（内置） | **无内置**，用 `map[T]struct{}` 模拟 |
| 字节缓冲 | `Buffer`（可增长） | `bytes.Buffer` |
| 链表/堆 | 无 | `container/list`、`container/heap`、`container/ring` |

YI 的优势是 `Set<T>` 内置、`Array<T>` 提供紧凑存储；Go 的优势是切片是零开销的一等公民，
且有 heap/list/ring。

### 2. 字符串与文本处理

| 能力 | YI | Go |
| --- | --- | --- |
| 基本操作 | `string` 内置方法（`length/trim/upper/lower/contains/split/substring/replace/charAt/charCodeAt`） | `strings` 包 |
| 数值解析 | `strconv` 包（`atoi/parse_int/parse_float`） | `strconv` 包（ParseInt/ParseFloat/FormatXxx，更完整） |
| 格式化 | `strconv` 包（`itoa/format_float/format_float_g`，无 `%g` 全套） | `fmt` 包（Sprintf 全套动词） |
| 字节处理 | 无独立 `bytes` 包 | `bytes` 包 |
| Unicode | 无（字节级 `charCodeAt`） | `unicode`、`unicode/utf8` |
| 正则 | 无 | `regexp` |

YI 的短板明显：**无正则、无 Unicode 感知、无格式化动词**。`string` 内置方法只覆盖 Go
`strings` 的一小部分。

### 3. 文件与 I/O

| 能力 | YI | Go |
| --- | --- | --- |
| 文件操作 | `fs` 包（`exists/size/list` 等元信息 + `read_text/write_text` 文本 + `File` 流式接口，平台实现直接在 `fs_<os>.y`） | `os` + `path/filepath` |
| 路径处理 | `path_*`（join/dir/base/ext/normalize/isAbs） | `filepath` 包 |
| 抽象流 | `io` 包（`Stream` 接口 + `MemoryStream`/`BufferedReader`/`BufferedWriter`） | `io` 接口 + `bufio` |
| 目录遍历 | 无（只有 `fs.list` 返回换行分隔的字符串） | `filepath.Walk` |
| 内存映射 | 无 | `syscall` + `x/sys` |

YI 的 `io` 抽象对标 Go `io.Reader/Writer` + `bufio`，但**缺 `io` 那样的统一接口生态**
（Go 的一切都围绕 `io.Reader` 组合）。

### 4. 编码

| 能力 | YI | Go |
| --- | --- | --- |
| JSON | `encoding` 包（`json_*`：编码/解码/取值）+ `reflect`（基于 `@meta` 的结构体互转） | `encoding/json`（Marshal/Unmarshal + struct tag） |
| Base64 | `crypto/base64`（`base64_encode/decode`、`hex_encode/decode`） | `encoding/base64` |
| Hex | `hex_*` | `encoding/hex` |
| YAML | `yaml_*`（子集）+ `json_fromYaml` | 无内置（需 `gopkg.in/yaml.v3`） |
| XML/CSV/binary/gob | 无 | `encoding/xml`、`encoding/csv`、`encoding/binary`、`encoding/gob` |

YI 的 JSON 是**手写的字符串级实现**（`json_get/json_has/json_keys`），对标 Go 的
`encoding/json` 但能力弱很多；不过 YI 内置了 YAML 标量子集，Go 反而没有。

### 5. 网络

| 能力 | YI | Go |
| --- | --- | --- |
| TCP/UDP | `net` 包（`Net/NetStream/TcpListener/UdpSocket`） | `net` 包 |
| Unix socket | `UnixListener` | `net` 包（UnixConn） |
| HTTP 客户端 | `http/client`（`http_get/http_post`，同步+异步） | `net/http` |
| HTTP 服务端 | `http/server`（`HttpServer`） | `net/http` |
| URL 编解码 | `http_urlEncode/Decode` | `net/url` |
| MQTT | `mqtt` 包（客户端） | 无内置（第三方） |
| TLS/加密 | 无 | `crypto/tls` 全家 |

YI 有内置 MQTT 客户端（独特），但**无 TLS、无 crypto 全套**，HTTP 是极简实现。

### 6. 数学

| 能力 | YI | Go |
| --- | --- | --- |
| 基础函数 | `math` 包（`floor/ceil/sqrt/pow/exp/log/log10/sin/cos/tan/abs/min/max/round`，C 库同名语义）+ `Math` 命名空间 | `math` 包 |
| 整数算法 | `math` 包（`gcd/lcm/ipow/isPrime/factorial/fib/sqrtInt`） | `math/bits` + 第三方 |
| 大数 | 无 | `math/big` |
| 随机数 | `random` / `seed` | `math/rand`、`crypto/rand` |
| 复数 | 无 | `math/cmplx` |

### 7. 反射

| 能力 | YI | Go |
| --- | --- | --- |
| 运行时类型 | `rt_meta_*`（字段名/类型/偏移/取值/设值）+ `reflect` 包（JSON/YAML 编解码） | `reflect` 包（Type/Value 完整体系） |
| 结构体标签 | `@meta` 注解 | struct tag（`json:"name"`） |

YI 的 `@meta` + `rt_meta_*` 更接近"编译器生成的元数据表"，Go 的 `reflect` 是通用运行时
反射，能力更强（能动态构造、遍历任意类型）。

### 8. 并发与同步

| 能力 | YI | Go |
| --- | --- | --- |
| 并发原语 | `thread` 包（`Thread.start/join`）；`async/await` 暂未实现 | `go` 关键字 + channel |
| 互斥锁 | `sync.Mutex` | `sync.Mutex` |
| 信号量 | `sync.Semaphore` | 无内置（`golang.org/x/sync/semaphore`） |
| 事件 | `sync.SyncEvent` + `Event`（忙等） | `sync.Cond` |
| 原子操作 | 无 | `sync/atomic` |
| 上下文取消 | 无 | `context` 包 |
| WaitGroup | 无 | `sync.WaitGroup` |

YI 的 `sync` 包在 Linux/none 平台大量退化为空壳（`mutex_lock/unlock` 空实现），并发是
明显短板；Go 的 goroutine + channel 是语言级一等公民。

### 9. 时间与日志

| 能力 | YI | Go |
| --- | --- | --- |
| 时间 | `time` 包（`nowMs/elapsedMs/format/sleepMs/durationText`）+ `Date`/`Timer` | `time` 包（Duration/Time 完整类型） |
| 日志 | `log` 包（`Logger/DefaultLogger` + 分级） | `log` + `log/slog`（结构化日志） |

### 10. 测试

| 能力 | YI | Go |
| --- | --- | --- |
| 测试框架 | `testing` 包（`TestRun`）+ 语言级 `test "..." {}` 块 + `assert` | `testing` 包 + `go test` |
| 基准测试 | 无内置 | `testing.B` + `go test -bench` |
| 表驱动测试 | 手写 | 惯用法 + `t.Run` |

### 11. OS / 系统交互

| 能力 | YI | Go |
| --- | --- | --- |
| 环境变量 | `getenv/setenv` + `info` 的 `summary/args` | `os` 包 |
| 进程 | `getpid/exit/exec` | `os` + `os/exec` |
| 系统调用 | `rt_sys_call`（仅运行时平台文件内部使用，Linux/裸机） | `syscall` + `golang.org/x/sys` |

---

## 三、YI 缺失但 Go 有（主要差距）

1. **`fmt` 格式化**：无格式化动词（`%d %s %v`），只能用字符串拼接 + `(string)x` 转换
2. **正则表达式** `regexp`：完全缺失
3. **加密全家桶**：无 `crypto/*`、TLS、哈希（sha256/md5）
4. **压缩**：无 `compress/*`
5. **通用排序**：只有 `arr_sort/arr_sort_strings` 具体类型版本（原 `sort` 包已并入 `core`），无 `sort.Interface`
6. **`io` 统一接口生态**：`io` 包的接口存在但未形成"一切皆 Reader"的组合范式
7. **`context` 取消传播**：无
8. **`sync/atomic`**：无原子操作
9. **`strconv` 完整转换**：仅 int/float 互转
10. **`unicode/utf8`**：无 Unicode 感知，字符串是字节级
11. **数据库/图像/HTML**：无 `database/sql`、`image`、`html/template`
12. **`errors` 链式包裹**：只有 `Error` 类 + 消息

---

## 四、YI 有但 Go 没有（独特之处）

1. **内置 `Set<T>`**：Go 需手动 `map[T]struct{}`
2. **内置 MQTT 客户端**：Go 需第三方库
3. **内置 YAML 标量子集**：Go 需第三方库
4. **`Array<T>` 紧凑数组**：元素按字节宽度紧凑存储（对标 C 的紧凑结构，Go 没有等价物）
5. **`@meta` 反射元数据**：编译器直接生成字段元数据表，比 Go 的 struct tag 更结构化
6. **语言级 `test` 块**：测试声明进语言语法
7. **运行时裸内存原语**（`rt_mem_*`，编译器内联成指令）：无函数调用开销
8. **`Memory` 裸内存原语**：`load/store/ptr`（Go 无此能力，需 `unsafe`）

---

## 五、设计风格对比结论

**Go 的哲学**：运行时最小 + 标准库庞大 + 接口组合（`io.Reader` 贯穿一切）+ 一等公民
goroutine + GC。标准库是语言价值的一部分。

**YI 的现状**：标准库处于"能跑起来"的阶段，深度和广度都远不及 Go。最突出的三个结构性差异：

1. **类型特化 vs 泛型接口**：YI 的 `arr_sort/arr_sort_strings`、`json_get_int/get_float/get_bool`
   是**按类型穷举**的，而 Go 用泛型 + 接口一个函数覆盖（`slices.Sort`、泛型
   `json.Unmarshal[T]`）。这直接导致 YI 标准库 API 数量虚高但复用性低。

2. **无格式化/无正则**：这两个是 Go 标准库的基石，YI 完全没有，导致日志、错误信息、
   文本处理都要手写。

3. **并发是语言级空白**：Go 的 `go`/channel/context 是其标准库设计的中心，YI 的
   `thread` 包只是线程封装，`sync` 在非 Windows 平台还是空壳。

**如果要缩小差距**，优先级建议：先补完整的 `printf` 格式化（已有基础实现）与泛型排序
（消除类型穷举），再补 `io` 式统一流接口，最后才是正则、Unicode、crypto 这些外围能力。
