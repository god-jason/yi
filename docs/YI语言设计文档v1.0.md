# YI 语言设计文档 v1.0

本文是 YI 语言的**语法规范与示例**。编译器内部架构见
[YI语言编译器v1.0.md](YI语言编译器v1.0.md)，调试器见 [YI语言调试器v1.0.md](YI语言调试器v1.0.md)。

YI 是一门静态类型、编译型、可自举的系统级语言。编译器本身用 YI 写成，自带
词法/语法/语义分析、五种架构的机器码编码与 PE/ELF 链接器。

- 源文件扩展名：`.y`
- 工程描述文件：`y.mod`
- 目标平台：`x86_64-windows-gnu`（全链路）、`x86_64-linux-gnu`（静态 ELF64）等

```yi
function main(): void {
    print("你好，YI")
}
```

---

## 1. 词法

### 1.1 关键字

共 52 个（以 `compiler/lexer.y` 为准）：

```
var  let  const  function  return  alias  extern
if  else  switch  case  default  for  while
break  continue  in  class  extends  interface  this  super
new  public  private  protected  static  override  weak
struct  enum  async  inline  await  run
try  catch  finally  throw  defer  using
import  export  is  as  unsafe  where  test
true  false  nil  void
```

> `implements` 是类声明中的"软关键字"（词法上是标识符，由 parser 识别，语法接受但不校验）。

### 1.2 注释

```yi
// 行注释
/* 块注释（不支持嵌套） */
```

### 1.3 字符串

单引号 `'` 与双引号 `"` 都作为字符串定界符，无独立字符类型。换行终止字符串。

```yi
var a = "hello"
var b = 'world'
var c = "换行转义：\n 制表：\t 反斜杠：\\"
```

转义序列：`\n` `\r` `\t` `\\` `\"` `\'`；其余 `\x` 原样丢弃反斜杠。

### 1.4 数字

```yi
var hex = 0x1F        // 十六进制
var bin = 0b1010      // 二进制
var big = 1_000_000   // 下划线分隔
var f   = 3.14        // 浮点
```

### 1.5 运算符与优先级

优先级从低到高（`compiler/parser.y:1244`）：

| 优先级 | 运算符 |
| --- | --- |
| 1 | `\|\|` |
| 2 | `&&` |
| 3 | `\|` |
| 4 | `^` |
| 5 | `&` |
| 6 | `==` `!=` `is` `as` |
| 7 | `<` `>` `<=` `>=` |
| 8 | `<<` `>>` |
| 9 | `+` `-` |
| 10 | `*` `/` `%` |

一元：`!` `~` `-`；自增自减：`++` `--`；赋值：`=` `+=` `-=` `*=` `/=` `%=` `&=` `|=` `^=`。
区间：`..` `..=`；三元：`? :`；箭头 `->` 与 `::` 被词法识别但暂无语法用途。

---

## 2. 类型系统

### 2.1 基本类型

| 类型 | 说明 |
| --- | --- |
| `int` `uint` | 8 字节有符号/无符号整数（宽度见 2.2） |
| `bool` | 布尔，取值 `true` / `false`，占 1 字节 |
| `float` | 双精度浮点（8 字节） |
| `string` | 字符串（对象）；运行时类为 `String`，可写 `String` 或 `string`，`x is String` 判定字符串实例 |
| `void` | 无返回值 |
| `any` | 任意类型（16 字节装箱 + tag） |
| `nil` | 空引用 |

`string` 与运行时类 `String`（`modules/runtime/string.y`）是同一类型：
字符串对象的类型描述符就是 `String`，方法（`length/charCodeAt/substring/
indexOf/.../repeat/equals`）在类里实现，构造用静态工厂
`String.fromCString/fromCStringN/alloc`；数值/布尔与文本的互转在 `strconv`
包（`itoa/atoi/parse_float/format_float_g/bool_text`），`String` 也可作为形参/字段的类型名。

所有类（包括 `String`、容器与用户类）在未写显式父类时隐式继承运行时类
`Object`（`modules/runtime/object.y`，无字段，提供 `toString/typeName/equals`），
因此 `x is Object` 对任何对象为真，`Object` 可作为通用形参类型。

### 2.2 基础类型的宽度

