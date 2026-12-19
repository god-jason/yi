# YI 语言说明

本文是 YI 语言的语法与用法说明书：每个语法点给出示例，最后附**语法实现进度表**
（标出当前编译器 `y` 的实际支持程度）。设计动机与整体架构见
[YI语言设计文档v1.0.md](YI语言设计文档v1.0.md)；编译器内部结构见
[../compiler/README.md](../compiler/README.md)。

- 目标平台：`x86_64-windows-gnu`（全链路）、`x86_64-linux-gnu`（静态 ELF64）等
- 运行方式：`bin/y.exe hello.y -o hello.exe && ./hello.exe`

```yi
function main(): void {
    print("你好，YI")
}
```

---

## 1. 词法

| 元素 | 形式 |
| --- | --- |
| 行注释 | `// 注释` |
| 块注释 | `/* 注释 */`（可跨行） |
| 标识符 | 字母/下划线开头，后接字母、数字、下划线；区分大小写 |
| 整数 | `123`、`0x1F`、`0b1010`、`0o17`、下划线分隔 `1_000_000` |
| 浮点 | `1.5`、`1e9`、`2.5e-3` |
| 字符串 | `"文本"`，转义 `\n \r \t \" \\ \0 \xNN` |
| 字符访问 | `s.charCodeAt(i)`（返回字节/码点值）、`s.charAt(i)`（返回单字符串） |
| 布尔/空 | `true`、`false`、`nil` |
| 区间 | `a..b`（不含端点）、`a..=b`（含端点），用于 `for` 遍历与切片 |

关键字：

```
alias as async await break case catch class const continue default defer else enum
export extends extern false finally for function if import in inline interface let
new nil override public return run static struct super switch test this throw try
unsafe using var void weak where while
```

> 语言本身不区分"语句/表达式"大小写；`var`/`let`/`const` 用法一致（`const` 只做
> 语义标记，当前不强制不可变）。

---

## 2. 类型

### 2.1 基本类型

| 类型 | 说明 | 字面量 |
| --- | --- | --- |
| `int` | 64 位有符号整数（默认整型） | `42`、`-1`、`0xFF` |
| `uint` | 64 位无符号（与 `int` 同宽，仅语义提示） | `42` |
| `float` | 64 位双精度 | `3.14`、`1e9` |
| `bool` | `true` / `false` | `true` |
| `string` | 不可变 UTF-8 字节串（按字节索引） | `"hi"` |
| `void` | 无返回值 | — |
| `any` | 无静态标签的 8 字节值（`print` 可安全输出） | — |
| `nil` | 空引用 | `nil` |

`int8/16/32`、`float32` 会被统一按 64 位存储（宽度不独立，见进度表）。

### 2.2 内置容器与对象类型

这些类型不是编译器魔法，而是 `runtime/*.y` 里的 YI 类（`Array`/`Map`/`Set`/`List`
是泛型类，类型参数按**擦除**处理）：

```yi
var xs: Array<int> = [1, 2, 3]          // 数组字面量
xs.add(4)                                // 追加，返回 void
print(xs.length)                         // 长度（字段式）
print(xs[0])                             // 下标读
xs[1] = 20                               // 下标写

var m = new Map<string, int>()           // 映射
m["a"] = 1
var m2: Map<string, int> = {}            // 空映射字面量
print(m["a"])
print(m.has("a"))                        // 是否有键
for k in m.keys() { }
for k, v in m { }                        // 键值同时遍历

var s = new Set<string>()
s.add("红")
print(s.has("红"))

var buf = new Buffer()                   // 字节缓冲
buf.writeUint8(0x41)
buf.writeUint32(0x12345678)
print(buf.length())
print(buf.getUint8(0))
print(buf.text())                        // 按字节转字符串

var b = new Bytes(16)                    // 定长字节块
var e = Error.of("消息")                 // 错误对象（Error.of 包装）
var ev = new Event()                     // 事件（set/reset/isSet/wait/waitTimeout）
```

