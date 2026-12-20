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
| `byte` | 字节（等价 `uint8`；`byte[]` 的元素宽度为 1 字节） | `65` |

`int8/16/32`、`float32` 会被统一按 64 位存储（宽度不独立，见进度表）。

### 2.2 原生数组 `type[]` / `type[n]`

`type[]` 是**原生数组**（`runtime/array.y` 的 `Array<T>`，编译期自动实例化），
元素**不装箱**、按宽度紧凑存放：`byte`/`uint8`/`int8`/`bool` 为 1 字节，
其余受支持类型（`int`/`uint`/`float`/`string`/类引用）为 8 字节。

**长度不可变**：长度在 `new` 时确定，之后没有 `push/pop` 之类的原地增长方法；
需要"变化"时用 `+` / `concat` / `slice` / `map` / `filter` **产生新数组**。
需要可增长集合时用 `Vector<T>`，或运行时类 `Buffer`（字节累加）。

```yi
var buf: byte[] = new uint8[128]         // 定长分配：128 字节，length = cap = 128
print(buf.length)                        // 长度（元素个数，只读）
print(buf.cap)                           // 容量（等价于长度，只读）
buf[0] = 65                              // 下标读写（越界读得 0，越界写忽略）
print(buf[0])

var fx: int[4] = new int[4]              // 定长写法 type[n]（初始长度 n）
var nums: int[] = [1, 2, 3]              // 字面量按声明类型生成原生数组
var more = nums + [4, 5]                 // 拼接：产生新数组，nums 不变
print(more.join(","))                    // 1,2,3,4,5
print(nums.concat(more).length)          // 同一语义的方法形式
for v in more { }                        // 按下标顺序遍历

more.foreach(function(v: int): void { print(v) })
var squares = nums.map(function(v: int): int { return v * v })
var big = nums.filter(function(v: int): bool { return v > 1 })
var sum = nums.reduce(0, function(a: int, b: int): int { return a + b })
print(more.slice(1, 2).join(","))        // 切片（新数组）
print(more.indexOf(1) + more.contains(2)) // 查找
```

其它成员：`isEmpty()`、`get(i)`、`set(i,v)`、`first()`、`last()`、`indexOf(v)`、
`contains(v)`、`concat(other)`、`slice(begin,cnt)`、`map/filter/reduce/foreach`、`join(sep)`，
以及字节视图 `getUint8(i)`、`setUint8(i,v)`、`text()`、`textAt(off,cnt)`；
字符串与 `byte[]` 互转用 `bytes_ofString(s)` 与 `b.text()`。

说明：

* 写 `a.length = n` / `a.cap = n` 会报 `S0067`（原生数组的元信息只读）。
* 元素宽度只有 1 字节与 8 字节两种，`uint16/int16/uint32/int32/float32` 的数组
  也按 8 字节存放；`byte[]` 与 `int[]` 是不同布局，实参传给形参报 `S0066`、
  互相拼接报 `S0066`；与非原生数组拼接报 `S0068`。
* 高阶方法（`foreach/map/filter/reduce`）的回调参数是**原始值 int**（引用元素是裸指针），
  因此原生数组适合基础类型；需要装箱语义时用 `Vector<T>`。
* 数组字面量在没有原生数组上下文时仍是 `Vector<T>`（装箱容器）。

### 2.3 内置容器与对象类型

这些类型不是编译器魔法，而是 `runtime/*.y` 里的 YI 类（`Vector`/`Map`/`Set`/`List`
是泛型类，类型参数按**擦除**处理）：

```yi
var xs: Vector<int> = [1, 2, 3]          // 数组字面量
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

var buf = new Buffer()                   // 字节缓冲（编译器输出等二进制拼装用）
buf.writeUint8(0x41)
buf.writeUint32(0x12345678)
print(buf.length())
print(buf.getUint8(0))
print(buf.text())                        // 按字节转字符串

var e = Error.of("消息")                 // 错误对象（Error.of 包装）
var ev = new Event()                     // 事件（set/reset/isSet/wait/waitTimeout）
```

> `Buffer` 仍是运行时类，但 **stream 接口不再使用它**：`Stream.read/write` 的
> 字节载体统一为 `byte[]`（见 8.3）。

### 2.4 类、结构体、接口、枚举、别名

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

### 2.5 函数类型与泛型