基础类型都是**不装箱的值类型**，在内存里按自然宽度存放（与 C 一致，不随目标字长变化）：

| 写法 | 宽度 | 说明 |
| --- | --- | --- |
| `bool` | 1 | 布尔 |
| `byte` `uint8` `int8` | 1 | 有符号/无符号 1 字节整数 |
| `uint16` `int16` | 2 | 2 字节整数 |
| `uint32` `int32` | 4 | 4 字节整数 |
| `float32` | 4 | 单精度浮点（存取时在 32 位位模式与双精度之间转换） |
| `uint64` `int64` `uint` `int` `isize` `size_t` | 8 | 8 字节整数 |
| `float64` `float` `double` | 8 | 双精度浮点 |

宽度决定类/结构体字段、`Array<T>` 元素与指针解引用（`*p`、`p[i]`）的访存宽度：
读入时按符号/零扩展到 64 位寄存器，算术统一按 64 位进行，写回时截断到字段宽度
（`int32` 溢出不回绕）。局部变量与函数参数仍用 8 字节槽，因此数值语义不受影响。

### 2.3 类型别名（同一语义的不同写法）

`int8 int16 int32 int64 isize size_t` 与 `int` 同属有符号整数（宽度见 2.2）；
`uint8 uint16 uint32 uint64` 与 `uint` 同属无符号整数；`float32 float64 double`
与 `float` 同属浮点；`bytes Object` → `any`。

### 2.4 容器与内建类

| 类型 | 语义 | 布局 |
| --- | --- | --- |
| `Vector<T>` | 动态数组，元素 16 字节装箱 | kind=2 |
| `Array<T>` | 原生紧凑数组，长度不可变，元素按宽度紧凑存放 | kind=10 |
| `List<T>` | 与 Vector 同布局的序列 | kind=2 |
| `Map<K,V>` | 哈希映射 | kind=3 |
| `Set<T>` | 哈希集合 | kind=4 |
| `Buffer` | 可增长字节缓冲区 | kind=5 |
| `Bytes` | 定长字节块 | kind=6 |
| `Error` | 错误基类 | kind=8 |
| `Event` | 单线程信号 | kind=9 |

### 2.5 其它类型

- 函数类型 `function(A, B): R`
- 裸指针 `Ptr<T>` / `&T`（见 2.6）
- 定长数组 `T[N]`、动态数组 `T[]`
- `Task<R>`：`async` 函数返回的任务句柄（**语法规划中，尚未实现**）

### 2.6 指针类型与内存访问

裸指针 `Ptr<T>`（等价写法 `&T`）以 64 位整数承载地址，用于直接读写内存。
指针运算**无需 `unsafe` 块**（`unsafe` 关键字保留，但当前不做检查）。

```yi
// 取地址
var x: int = 42
var p: Ptr<int> = &x

// 解引用（读 / 写），按 T 的实际宽度读写（byte 1 字节，其余 8 字节）
var v = *p
*p = 99

// 指针下标 p[i]：地址 = base + sizeof(T) * i
var arr: Array<int>
var q: Ptr<int> = &arr
var third = q[2]
q[2] = 7

// 指针字段访问 p.f：等价 (*p).f，读写 struct/class 字段
var hdr: Header
var h: Ptr<Header> = &hdr
var m = h.magic
h.len = 128

// 指针算术 p ± n：地址 = base + sizeof(T) * n，结果仍是 Ptr<T>
var r = q + 3
var s = r - 1

// sizeof(T)：编译期求值，返回元素字节宽度
var a = sizeof(int)      // 8
var b = sizeof(byte)     // 1
var c = sizeof(Header)   // 字段布局算出的字节数

// 指针与整数互转（纯位直通，不检查）
var addr: int = (int)q
var p2: Ptr<int> = (Ptr<int>)0x1234
```

规则：

- `*p`、`p[i]`、`p.f`、`p ± n` 要求接收者是 `Ptr<T>`；语义阶段按类型分派，
  与容器下标 `a[i]`（`Vector/Array`）、对象字段 `o.f`（类实例）不冲突。
- 元素宽度由 `sizeof(T)` 决定，即类型的自然宽度 1/2/4/8（见 2.2，与原生数组
  `Array<T>` 的紧凑存储规则一致）。