### 2.3 类、结构体、接口、枚举、别名

```yi
class Point {
    var x: int = 0
    var y: int = 0

    init(x: int, y: int) {
        this.x = x
        this.y = y
    }

    len2(): int {
        return this.x * this.x + this.y * this.y
    }
}

struct Vec2 {                            // 字段公开的数据结构（与 class 同布局）
    var x: int = 0
    var y: int = 0
}

interface Shape {                        // 接口：只列方法签名
    function area(): int
    function label(): string
}

class Rect implements Shape {            // implements 可省略（结构匹配）
    var w: int = 0
    var h: int = 0

    init(w: int, h: int) { this.w = w; this.h = h }

    function area(): int { return this.w * this.h }
    function label(): string { return "矩形" }
}

enum Color: int {                        // 枚举（显式或自增）
    Red = 1,
    Green = 2,
    Blue = 4
}

alias UserId uint32                      // 类型别名（不产生运行时类型）
alias Scores Map<string, int>
```

- `interface` 方法可以写 `function area(): int`，也可以省略 `function` 只写 `area(): int`。
- 类实现接口是**隐式**的（结构化匹配），`implements` 只是给读者看的。
- `struct` 与 `class` 使用同一套引用语义与布局（`struct` 只承诺"字段公开"；
  字段类型必须是定长类型的检查目前只在初代编译器 `by` 中生效）。

### 2.4 函数类型与泛型

```yi
function apply(x: int, f: function(int): int): int {   // 函数类型形参
    return f(x)
}

var inc = function(v: int): int { return v + 1 }       // 匿名函数（闭包）
print(apply(1, inc))

function firstOf<T>(xs: Array<T>): T {                 // 泛型函数
    return xs[0]
}

class Box<T> {                                         // 泛型类
    var v: T

    init(v: T) { this.v = v }

    get(): T { return this.v }
}
```

> 函数类型值当前按"闭包"表示（`env[0]` 是代码地址）。**匿名函数/lambda 可以自由
> 传递**；把顶层命名函数直接赋给 `function(...)` 类型形参不受支持（运行期会崩），
> 需要回调时用接口（如 `HttpHandler`）或 `Call(addr)`。

---

## 3. 声明

### 3.1 变量

```yi
var a: int = 1
var b = 2                     // 类型推断
const PI: float = 3.14159
let n: int = 0                // 与 var 等价

var g_count: int = 0          // 顶层全局变量（声明在文件顶部）
var g_name: string = "app"
```

全局变量必须声明在文件顶层，其初始化表达式在 `main` 之前执行。

### 3.2 函数

```yi
function add(a: int, b: int): int {
    return a + b
}

function greet(name: string, suffix: string = "!"): string {   // 默认参数
    return "hi " + name + suffix
}

greet("yi")                     // 位置实参
greet(suffix: "?", name: "yi")  // 命名实参（可与位置实参混用）

function sum(xs: Array<int>): int {
    var s = 0
    for x in xs { s += x }
    return s
}

inline function add1(x: int): int { return x + 1 }   // 优化器在调用点展开

async function fetch(n: int): int {                  // 异步函数：调用即起任务
    return n * 2
}

var t = fetch(21)
print(await t)                                       // 等待并取值
```

- `void` 返回值可省略 `return`。
- 忽略返回值直接调用即可：`greet("yi")`。
- `async` 在 Windows 上是真线程；Linux/裸机同步执行（语义一致，无并行）。

### 3.3 类

```yi
class Counter {
    var name: string = ""
    var value: int = 0
    static var instances: int = 0        // 静态字段

    init(name: string) {
        this.name = name
        Counter.instances += 1
    }

    inc(step: int = 1): void {
        this.value += step
    }

    get label(): string {                 // 属性访问器（读）
        return this.name + "=" + (string)this.value
    }

    set label(v: string) {                // 属性访问器（写）
        this.name = v
    }

    static create(name: string): Counter {
        return new Counter(name)
    }

    deinit() {                            // 对象局部变量离开作用域时自动调用
        print("释放 " + this.name)
    }
}

class Base {
    var id: int = 0
    init(id: int) { this.id = id }
    describe(): string { return "base" }
}

class Child extends Base {
    init(id: int) {
        super(id)                         // 调用父类 init
    }

    override describe(): string {
        return "child/" + (string)this.id
    }
}
```