```yi
function apply(x: int, f: function(int): int): int {   // 函数类型形参
    return f(x)
}

var inc = function(v: int): int { return v + 1 }       // 匿名函数（闭包）
print(apply(1, inc))

function firstOf<T>(xs: Vector<T>): T {                 // 泛型函数
    return xs[0]
}

class Box<T> {                                         // 泛型类
    var v: T

    init(v: T) { this.v = v }

    get(): T { return this.v }
}
```

> 函数类型值按"闭包"表示（`env[0]` 是代码地址）。**匿名函数/lambda 可以自由传递**；
> 顶层命名函数不能直接当值（诊断 `S0062`），需要回调时用接口（如 `HttpHandler`）或
> 用匿名函数包装：`function(): void { f() }`。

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

function sum(xs: Vector<int>): int {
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
- `async` 也可以修饰**方法**（`async function f()` / `async f()`），`main` 也可以声明为
  `async function main()`，入口会直接同步跑完它，因此可以在顶层用 `await`：

```yi
class Api {
    async load(id: int): string { return "data" + (string)id }
}
var a = new Api()
print(await a.load(7))
```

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

### 3.7 注解 `@meta` 与反射

在 `class` / `struct` 前写 `@meta`，编译器会为该类型生成**元数据表**
（类型名 + 每个字段的名字/类型标签/偏移），挂到类型描述符的 `[64]` 槽。

```yi
@meta
class User {
    var id: int = 0
    var name: string = ""
    var score: float = 0.0
    var active: bool = false
    var tags: Vector<string> = []
}

var u = new User()
u.id = 7
u.name = "yi"

print(meta_describe(u))     // User { id: int, name: string, score: float, ... }
print(json_encodeAny(u))    // {"id":7,"name":"yi","score":0,"active":false,"tags":[]}
print(yaml_encodeAny(u))    // id: 7 ...
```

反射分两层，都在 `modules/reflect/` 包：`meta.y`（元数据与字段读写）、`reflect.y`（JSON / YAML 编解码）。

| 函数 | 说明 |
| --- | --- |
| `meta_has(obj)` | 是否带 `@meta` 元数据 |
| `meta_typeName(obj)` | 类型名 |
| `meta_fieldCount(obj)` / `meta_fieldName(obj, i)` | 字段个数 / 第 i 个字段名 |
| `meta_fieldTag(obj, i)` / `meta_fieldElemTag(obj, i)` | 字段标签 / 元素标签 |
| `meta_fieldElem2Tag(obj, i)` | `Map<K,V>` 的值类型标签 |
| `meta_describe(obj)` | 自动生成的类型说明文本 |
| `meta_getInt/getFloat/getBool/getStr` | 按字段名读 |
| `meta_setInt/setFloat/setBool/setStr` | 按字段名写 |
| `json_encodeAny(obj)` / `json_decodeInto(text, obj)` | 反射版 JSON 编解码 |
| `yaml_encodeAny(obj)` / `yaml_decodeInto(text, obj)` | 反射版 YAML 编解码 |

`meta_*` 在 `modules/reflect/meta.y`；`json_encodeAny` / `json_decodeInto` / `yaml_encodeAny` / `yaml_decodeInto` 在 `modules/reflect/reflect.y`（依赖 `encoding` 包的 JSON/YAML 解析）。

字段标签：`0 int`、`1 uint`、`2 float`、`3 bool`、`4 string`、`5 array`、
`6 map`、`7 set`、`8 object`、`9 any`。

`Map` / `Set` 字段在元数据里带两个元素标签（键类型、值类型），编码为 JSON 对象 /
数组，解码时按标签还原：

```yi
@meta
class Env {
    var tags: Set<string> = new Set<string>()
    var limits: Map<string, int> = new Map<string, int>()
}

var env = new Env()
env.tags.add("web")
env.limits["cpu"] = 4
print(json_encodeAny(env))    // {"tags":["web"],"limits":{"cpu":4}}
print(meta_describe(env))     // Env { tags: Set<string>, limits: Map<string,int> }

var back = new Env()
json_decodeInto("{\"tags\":[\"a\"],\"limits\":{\"cpu\":8,\"mem\":16}}", back)
```

能力边界：

- 标量、字符串、数组（元素按装箱标签）、`Map` / `Set`、嵌套 `@meta` 对象可编解码；
- `Map` / `Set` 的键与元素支持标量、字符串（对象/嵌套容器作为元素值暂不支持）；
- 解码是**增量填充**：JSON 里出现的键被写入/覆盖，未出现的键保留原值；
- 解码按"字段名 + 顶层键"填充，嵌套对象要求该字段已是非 `nil` 实例；
- YAML 的 `Map` / `Set` 值使用行内 JSON 语法（`limits: {"cpu":4}`、`tags: ["a","b"]`）；
- 未标 `@meta` 的类型：`meta_describe` 返回 `<无 @meta>`，`json_encodeAny` 返回 `"<无 @meta>"`。

```yi
var u2 = new User()
json_decodeInto("{\"id\":42,\"name\":\"abc\",\"active\":true}", u2)
print((string)u2.id + " " + u2.name)      // 42 abc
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

### 4.4 throw / try / catch / finally

`throw` 只接受 `Error`（及派生类）对象；`catch (e)` 省略类型时，`e` 的静态类型就是 `Error`，
可以直接调用 `e.message()` / `e.stack()`。

```yi
function check(n: int): void {
    if n < 0 {
        throw Error.of("负数非法")        // 未捕获时打印消息并以退出码 2 结束
    }
}

try {
    check(-1)
} catch (e) {                            // 省略类型 → Error
    print("捕获：" + e.message())
    print(e.stack())                     // throw 时采集的调用栈（#序号 0x返回地址）
} finally {
    print("无论成败都执行")
}
```

- 需要按类型分流时可写 `catch (e: MyError)`，运行期按类型描述符判定，不匹配继续尝试下一个 `catch`；
- `finally` 在正常出口与异常出口都会执行；
- `throw` 会在展开栈之前调用 `Error.capture()`，把帧链上的返回地址记进 `e.stack`，
  配合产物旁的 `.map` 可以还原函数名。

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
var xs: Vector<int> = [1, 2, 3]
var m: Map<string, int> = {"a": 1, "b": 2}
var nested: Vector<Vector<int>> = [[1], [2, 3]]
```

### 5.4 函数值（闭包）与底层间接调用

语言层不再有"函数名即地址"的规则：需要函数值时用匿名函数（闭包）。

```yi
var f = function(n: int): int { return n + 1 }
print(f(41))
```

只有运行时/线程入口这类基础设施才需要裸函数地址，使用 `Memory.fnAddr`：

```yi
Memory.fnAddr(rt_task_entry)   // 顶层函数名的地址（仅底层代码使用）
```

间接调用的底层原语（`rt_invoke0` / `rt_invoke1`）只在 `runtime` 包内可见，
由线程入口桩使用；用户代码通过 `Thread.start(闭包)` 或 `async` 函数表达并发。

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

**所有包（含 `runtime`）的顶层声明默认只在所属包内可见**；跨包使用必须 `export`：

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
| 同包文件 | 任意（`private` 除外） | 允许 |
| 空包（用户程序 / 编译器自身） | 空包符号 | 允许 |
| 任意包 | 其它包中**带 export** 的符号 | 允许 |
| 任意包 | 其它包中**未 export** 的符号 | **报错 `S0060`** |
| 其它文件 | 顶层 `private` 声明 | **报错 `S0064`** |
| 类外 | 类的 `private` 成员 | **报错 `S0065`** |

`private` 是比"包内可见"更严格的可见性：

```yi
private function helper(): int { return 7 }     // 仅本文件可见

class Account {
    private var balance: int = 0                // 仅 Account 内可见
    balanceOf(): int { return this.balance }    // 类内访问正常
}
```

```bash
$ ./bin/y.exe app.y modules/log/log.y
app.y:2:33: error[S0060]: 'log.LogLevel' 未导出：跨包使用需要在声明处加 export
```

工程自身代码（包名为空）里的 `export` 会进 Windows PE 导出表（`.edata`，
可被 `GetProcAddress` 按名取到）；库/运行时里的 `export` 只表示跨包可见。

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

`modules:`（或 `deps:`）列出依赖的包名，`y build` 会自动把
`modules/<包>/` 下的全部 `.y`（含子目录，如 `net/http`、`net/mqtt`）加入编译单元；
`runtime` 指仓库根目录的运行时。平台后缀不匹配的文件（`*_linux.y` 等）会自动跳过。

```bash
./bin/y.exe build              # 按当前目录的 y.mod 编译（entry + sources + modules）
./bin/y.exe info --info        # 打印工程信息
./bin/y.exe clean              # 清理库缓存 .yar、输出（.exe/.dbg/.map）与中间产物
```

---

## 8. 运行时与标准库速查

### 8.1 内置命名空间

```yi
print("a", 1, true)                  // 自动以空格分隔、行尾换行
assert(n > 0)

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
| `fs` | `path_join/dir/base/ext`、`FileStream`、`file_readText/writeText/readLines/copy`（async）与 `file_readText_sync/...`（同步） |
| `stream` | `Stream/Reader/Writer/Seeker/Flusher/Closer` 接口（字节载体为定长 `byte[]`，内部累加用 `Buffer`）、`MemoryStream`、`BufferedReader/Writer`、`stream_copy/readLine/writeText` |
| `os` | `os_info_platform/cwd/pid/env/summary/mkdir/run/exit` |
| `encoding` | `Encoder/Decoder` 接口、`encoding_transcode`、`base64_encode/decode`、`json_*`、`yaml_*` |
| `reflect` | `@meta` 元数据与字段反射 `meta_*`；反射编解码 `json_encodeAny` / `json_decodeInto` / `yaml_encodeAny` / `yaml_decodeInto` |
| `testing` | `TestRun`（`expectInt/expectStr/expectTrue/section/report`） |
| `thread` / `sync` | `Thread.start/join/sleep`、`Mutex`、`Semaphore`、`SyncEvent` |
| `net` | `NetStream`、`TcpListener/tcp_connect(await)`、`UdpSocket/UdpPacket`、`UnixListener/unix_connect(await)`、HTTP（`HttpServer/HttpHandler/http_get/http_post`，await）、`MqttClient`（connect/publish/subscribe/next/ping 均 async，另有 `*Sync`） |

这些包对外符号全部带 `export`；未导出的都是内部实现细节。

### 8.4 异步 IO 约定（async / xxxSync）

文件与网络的阻塞接口以 **async 优先**：默认名字返回任务，用 `await` 取结果；
同一能力另有 `xxxSync` 同步版本，供入口初始化或同步适配层使用。

```yi
async function main(): int {
    await file_writeText("a.txt", "hi
")          // 文件：写（工作线程执行）
    print(await file_readText("a.txt"))             // 文件：读
    print((string)await file_lineCount("a.txt"))     // 文件：行数

    print((string)file_size_sync("a.txt"))           // 同步版本：不产生任务

    var st = await tcp_connect("127.0.0.1", 80)     // 网络：连接
    if st != nil {
        st.write(...)                               // NetStream 的数据收发是同步原语
        st.close()
    }
    var resp = await http_get("http://127.0.0.1:8080/x")
    return 0
}
```

对应关系：

| 异步（默认） | 同步 |
| --- | --- |
| 顶层函数 `file_readText/writeText/readLines/writeLines/copy/appendLine/lineCount/countIn/head/move/size/readOr/ensureDir` | 同名加 `_sync` 后缀（如 `file_readText_sync`） |
| 顶层函数 `tcp_connect` / `unix_connect` | `tcp_connect_sync` / `unix_connect_sync` |
| 顶层函数 `http_get/http_getWith/http_post/http_request` | 同名加 `_sync` 后缀 |
| 类成员 `TcpListener.accept` / `UnixListener.accept` | `acceptSync` |
| 类成员 `MqttClient.connect/publish/subscribe/next/ping` | 同名加 `Sync` 后缀 |

命名约定：**顶层函数用 `_sync` 后缀，类成员用 `Sync` 后缀**（成员名保持驼峰风格）。

`Stream` 接口上的 `read/write/seek/flush/close` 是同步原语层（异步版本在其上包一层），
`NetStream.write/read` 同理。无线程平台（linux/none）的 async 调用由运行时同步执行，
语义一致，只是没有并行。

---

## 9. 对象生命周期与错误处理

- 对象是**引用**语义，内存由 **ARC（引用计数）** 自动回收：
  - 局部变量、字段、全局、闭包捕获、容器元素各自持有一份计数；离开作用域 /
    覆写字段 / 容器销毁时归还计数，归零即释放对象与其持有的缓冲。
  - 分配器按 size class 复用空闲块（`rt_free` 挂回链表），回收后的内存会被后续
    同尺寸分配直接复用，不还给操作系统。
  - 一次性临时量（拼接、`(string)` 格式化、字面量、容器字面量、`new`）在语句 /
    调用结束后即释放，不再累积。
- 已知边界（保守策略：宁可晚释放，不可提前释放）：
  - **循环引用不会回收**（没有追踪式 GC），需要时请用 `weak` 手工断开；
  - 容器/字段里的元素在"删除、覆盖、从未赋过值"以外的路径上可能多留一份计数；
  - 全局变量与 `any`/`ptr` 装箱的值不参与计数，长期持有请自行复用。
- `deinit()` 在**对象类型的局部变量**离开作用域时逆序自动调用（`nil` 跳过）。
- `weak var w = obj` 是"非拥有引用"：可指向对象或 `nil`，离开作用域不触发 `deinit`，
  也不增加引用计数。
- 未捕获的 `throw Error.of("msg")` 打印消息并以退出码 2 结束（`panic` 已移除）。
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
| `Vector<T>` / `Map<K,V>` / `Set<T>` / `List<T>` | ✅ | `runtime/` 泛型类（擦除） |
| `byte` | ✅ | 等价 `uint8`；`byte[]` 元素宽度 1 字节 |
| `Buffer` / `Error` / `Event` | ✅ | `runtime/` 类（stream 已改用 `byte[]`） |
| `class` / `struct` / `interface` / `enum` / `alias` | ✅ | |
| `T[]` / `T[N]` 原生数组 | ✅ | `Array<T>`（`runtime/array.y`），元素不装箱、按宽度紧凑存放；**长度不可变**，`a + b` 拼接产生新数组 |
| 函数类型 `function(A): R` | ✅ | 形参/变量；命名函数赋给函数类型值 ❌（用接口或 `Call`） |
| 泛型类 `class Box<T>` | ✅ | 类型参数按擦除（16 字节装箱） |
| 泛型函数（单态化） | ✅ | 调用点推断并克隆函数体 |
| 泛型接口 | ❌ | 接口可用类型参数以外的普通类型；泛型接口未实现 |
| `Ptr<T>` / `&` / `*` / `unsafe` | ❌ | |
| `Object` 根类型 | ◐ | 按 `any` 处理 |

### 11.3 声明

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| `var` / `let` / `const`（局部与顶层全局） | ✅ | `const` 不强制不可变 |
| `function`（含默认参数、命名实参、`void`） | ✅ | |
| 泛型函数 `function f<T>(...)` | ✅ | `where` 约束见下 |
| `inline function` | ✅ | 仅"单 `return` 表达式"的顶层函数会被展开 |
| `async function` / `await` | ✅ | 顶层函数、方法、`async main`；Windows 真线程，Linux/裸机同步执行 |
| `class`（字段、`init`、方法、静态方法/字段） | ✅ | |
| 继承 `extends` / `super(...)` / `super.method()` | ✅ | |
| `override` | ◐ | 语法接受；不强制校验父类方法是否存在 |
| 属性访问器 `get` / `set` | ✅ | 含复合赋值 |
| `deinit()` | ✅ | 局部对象离开作用域自动调用 |
| `weak var` | ✅ | 非拥有引用，不触发 deinit |
| `private`（顶层声明 / 类成员） | ✅ | 仅本文件 / 本类可见，违者 `S0064` / `S0065` |
| `interface` + 结构匹配实现 | ✅ | itab 派发，id 为名字哈希 |
| `implements` 显式声明 | ◐ | 语法接受，语义按结构匹配（不校验） |
| 接口继承/聚合（`interface A extends B, C`） | ✅ | 父接口方法合入子接口，结构匹配自动满足 |
| `enum`（显式值、自增、`switch`） | ✅ | |
| `struct` 固定布局检查 | ◐ | 与 `class` 同布局；非定长字段检查只在初代编译器 `by` 生效 |
| `alias`（含函数类型别名） | ✅ | 别名不产生运行时类型 |
| `extern function` / `extern "C"` | ✅ | 按名导入 msvcrt/kernel32/ws2_32 |
| `export`（函数/类/接口/枚举/别名/全局） | ✅ | 跨包可见性；工程自身代码的 export 另进 PE 导出表 |
| `public` / `private` 修饰符 | ⚠ | 保留字，未实现（统一用 `export`） |
| 函数重载 | ⚠ | 同名后声明覆盖前声明（不做重载解析） |
| 可变参数 `...` | ◐ | 语法与签名支持，函数体内按 `Vector` 使用 |
| 泛型约束 `where T: I` | ◐ | 解析并校验接口存在；不做类型强制 |

### 11.4 语句

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| `if/else if/else` | ✅ | |
| `while` | ✅ | |
| C 风格 `for` | ✅ | |
| `for in`（Vector / Set / Map / string / Range） | ✅ | Map 支持 `for k, v in m` |
| `break` / `continue` | ✅ | 不支持带标签 |
| `switch`（整数/字符串/枚举、多值 `case`、`default`） | ✅ | 不贯穿 |
| `return` | ✅ | |
| `defer`（语句与块） | ✅ | 后进先出，`return` 也执行 |
| `using` | ✅ | 块结束 `dispose()` → `close()` |
| `throw` | ✅ | 只接受 `Error` 及其派生类（否则 `S0063`） |
| `try` / `catch` / `finally` | ✅ | `catch (e)` 默认类型为 `Error`；`e.stack()` 取调用栈 |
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
| `Memory.fnAddr(f)` | ✅ | 取顶层函数地址（仅底层/线程入口用） |
| 函数重载解析 | ⚠ | 不支持 |
| `?.` / `??` 等空安全运算符 | ❌ | |

### 11.6 模块与可见性

| 语法 | 状态 | 说明 |
| --- | --- | --- |
| 包（`modules/<包>`）+ 符号前缀 | ✅ | 一包一编译单元 + `.yar` 缓存 |
| `import 包名` / `import 包 as 别名` / `import 包 { 成员 }` | ✅ | |
| `import "路径"` 源文件并入 | ✅ | 递归展开 |
| `export` 跨包可见性（runtime 同样需要 export） | ✅ | 未导出报 `S0060` |
| 选择性导入的存在性校验 | ✅ | 报 `S0047` |
| ELF 导出表 | ❌ | PE 已实现 |
| 独立编译的模块 ABI（非"合并编译单元"） | ❌ | 当前按包合并 |
| 循环 import | ◐ | 路径导入递归展开，循环仅做去重 |

### 11.7 运行时与标准库

| 能力 | 状态 | 说明 |
| --- | --- | --- |
| `print` / `assert` | ✅ | 自动空格分隔、UTF-8 输出 |
| `Math` / `Number` / `Date` / `Timer` | ✅ | Linux 侧为纯 YI 数学实现 |
| `os`（参数/环境/目录/退出/执行） | ✅ | |
| `File`（文本/二进制/句柄 IO/目录列举） | ✅ | 流式实现 |
| `Vector` / `Map` / `Set` / `List` 方法 | ✅ | `add/get/set/keys/values/size/has/remove/insert/clear` |
| 原生数组 `Array<T>`（`type[]` / `type[n]`） | ✅ | `concat(+)`/`slice`/`map`/`filter`/`reduce`/`foreach`/`join`、只读 `length`/`cap`（无可变增长） |
| `Buffer` | ✅ | 小端读写、`appendBytes`、`textAt`（stream 已改用 `byte[]`） |
| 统一流 `stream`（FileStream/NetStream/MemoryStream/缓冲流） | ✅ | 字节载体 `byte[]`；`stream_copy` 可跨流复制 |
| `thread` / `sync` | ◐ | Windows 实测；Linux 无线程（`start` 返回 0） |
| `net`（TCP/UDP/Unix 域/HTTP/MQTT） | ◐ | Windows 实测；Linux 交叉编译通过、未实机运行 |
| `encoding`（Encoder/Decoder + base64/json/yaml） | ✅ | 扁平 JSON/YAML 子集（`json_readRaw` 支持嵌套） |
| 注解 `@meta` + 类型元数据表 | ✅ | 字段名/标签/偏移，挂在类型描述符 `[64]` |
| 反射 API（`meta_*`） | ✅ | 读元数据、按字段名读写 |
| JSON / YAML 反射编解码 | ✅ | `json_encodeAny`/`json_decodeInto`/`yaml_encodeAny`/`yaml_decodeInto`；含 `Map`/`Set` 字段 |
| `log`（Logger 接口 + 可替换默认日志） | ✅ | |
| `testing`（TestRun） | ✅ | |
| ARC / 垃圾回收 | ◐ | 已生效：分配器 size class 复用 + 真实 `rt_retain/rt_release` + codegen 插入计数（局部/字段/全局/捕获/容器/返回值/临时量）；循环引用需 `weak` 手工断开 |
| 异常（`try/catch/finally` + 调用栈） | ✅ | `Error.stack()` |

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
| `y build` / `y clean` | ✅ | 按 `y.mod` 构建（entry/sources/deps 自动收集 `modules/<包>`）/ 清理 |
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
function maxOf<T>(xs: Vector<T>, less: function(T, T): bool): T {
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