- 运行时不再有裸内存原语（原 `rt_mem_load/load8/store/store8/ptr/frame` 已删除）：
  读写内存直接用上面的运算符语法，例如 `*((Ptr<int>)addr)`、`*((Ptr<byte>)addr) = b`。
- `(int)p` 与 `(Ptr<T>)addr` 是纯位直通转换，不加任何检查。

---

## 3. 变量与常量

```yi
var x = 1               // 可变变量
let y = 2               // 不可变变量
const Z = 3             // 常量（不强制不可变）
var arr: Vector<int> = []   // 显式类型
var g: int              // 未初始化
```

---

## 4. 表达式

```yi
var a = 1 + 2 * 3
var b = (a > 5) ? "big" : "small"
var c = a is int        // 类型判定
var d = x as string     // 受检转换
var r = 0..10           // 区间（左闭右开）
var r2 = 1..=10         // 闭区间
var s = (string)42      // 类型转换
```

---

## 5. 语句

### 5.1 条件与分支

```yi
if x > 0 {
    print("正数")
} else if x < 0 {
    print("负数")
} else {
    print("零")
}

switch n {
case 1: print("一")
case 2, 3: print("二三")
default: print("其它")
}
```

### 5.2 循环

```yi
var i = 0
while i < 10 {
    i += 1
}

for i in 0..10 {
    print(i)
}

for k, v in map {       // 遍历映射
    print(k, v)
}

break
continue
```

### 5.3 异常与清理

```yi
try {
    risky()
} catch (e: IOError) {
    print(e.message())
} catch (e: Error) {
    print("其它错误")
} finally {
    print("收尾")
}

function f(): void {
    var r = open()
    defer r.close()      // 离开作用域时执行（LIFO）
    using r2 = open()    // 同 defer，作用于资源
    throw new Error("失败")
}
```

---

## 6. 函数

```yi
function add(a: int, b: int): int {
    return a + b
}

function greet(name: string = "世界"): void {   // 默认参数
    print("你好，" + name)
}

inline function sq(x: int): int { return x * x }   // 内联（单 return 表达式展开）

// lambda / 闭包
var inc = function(v: int): int { return v + 1 }
var f = function(v: int): int => v + 1

// async / await（语法已规划，暂未实现；当前请按普通阻塞函数书写）
// async function fetch(n: int): int {
//     return n * 2
// }
// var t = fetch(21)
// var result = await t
```

### 6.1 init：程序启动钩子

顶层 `function init()` 可以**重复定义**（不参与重载，也无需 `export`）。工程文件与
`modules/` 各包里的所有 init 会在**全局变量初始化之后、`main` 语句之前**按声明
顺序依次执行，适合做注册表填充、全局状态准备等：

```yi
var g_ready: bool = false

function init(): void {          // 可重复定义
    g_ready = true
}
function init(): void {
    print("初始化完成")
}

function main(): void {
    print(g_ready)               // true
}
```

约束：`init()` 不能有参数；返回类型会被忽略（`async` 语法暂未实现）。
`--test` 模式下 init 同样在测试用例执行前运行。

---

## 7. 类与对象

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

    static origin(): Point {
        return new Point(0, 0)
    }
}

class Point3 extends Point {
    var z: int = 0
    override len2(): int {
        return super.len2() + this.z * this.z
    }
}

class FileHandle {
    deinit() {          // 局部对象离开作用域自动调用
        this.close()
    }
}
```

- 访问控制：`public` `private` `protected`（保留字，语法接受）
- `weak var`：非拥有引用，不触发 deinit
- 属性访问器：`get` / `set`

```yi
class Celsius {
    var _c: int = 0
    get c(): int { return this._c }
    set c(v: int) { this._c = v }
}
```

---

## 8. 接口与枚举

```yi
interface Shape {
    function area(): float
}

class Circle implements Shape {
    var r: float = 1
    area(): float { return 3.14 * this.r * this.r }
}

enum Color: int {
    Red = 1
    Green = 2
    Blue = 4
}
```

接口按结构匹配实现；`implements` 语法接受但不校验。

---

## 9. 泛型

```yi
class Box<T> {
    var value: T
    init(value: T) { this.value = value }
    get(): T { return this.value }
}