- 字段必须在声明处给默认值（也支持在 `init` 里赋值）。
- `super(...)` 转发父类 `init`；`super.method()` 调父类方法。
- `override` 当前不做强制校验（写错只会在进度表中标注）。

### 3.4 接口

```yi
interface Logger {
    debug(msg: string): void
    info(msg: string): void
    setLevel(level: int): void
}

class ConsoleLogger {
    debug(msg: string): void { print("D " + msg) }
    info(msg: string): void { print("I " + msg) }
    setLevel(level: int): void { }
}

var l: Logger = new ConsoleLogger()      // 结构匹配即实现
l.info("hello")
```

接口方法调用走**接口表（itab）**派发；接口 id 是 `包名.接口名` 的稳定哈希。

### 3.5 枚举与别名

```yi
enum Status: int {
    Idle,
    Running,
    Stopped
}

function name(s: Status): string {
    switch s {
        case Status.Idle: return "空闲"
        case Status.Running: return "运行"
        default: return "停止"
    }
}

alias Callback function(int): void       // 函数类型别名
```

### 3.6 外部函数与导出

```yi
extern function puts(s: int): int                 // C ABI 导入（msvcrt/kernel32/ws2_32）
extern "C" function puts2(s: int): int            // 等价的显式写法

export function add(a: int, b: int): int {        // 对外可见（跨包 + PE 导出表）
    return a + b
}
```

---

## 4. 语句

### 4.1 条件与循环

```yi
if a > b {
    print("a 大")
} else if a == b {
    print("相等")
} else {
    print("b 大")
}

while n > 0 {
    n -= 1
}

for var i = 0; i < 10; i += 1 {      // C 风格（变量必须用 var 声明）
    print(i)
}

for x in xs {                        // 遍历数组
    print(x)
}

for i in 0..10 {                     // 区间（不含 10）
    print(i)
}

for i in 1..=10 {                    // 区间（含 10）
    print(i)
}

for k in map.keys() { }
for k, v in map { }
for ch in "abc" { }                  // 字符串按字符遍历

break
continue
```

### 4.2 switch

```yi
switch code {
    case 200, 201:                   // 多值分支
        print("成功")
    case 404:
        print("未找到")
    default:
        print("其它")
}
```

整数与枚举按值比较，字符串按内容比较；分支**不贯穿**，无需 `break`。

### 4.3 defer / using

```yi
function work(): void {
    defer print("收尾 1")            // 函数退出时执行（后进先出）
    defer print("收尾 2")
    print("主体")
}                                    // 输出：主体 / 收尾 2 / 收尾 1

using f = new FileHandle("a.txt") {   // 块结束自动 dispose()（其次 close()）
    f.write("hi")
}
```

### 4.4 throw

```yi
function check(n: int): void {
    if n < 0 {
        throw "负数非法"              // 走运行时 panic（退出码 2）
    }
}
```

`try/catch/finally` 目前只给出"未实现"诊断（见进度表）。

### 4.5 test 块

```yi
test "加法正确" {
    assert(add(1, 2) == 3)
}
```

用 `y --test file.y` 编译时，`test` 块由测试运行器执行。

---

## 5. 表达式

### 5.1 运算符（按优先级从高到低）

| 优先级 | 运算符 | 说明 |
| --- | --- | --- |
| 1 | `()` `[]` `.` `new` `--` | 调用、下标、成员、构造 |
| 2 | `!` `-` `~` `++` `--`（前缀） | 一元 |
| 3 | `*` `/` `%` | 乘除取余 |
| 4 | `+` `-` | 加减、字符串连接 |
| 5 | `<<` `>>` | 移位 |
| 6 | `<` `<=` `>` `>=` | 比较 |
| 7 | `==` `!=` | 相等（字符串按内容比较） |
| 8 | `&` `^` `\|` | 位运算 |
| 9 | `&&` `\|\|` | 逻辑 |
| 10 | `?:` | 三元（**避免使用**，见进度表） |
| 11 | `=` `+=` `-=` `*=` `/=` `%=` `&=` `\|=` `^=` `<<=` `>>=` | 赋值 |

```yi
var s = "a" + "b"                    // 字符串连接
var m = 7 % 3
var f = 1.5 * 2.0
var flag = a > 0 && b > 0
var bits = (1 << 4) | 3
```

### 5.2 类型转换与判定

```yi
var n = (int)f
var t = (string)n
var x = 3.9
print((int)x)                        // 截断为 3

if obj is Rect {                     // 运行期类型判定（沿描述符链 / 接口表）
    var r = obj as Rect              // 受检转换；失败时 panic
    print(r.w)
}
```

### 5.3 数组/映射字面量

```yi
var xs: Array<int> = [1, 2, 3]
var m: Map<string, int> = {"a": 1, "b": 2}
var nested: Array<Array<int>> = [[1], [2, 3]]
```

### 5.4 函数值间接调用

```yi
function tick(): void { print("tick") }

var fp = tick               // 顶层函数名求值为函数地址（int）
Call(fp)                    // 无参间接调用

function body(n: int): void { print(n) }
Call1(body, 42)             // 一个整型实参的间接调用
```

`Call`/`Call1` 是线程入口桩、任务入口等基础设施的实现手段。

---

## 6. 模块、包与可见性

### 6.1 包名

文件放在 `modules/<包名>/` 下，包名就是一级目录名（`modules/net/http/client.y`
仍然属于 `net` 包）。`runtime/` 与工程自身代码（如 `compiler/`、用户程序）包名为空。

符号带包名前缀（`_YI_F_net_net_listen` 等），跨包同名不冲突。

### 6.2 import

```yi
import core                              // 包导入：core.xxx / 裸名均可
import "lib/util.y"                      // 路径导入：把源文件并入编译单元
import core as c                         // 别名：c.arr_sum
import core { arr_sum, str_join }        // 选择性导入
```

### 6.3 export 与可见性规则（强制）

**除 `runtime` 外，顶层声明默认只在所属包内可见**；跨包使用必须 `export`：

```yi
// modules/mathx/util.y（包名 mathx）
export function clamp(v: int, lo: int, hi: int): int { ... }   // 外部可调用
function internalHelper(): int { ... }                          // 仅 mathx 内可用
export class Vec2 { ... }
export enum Mode { FAST, SAFE }
export var g_version: int = 1
```

| 引用方 | 被引用符号 | 是否允许 |
| --- | --- | --- |
| 同包文件 | 任意 | 允许 |
| `runtime` 包 | 任意 | 允许（运行时豁免） |
| 空包（用户程序 / 编译器自身） | 空包符号 | 允许 |
| 空包或其它包 | modules 包中**带 export** 的符号 | 允许 |
| 空包或其它包 | modules 包中**未 export** 的符号 | **报错 `S0060`** |

```bash
$ ./bin/y.exe app.y modules/log/log.y
app.y:2:33: error[S0060]: 'log.LogLevel' 未导出：跨包使用需要在声明处加 export
```

`export` 同时决定 Windows PE 的导出表（`.edata`，可被 `GetProcAddress` 按名取到）。

---

## 7. 工程文件 `y.mod`

```yaml
name: demo
version: 1.0.0
description: 演示工程
arch: x64
platform: windows
entry: src/main.y
output: out/demo.exe

modules:
  - runtime

sources:
  - src/main.y
  - src/util.y
```