function firstOf<T>(a: Vector<T>): T {
    if a.isEmpty() { return nil }
    return a[0]
}

// where 约束
function maxOf<T>(a: T, b: T): T where T: int {
    return a > b ? a : b
}
```

泛型按"擦除"处理：类型参数在运行期是 16 字节装箱值的地址，类型只参与静态检查。

---

## 10. 模块与导入

```yi
import "fs"                         // 整包导入：fs.exists(...)
import "fs" as fs2                  // 模块别名：fs2.exists(...)
import "net/http"                   // 子包导入：http.get(...)
import "lib/util.y"                 // 相对文件导入

export function pubFn(): void { }   // 导出符号
```

标准库包位于 `modules/<包>/`：`bytes` `compress` `core` `crypto` `encoding`
`fmt` `fs` `html` `image` `io` `log` `math` `net` `os` `reflect` `strconv` `sync`
`testing` `thread` `time` `unicode`（原 `sort` 包已删除，排序并入 `core` 的 `arr_*`；
原 `collection` 包已并入 `runtime`）。

其中 `runtime` 是**基础库**（含容器）：编译任何程序都会自动并入，**不需要 import**；
其余包一律用 `import` 引入（上例，支持整包与 `as` 别名两种形式，**不支持选择性导入**）。
**成员必须用「模块名.」做前缀**（`"fs"` → `fs.exists(...)`，`"net/http"` → `http.http_reason(...)`，
用 `as` 时用别名），裸写模块符号报 `S0068`/`S0069`；该规则对 `modules/` 下的库代码同样适用
（只有本包内可裸写，runtime 例外）。前缀后可以取包里的函数、变量和类（类也能出现
在类型位置和 `new` 里），枚举写成 `包名.枚举名.成员`（`log.LogLevel.WARN`）。
编译生成的符号一律带包名：`_YI_F_<包>_<名>`、`_YI_M_<包>_<类>_<方法>`、
`_YI_T_/VT_/IF_/META_<包>_<名>`、`_YI_G_<包>_<名>`，接口 id 按"包名.接口名"哈希。
包路径只用于**定位目录**：`"fs"` 取 `modules/fs/` 整个包，`"net/http"` 取 `modules/net/http/`
整个子包（目录下所有 `.y` 一起编译，不递归子目录）；指向包内某个文件的写法
（如 `import "reflect/type"`）是错的，同包文件本就互相可见，直接 `import "reflect"` 即可。
包目录先查当前工程的 `modules/`，再查编译器目录的 `modules/`。
runtime 编进同一个单元、符号不加包前缀，提供 `Object`/`String`/`Array<T>`/`Error`/`Event`、
`Buffer`（可增长字节缓冲，数值写入默认大端、另有 `writeUint*LE` 小端接口，兼作多段字符串
拼接工具）、容器 `Vector<T>` / `Set<T>` / `Map<K,V>` / `List<T>`、裸内存原语与启动代码。

**命名约定**：包内**全局函数**一律 snake_case 且尽量不带包名前缀（如 `sqrt`、`parse_int`、
`read_text`）；**成员方法**一律 camelCase（如 `st.readLine()`、`zw.bytes()`）。
同一包里的多份文件（如 `compress/zip.y`、`crypto/sha256.y`、`encoding/json.y`）共享包级
命名空间，因此用 `zip_*`、`sha256*`、`json_*` 前缀区分来源。

---

## 11. 全局函数与模块包

语言层不再保留"内置命名空间"：`Math` / `Number` / `Date` / `Timer` / `os` / `File` /
`Memory` / `Sys` 全部删除，对应功能由模块包提供（见 11.4）。无需声明即可使用的只剩
全局函数（11.1）、`string` 的方法（11.2）与容器类的方法（11.3）。

### 11.1 全局函数

```yi
print("a", 1, true)        // 可变参数打印
assert(cond, "msg")        // 断言失败退出
panic("致命错误")          // 打印并退出
```

### 11.2 string 内置方法

`length isEmpty trim toUpperCase toLowerCase toString contains startsWith endsWith
indexOf charCodeAt charAt substring replace split toInt toFloat`

```yi
var s = "Hello, YI"
print(s.length)            // 9
print(s.toUpperCase())     // "HELLO, YI"
print(s.charAt(0))         // "H"
print(s.charCodeAt(0))     // 72
print(s.split(","))        // ["Hello", " YI"]
print(atoi("42"))          // 42（strconv）
```

### 11.3 容器方法

```yi
var a: Vector<int> = []
a.add(1)                   // 追加
a.length()                 // 长度
a.get(0)                   // 取元素
a.set(0, 2)                // 设置
a.contains(2)              // 是否包含
a.indexOf(2)               // 下标
a.clear()                  // 清空