```bash
./bin/y.exe build              # 按当前目录的 y.mod 编译（源文件写进 sources）
./bin/y.exe info --info        # 打印工程信息
./bin/y.exe clean              # 清理库缓存 .yar、输出（.exe/.dbg/.map）与中间产物
```

---

## 8. 运行时与标准库速查

### 8.1 内置命名空间

```yi
print("a", 1, true)                  // 自动以空格分隔、行尾换行
assert(n > 0)
panic("致命错误")

Math.abs(-3)  Math.max(1, 2)  Math.sqrt(9.0)  Math.pow(2.0, 10.0)
Number.parseInt("42")  Number.parseFloat("1.5")
Date.now()  Date.format(...)  Timer.sleep(ms)
os.argc()  os.argv(0)  os.getenv("PATH")  os.getcwd()  os.getpid()
os.exit(0)  os.exec("cmd")  os.mkdir("dir")  os.setenv("K", "V")
File.exists(p)  File.readAll(p)  File.readBytes(p)  File.writeText(p, s)
File.appendText(p, s)  File.remove(p)  File.size(p)  File.listDir(dir)
File.open(p, mode)  File.read(h, buf, n)  File.write(h, buf)
File.seek(h, off, whence)  File.close(h)  File.flush(h)
```

`File.listDir(dir)` 返回以 `"\n"` 分隔的文件名（跳过 `.` 与 `..`），目录不可读返回空串。

### 8.2 字符串方法

```
length  isEmpty  trim  toUpperCase  toLowerCase  contains  startsWith  endsWith
indexOf  charCodeAt  charAt  substring(start, len)  replace  split  toInt  toFloat
toString
```

### 8.3 标准库包（`modules/`）

| 包 | 常用符号 |
| --- | --- |
| `core` | `str_join/str_split/str_repeat/trimLeft/trimRight/str_replace/str_reverse`、`arr_sum/arr_max/arr_min/arr_sortedInts/arr_joinInts` |
| `math` | `math_isPrime/factorial/gcd/lcm/clampInt/roundTo/hypot` |
| `time` | `time_nowMs/formatNow/formatDate/sleepMs/bench` |
| `log` | `LogLevel`、`Logger` 接口、`DefaultLogger`、`log_setDefault`、`log_info/log_warn/log_error` |
| `fs` | `path_join/dir/base/ext`、`FileStream`、`file_readText/writeText/readLines/copy` |
| `stream` | `Stream/Reader/Writer/Seeker/Flusher/Closer` 接口、`MemoryStream`、`BufferedReader/Writer`、`stream_copy/readLine/writeText` |
| `os` | `os_info_platform/cwd/pid/env/summary/mkdir/run/exit` |
| `encoding` | `Encoder/Decoder` 接口、`encoding_transcode`、`base64_encode/decode`、`json_*`、`yaml_*` |
| `testing` | `TestRun`（`expectInt/expectStr/expectTrue/section/report`） |
| `thread` / `sync` | `Thread.start/join/sleep`、`Mutex`、`Semaphore`、`SyncEvent` |
| `net` | `NetStream`、`TcpListener/tcp_connect`、`UdpSocket/UdpPacket`、`UnixListener/unix_connect`、HTTP（`HttpServer/HttpHandler/http_get/http_post`）、`MqttClient` |

这些包对外符号全部带 `export`；未导出的都是内部实现细节。

---

## 9. 对象生命周期与错误处理

- 对象是**引用**语义，堆分配不回收（无 ARC）。
- `deinit()` 在**对象类型的局部变量**离开作用域时逆序自动调用（`nil` 跳过）。
- `weak var w = obj` 是"非拥有引用"：可指向对象或 `nil`，离开作用域不触发 `deinit`。
- `throw "msg"` / `panic("msg")` 触发运行时 panic：打印消息并以退出码 2 结束。
- 编译器的诊断带错误码（`S0012`、`C0005` 等）、行列与摘要。

---

## 10. 编译与工具

```bash
bash build.sh                                   # stage-0 + 编译器 + 调试器
bash compiler/build.sh                          # 仅编译器（自举链）
bash debugger/build.sh                          # 仅调试器

./bin/y.exe hello.y -o hello.exe                # 编译 + 链接（自带后端）
./bin/y.exe build                               # 按 y.mod 构建
./bin/y.exe clean                               # 清理缓存与输出
./bin/y.exe --emit=tokens file.y                # 词法单元
./bin/y.exe --emit=ast file.y                   # 语法树
./bin/y.exe --emit=asm file.y -o out/hello      # 汇编文本
./bin/y.exe --emit=obj file.y -o out/hello.o    # COFF 目标文件
./bin/y.exe --emit=check file.y                 # 只做前端 + 语义检查
./bin/y.exe --test file.y -o test.exe           # 启用 test 块
./bin/y.exe --no-cache file.y -o a.exe          # 关闭 .yar 缓存
./bin/y.exe -O2 / -Os / --no-opt file.y         # 优化等级
./bin/y.exe --arch x64 --platform linux file.y  # 目标矩阵
./bin/y.exe --list-targets
./bin/y.exe --lib modules/log/log.y -o log.yo
```

---

## 11. 语法实现进度表

图例：✅ 已实现（有回归示例） · ◐ 部分实现 / 有约束 · ⚠ 仅诊断（给出明确错误） · ❌ 未实现

### 11.1 词法与字面量

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| 行注释 / 块注释 | ✅ | |
| 十进制/十六进制/二进制/八进制整数、下划线分隔 | ✅ | |
| 浮点（含指数） | ✅ | |
| 字符串转义（`\n \r \t \" \\ \xNN`） | ✅ | UTF-8 按字节索引 |
| `true` / `false` / `nil` | ✅ | |
| 区间 `a..b` | ✅ | `for` 与数组场景 |
| 字符型字面量（`'a'`） | ❌ | 用 `charCodeAt`/`charAt` 代替 |

### 11.2 类型

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| `int` / `uint` / `float` / `bool` / `string` / `void` | ✅ | 均按 64 位存储 |
| `int8/16/32`、`float32` | ◐ | 接受类型名，但宽度统一 64 位 |
| `any` | ✅ | 输出时运行时判定 |
| `Array<T>` / `Map<K,V>` / `Set<T>` / `List<T>` | ✅ | `runtime/` 泛型类（擦除） |
| `Buffer` / `Bytes` / `Error` / `Event` | ✅ | `runtime/` 类 |
| `class` / `struct` / `interface` / `enum` / `alias` | ✅ | |
| `T[]` 动态数组、`T[N]` 固定数组 | ◐ | `T[N]` 按动态数组处理 |
| 函数类型 `function(A): R` | ✅ | 形参/变量；命名函数赋给函数类型值 ❌（用接口或 `Call`） |
| 泛型类 `class Box<T>` | ✅ | 类型参数按擦除（16 字节装箱） |
| 泛型函数（单态化） | ✅ | 调用点推断并克隆函数体 |
| 泛型接口 | ❌ | |
| `Ptr<T>` / `&` / `*` / `unsafe` | ❌ | |
| `Object` 根类型 | ◐ | 按 `any` 处理 |