var m = new Map<string, int>()
m.set("k", 1)
m.get("k")
m.has("k")
m.delete("k")
m.size()
m.keys()                   // 所有键

var buf = new Buffer()
buf.writeUint32(123)
buf.writeString("ab")
buf.length()
```

### 11.4 原内置命名空间 → 模块包

| 原命名空间 | 现在使用 | 所在包 |
| --- | --- | --- |
| `Math.abs/min/max/floor/ceil/round/sqrt/pow/log/log10/exp/sin/cos/tan/random` | `abs` / `sqrt` / `pow` / `random` … | `math` |
| `Math.f64Bits` / `bitsF64` | `f64_bits` / `bits_f64` | `strconv`（`float.y`，指针重解释） |
| `Number.parseInt/parseFloat` | `atoi` / `parse_float`（`strconv`） | `strconv` |
| `Number.toString` | `(string)v` 或 `itoa` | `strconv` / 语言强转 |
| `Date.now` / `Date.format` | `now` / `format_ms` | `time` |
| `Timer.sleep` | `sleep` | `os`（`env.y`） |
| `os.argc/argv/getenv/getcwd/getpid/exit/exec/mkdir/setenv` | `argc` / `argv` / `getenv` / `getcwd` / `getpid` / `exit` / `exec` / `mkdir` / `setenv` | `os`（`env.y`） |
| `os.平台信息相关` | `PLATFORM` / `ARCH`（编译器生成的常量）、`tempdir` / `homedir` / `args` | `runtime/const.y` + `os`（`env_<os>.y` / `prog.y`） |
| `File.exists/readAll/writeText/appendText/remove/size/listDir` | `exists` / `read_text` / `write_text` / `append_text` / `remove` / `size` / `list` | `fs` |
| `File.open/read/write/seek/close/flush`（句柄式） | `File.open/create/append/readWrite` + `read/write/seek/flush/close` | `fs` |
| `File.readBytes/writeBytes` | `File.readAll()` / `File.write()` | `fs` |
| `Memory.load/load8/store/store8/ptr/frame` | 语言级指针语法：`*((Ptr<int>)addr)` / `*((Ptr<byte>)addr)` / `&x` / `(int)p` / `(Ptr<T>)addr` | 语言本身 |
| `Memory.asString` | `rt_mem_as_string`（地址 → 字符串视图，编译器内联） | `runtime`（`mem.y`） |
| `Sys.call` | `rt_sys_call`（平台文件内部使用） | `runtime`（编译器内建） |

`Vector.from` / `Set.from` 也改为运行时类的**静态方法**（`Vector.from(src: Vector<any>)`），
不再是编译器内建。

`Array<T>`（紧凑数组）通过 `new T[n]` / `a + b` 拼接构造，元素按宽度紧凑存放，长度不可变。

---

## 12. 完整示例

```yi
// 计算斐波那契数列前 n 项之和
function fibSum(n: int): int {
    var a = 0
    var b = 1
    var sum = 0
    var i = 0
    while i < n {
        sum += a
        var t = a + b
        a = b
        b = t
        i += 1
    }
    return sum
}

class Counter {
    var n: int = 0
    tick(): void { this.n += 1 }
    value(): int { return this.n }
}

function main(): void {
    var c = new Counter()
    var i = 0
    while i < 5 { c.tick(); i += 1 }

    var nums: Vector<int> = []
    var j = 0
    while j < 10 { nums.add(j); j += 1 }

    print("counter =", c.value())
    print("fibSum(10) =", fibSum(10))
    print("nums =", nums)
}
```