### 11.3 声明

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| `var` / `let` / `const`（局部与顶层全局） | ✅ | `const` 不强制不可变 |
| `function`（含默认参数、命名实参、`void`） | ✅ | |
| 泛型函数 `function f<T>(...)` | ✅ | `where` 约束见下 |
| `inline function` | ✅ | 仅"单 `return` 表达式"的顶层函数会被展开 |
| `async function` / `await` | ✅ | Windows 真线程；Linux/裸机同步 |
| `class`（字段、`init`、方法、静态方法/字段） | ✅ | |
| 继承 `extends` / `super(...)` / `super.method()` | ✅ | |
| `override` | ◐ | 语法接受；不强制校验父类方法是否存在 |
| 属性访问器 `get` / `set` | ✅ | 含复合赋值 |
| `deinit()` | ✅ | 局部对象离开作用域自动调用 |
| `weak var` | ✅ | 非拥有引用，不触发 deinit |
| `interface` + 结构匹配实现 | ✅ | itab 派发，id 为名字哈希 |
| `implements` 显式声明 | ◐ | 语法接受，语义按结构匹配（不校验） |
| 接口继承/聚合（接口 `extends` 接口） | ❌ | |
| `enum`（显式值、自增、`switch`） | ✅ | |
| `struct` 固定布局检查 | ◐ | 与 `class` 同布局；非定长字段检查只在初代编译器 `by` 生效 |
| `alias`（含函数类型别名） | ✅ | 别名不产生运行时类型 |
| `extern function` / `extern "C"` | ✅ | 按名导入 msvcrt/kernel32/ws2_32 |
| `export`（函数/类/接口/枚举/别名/全局） | ✅ | 跨包可见性 + PE 导出表 |
| `public` / `private` 修饰符 | ⚠ | 保留字，未实现（统一用 `export`） |
| 函数重载 | ⚠ | 同名后声明覆盖前声明（不做重载解析） |
| 可变参数 `...` | ◐ | 语法与签名支持，函数体内按 `Array` 使用 |
| 泛型约束 `where T: I` | ◐ | 解析并校验接口存在；不做类型强制 |

### 11.4 语句

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| `if/else if/else` | ✅ | |
| `while` | ✅ | |
| C 风格 `for` | ✅ | |
| `for in`（Array / Set / Map / string / Range） | ✅ | Map 支持 `for k, v in m` |
| `break` / `continue` | ✅ | 不支持带标签 |
| `switch`（整数/字符串/枚举、多值 `case`、`default`） | ✅ | 不贯穿 |
| `return` | ✅ | |
| `defer`（语句与块） | ✅ | 后进先出，`return` 也执行 |
| `using` | ✅ | 块结束 `dispose()` → `close()` |
| `throw` | ✅ | 走运行时 panic（退出码 2） |
| `try` / `catch` / `finally` | ⚠ | 给出"未实现"诊断 |
| `test "..."` 块 | ✅ | `y --test` 启用 |
| `run`（并发块） | ❌ | 保留字 |
| 解构声明 `var (a, b) = ...` | ⚠ | 诊断 |

### 11.5 表达式

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| 算术 / 比较 / 逻辑 / 位运算 / 移位 | ✅ | |
| 字符串 `+` 连接、`==` 内容比较 | ✅ | |
| 前缀 `- ! ~`、`++/--` | ✅ | |
| 赋值与复合赋值 | ✅ | |
| 三元 `?:` | ⚠ | 语法可解析，但初代编译器路径有误编译风险，**建议用 if/else** |
| 强转 `(T)x` | ✅ | 数值/字符串/对象 |
| `is` / `as` | ✅ | `as` 失败 panic |
| 成员访问 / 方法调用 | ✅ | 虚表 / 接口表派发 |
| 下标 `a[i]`（读写） | ✅ | |
| `new T(...)` | ✅ | |
| 数组/映射字面量 | ✅ | |
| Lambda / 捕获闭包 | ✅ | 闭包 `env` 结构 |
| 顶层函数名作值（`var fp = f`） | ✅ | 求值为函数地址（`int`） |
| `Call(fp)` / `Call1(fp, n)` | ✅ | 无参 / 一个整型实参的间接调用 |
| 函数重载解析 | ⚠ | 不支持 |
| `?.` / `??` 等空安全运算符 | ❌ | |

### 11.6 模块与可见性

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| 包（`modules/<包>`）+ 符号前缀 | ✅ | 一包一编译单元 + `.yar` 缓存 |
| `import 包名` / `import 包 as 别名` / `import 包 { 成员 }` | ✅ | |
| `import "路径"` 源文件并入 | ✅ | 递归展开 |
| `export` 跨包可见性（runtime 豁免） | ✅ | 未导出报 `S0060` |
| 选择性导入的存在性校验 | ✅ | 报 `S0047` |
| ELF 导出表 | ❌ | PE 已实现 |
| 独立编译的模块 ABI（非"合并编译单元"） | ❌ | 当前按包合并 |
| 循环 import | ◐ | 路径导入递归展开，循环仅做去重 |

### 11.7 运行时与标准库

| 能力 | 状态 | 说明 |
| --- | --- | --- |
| `print` / `assert` / `panic` | ✅ | 自动空格分隔、UTF-8 输出 |
| `Math` / `Number` / `Date` / `Timer` | ✅ | Linux 侧为纯 YI 数学实现 |
| `os`（参数/环境/目录/退出/执行） | ✅ | |
| `File`（文本/二进制/句柄 IO/目录列举） | ✅ | 流式实现 |
| `Array` / `Map` / `Set` / `List` 方法 | ✅ | `add/get/set/keys/values/size/has/remove/insert/clear` |
| `Buffer` / `Bytes` | ✅ | 小端读写、`appendBytes`、`textAt` |
| 统一流 `stream`（FileStream/NetStream/MemoryStream/缓冲流） | ✅ | `stream_copy` 可跨流复制 |
| `thread` / `sync` | ◐ | Windows 实测；Linux 无线程（`start` 返回 0） |
| `net`（TCP/UDP/Unix 域/HTTP/MQTT） | ◐ | Windows 实测；Linux 交叉编译通过、未实机运行 |
| `encoding`（Encoder/Decoder + base64/json/yaml） | ✅ | 扁平 JSON/YAML 子集 |
| `log`（Logger 接口 + 可替换默认日志） | ✅ | |
| `testing`（TestRun） | ✅ | |
| ARC / 垃圾回收 | ❌ | 堆对象不回收 |
| 异常（`try/catch`） | ⚠ | 诊断 |

### 11.8 编译器与工具

| 能力 | 状态 | 说明 |
| --- | --- | --- |
| 自举（`y` 编译自身，stage-2 = stage-3） | ✅ | `cmp` 不动点校验 |
| 自带 x86-64 汇编器 + COFF 写出 | ✅ | |
| 自带 PE32+ 链接器（导入表/导出表/入口桩） | ✅ | 固定基址，无 `.reloc` |
| 自带 ELF64 链接器 | ✅ | 静态、无动态依赖 |
| x86 / arm64 / arm / riscv64 汇编器 | ◐ | 只产出 `.o`（链接器未接） |
| 库缓存 `.yar`（源哈希 + 编译器指纹 + 接口签名） | ✅ | |
| AST 优化器（折叠/化简/死代码/内联…） | ✅ | `-O2` 默认 |
| `y build` / `y clean` | ✅ | 按 `y.mod` 构建 / 清理 |
| 调试信息 `.dbg` + 调试器 `ydb` | ◐ | 函数级符号 + 行表（部分） |
| `--emit=tokens/ast/asm/obj/check` | ✅ | |
| 包管理器 / 增量模块编译 / 链接外部静态库 | ❌ | |

---

## 附：最小可运行程序合集

```yi
// 1) 命令行参数
function main(): void {
    var i = 1
    while i < os.argc() {
        print(i, os.argv(i))
        i += 1
    }
}

// 2) 面向对象 + 接口
interface Greeter { greet(): string }

class Chinese {
    greet(): string { return "你好" }
}

function hello(g: Greeter): void { print(g.greet()) }

function main(): void { hello(new Chinese()) }

// 3) 泛型函数
function maxOf<T>(xs: Array<T>, less: function(T, T): bool): T {
    var best = xs[0]
    for x in xs {
        if less(best, x) {
            best = x
        }
    }
    return best
}
```

更多完整示例见 `examples/`（`basics/` 语法逐项、`stdlib/` 每个标准库模块、
`apps/` 综合应用），全部由 `bash examples/run_all.sh` 编译运行并与期望输出比对。
