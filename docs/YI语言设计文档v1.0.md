# YI 语言设计文档 v1.0

本文是 YI 语言的**语法规范与示例**。编译器内部架构见

YI 是一门静态类型、编译型、可自举的系统级语言。编译器本身用 YI 写成，自带
词法/语法/语义分析、五种架构的机器码编码与 PE/ELF 链接器。

- 源文件扩展名：`.y`
- 工程描述文件：`y.mod`（见 11.1）
- 支持的架构：`amd64`、`arm64`、`i386`、`arm`、`riscv`、`riscv64`
- 支持的系统：`windows`、`linux`、`macos`、`noos`
- 平台组合：`${os}-${arch}`, 例如 `windows-amd64`、`linux-arm64`、`windows-i386`、`noos-riscv64`

```yi
function main(): void {
    print("你好，YI")
}
```

---

## 1. 词法

### 1.1 关键字

共 52 个（以 `compiler/lexer.y` 的 `isKeywordText` 为准）：

```
var  let  const  function  return  alias  extern
if  else  switch  case  default  for  while
break  continue  in  class  extends  interface  this  super
new  public  private  protected  static  override  weak
struct  enum  async  inline  await  run  defer  using
try  catch  finally  throw  where  test
import  export  is  as  unsafe
true  false  nil  void
```

`implements`、`get`、`set`、`deinit`、`init` 不是词法关键字，而是按上下文识别
（`implements` 用于类声明、`get`/`set` 用于属性访问器、`init`/`deinit` 是特殊方法名）；
`let` 与 `var` 同义，`using` 用于自动清理绑定，`where` 用于泛型约束，`test` 引入测试块。

### 1.2 注释

```yi
// 行注释
/* 块注释（不支持嵌套） */
```

### 1.3 字符串和字符

双引号 `"` 都作为字符串定界符，无独立字符类型。换行终止字符串。

```yi
var a = "hello"
var b = `world`
var c = "换行转义：\n 制表：\t 反斜杠：\\"
```

单引号 `'` 作为字符定界符，与uint8/byte类型对应。

转义序列：`\n` `\r` `\t` `\\` `\"` `\'`；其余 `\x` 原样丢弃反斜杠。

### 1.4 数字

```yi
var hex = 0x1F        // 十六进制
var bin = 0b1010      // 二进制
var big = 1_000_000   // 下划线分隔
var f   = 3.14        // 浮点
```

### 1.5 运算符与优先级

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

一元：`!` `~` `-`；
自增自减：`++` `--`；
赋值：`=` `+=` `-=` `*=` `/=` `%=` `&=` `|=` `^=`。
三元：`? :`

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
| `uint64` `int64` | 8 | 8 字节整数 |
| `float64` `float` | 8 | 双精度浮点 |
| `uint` `int` | 4/8 | 4/或8 字节整数，根据CPU宽度决定 |

宽度决定类/结构体字段、定长数组元素、`Array<T>` 元素与指针解引用（`*p`、`p[i]`）
的访存宽度：读入时按符号/零扩展到 64 位寄存器，算术统一按 64 位进行，写回时截断到
字段宽度（`int32` 溢出不回绕）。局部变量与函数参数仍用 8 字节槽，因此数值语义不受
影响。

### 2.3 类型别名（同一语义的不同写法）

`int8 int16 int32 int64` 与 `int` 同属有符号整数（宽度见 2.2）；
`uint8 uint16 uint32 uint64` 与 `uint` 同属无符号整数；
`float32 float64`


### 2.4 容器与内建类

| 类型 | 语义 | 布局 |
| --- | --- | --- |
| `Array<T>` | 原生紧凑数组，长度不可变，元素按宽度紧凑存放 | kind=1 |
| `Vector<T>` | 动态数组，元素 16 字节装箱 | kind=2 |
| `List<T>` | 与 Vector 同布局的序列 | kind=3 |
| `Map<K,V>` | 哈希映射 | kind=4 |
| `Set<T>` | 哈希集合 | kind=5 |
| `Buffer` | 可增长字节缓冲区 | kind=6 |
| `Error` | 错误基类 | kind=7 |
| `Event` | 单线程信号 | kind=8 |

### 2.5 其它类型

- 函数类型 `function(A, B): R`
- 裸指针 `Ptr<T>` / `&T`（见 2.6）
- 定长数组 `T[N]`（内联值类型，无对象头，见 2.7）、动态数组 `T[]`
- `struct` C 兼容结构体（POD 值类型，布局/值语义与 C 一致，见第 8 章）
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
var arr: int[4]                // 定长数组内联值，&arr 即首元素地址（见 2.7）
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
- 元素宽度由 `sizeof(T)` 决定，即类型的自然宽度 1/2/4/8（见 2.2，与定长数组
  `T[N]` 及原生数组 `Array<T>` 的紧凑存储规则一致）。
- 运行时不再有裸内存原语（原 `rt_mem_load/load8/store/store8/ptr/frame` 已删除）：
  读写内存直接用上面的运算符语法，例如 `*((Ptr<int>)addr)`、`*((Ptr<byte>)addr) = b`。
- `(int)p` 与 `(Ptr<T>)addr` 是纯位直通转换，不加任何检查。

### 2.7 定长数组（T[N]）

`T[N]` 是**内联的定长数组值类型**，与 C 数组一致：**没有对象头**、没有描述符/长度
字段，也没有引用计数。直接声明的数组与结构体字段里的数组都直接内联存放在所属
位置（栈/全局数据/结构体内部），占用 `N * sizeof(T)` 字节。`T[]` 是动态数组，仍是
带对象头的堆对象，两者不要混用。

- `N` 必须是编译期正整数常量；直接声明的定长数组元素类型 `T` 可以是标量、
  `Ptr<T>` 或 C 兼容 `struct`；结构体字段中的定长数组元素只允许 8.1 规定的标量类型。
- 元素紧密连续排列：第 `i` 个元素地址 = 基址 + `i * sizeof(T)`，数组对齐等于元素
  对齐，`sizeof(T[N]) == N * sizeof(T)` 为编译期常量。
- 直接声明即内联分配并清零，也可用同长度的数组字面量初始化：

```yi
var magic: uint8[4] = [127, 69, 76, 70]   // 无对象头，共 4 字节
var words: uint32[3]                       // 内联 12 字节，初值全 0
words[1] = 100
var p: Ptr<uint32> = &words                // 指向首元素，可传给 C 函数
```

- 下标 `a[i]` 直接按偏移读写，不做越界检查（与 C 一致）；`&a` 得到 `Ptr<T>` 指向
  第一个元素（等价于 `&a[0]`），`a` 本身不会隐式变成堆对象。
- 值语义：赋值、YI 函数传参/返回、放进结构体字段都整体拷贝 `N` 个元素；没有
  `length` 成员，长度由类型 `T[N]` 静态确定。
- 数组字面量 `[e0, e1, ...]` 用于初始化 `T[N]` 时，元素个数必须等于 `N`。
- 定长数组不再用 `new` 分配；需要堆上的可变长缓冲时使用动态数组或 C 侧 `malloc`
  （返回 `Ptr<T>`）。

---

## 3. 变量与常量

```yi
var x = 1               // 可变变量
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

### 6.1 内联（inline）

`inline` 是函数声明修饰符，写在顶层 `function` 前（可与其他修饰组合，如
`export inline function`），只是给优化器的提示，不改变函数语义：函数仍按原样生成、
仍可正常调用。

```yi
inline function square(x: int): int { return x * x }

inline function add1(x: int): int {
    return x + 1
}

function main(): void {
    print(square(7))        // -O2 下展开并折叠为 49
}
```

展开规则（`compiler/opt.y` 的 `tryInline`）：

- **只有函数体恰好是一条 `return <表达式>`** 的顶层函数才会展开；多语句函数即使标了
  `inline` 也不展开（没有语句级内联）。带 `this` 的方法不参与。
- 形参在返回表达式里的引用被实参表达式替换；形参出现多次时，要求对应实参是无副作用
  的简单表达式，否则放弃展开，保持"实参只求值一次"。形参与实参类型需一致。
- 带类型参数（泛型）的 `inline` 函数不展开。
- 展开器有递归深度上限，防止互相调用导致代码膨胀。
- 展开发生在默认优化等级 `-O2` 及以上（`-O3` 更激进，`-Os`/`-Oz` 只做浅内联）；
  `--no-opt`、`-O0`、`-O1` 不展开。`-v` 的优化统计会显示"内联 N 处"。
- 只能修饰顶层 `function`；`inline` 后不是 `function` 会报语法错误
  （"inline 只能用于 function 声明"），方法暂不支持 `inline`。

示例见 `examples/basics/26_inline.y`（其中 `clampPositive` 是多语句函数，标了
`inline` 也不会展开）。

### 6.2 init：程序启动钩子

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
    x: int = 0
    y: int = 0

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
    z: int = 0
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

- 成员字段直接写 `字段名: 类型 [= 默认值]`，**不需要 `var`**（`var` 只用于局部变量和
  全局变量）；`weak` 等修饰写在字段名前，如 `weak parent: Node`
- 访问控制：`public` `private` `protected`（保留字，语法接受）
- `weak` 字段：非拥有引用，不触发 deinit
- 属性访问器：`get` / `set`

```yi
class Celsius {
    _c: int = 0
    get c(): int { return this._c }
    set c(v: int) { this._c = v }
}
```

---

## 8. 结构体（struct）

`struct` 是 **C 兼容的 POD（plain-old-data）值类型**：内存布局与 C 结构体一致，
用于声明 C 接口的参数/返回值结构，以及直接调用 C 语言实现的库。它没有对象头、
没有方法、不参与 ARC，不是引用类型；默认在栈上内联分配，也可用 `new Struct` 在堆上
分配裸结构体（见 8.3）。

### 8.1 声明与字段限制

```yi
struct Vec3 {
    x: float32
    y: float32
    z: float32
}

struct Packet {
    tag: uint8
    id: uint32
    samples: float64[3]
    flags: uint8[2]
}
```

字段**只允许**以下几类类型：

| 类别 | 允许的类型 |
| --- | --- |
| 有符号整数 | `int8` `int16` `int32` `int64` |
| 无符号整数 | `uint8` `uint16` `uint32` `uint64` |
| 浮点 | `float32` `float64` |
| 定长数组 | `T[N]`，`T` 为上表标量类型，`N` 为编译期正整数常量 |

其余类型一律不能作为字段：`bool`、`string`、`any`、`Ptr<T>`/`&T`、`int`/`uint`/
`float`/`byte` 等宽度依赖平台或语义不同的别名（请显式写宽度明确的类型名）、类/
接口/结构体引用、容器、动态数组 `T[]`、函数类型、枚举、泛型参数。

`struct` 体内只允许 `字段: 类型` 声明：不支持字段默认值、访问修饰符、`static`/
`weak`、方法、`init`/`deinit`、`get`/`set`、`extends`/`implements` 和泛型参数。
`struct` 只能声明在顶层，字段全部公开，**不支持嵌套 `struct` 字段**。字段中的定长
数组与直接声明的 `T[N]` 一样内联存放、**没有对象头**（见 2.7）。C 结构体中的
指针字段可用对应字长的整数（64 位目标用 `uint64`，32 位目标用 `uint32`）保存地址，
读写时再转 `Ptr<T>`。

### 8.2 内存布局（与 C 一致）

结构体没有对象头、描述符或隐藏字段，布局遵循目标平台的 C ABI 默认规则：

- 字段按声明顺序依次放置；每个字段偏移向上对齐到该字段的自然对齐：标量的对齐等于
  其字节宽度（1/2/4/8），定长数组的对齐等于元素类型的对齐、大小为 `N * sizeof(T)`。
- 结构体总大小向上补齐到所有字段中最大的对齐值（尾部填充），因此 `sizeof(Struct)`
  是结构体对齐值的整数倍。
- 采用目标 C ABI 的默认对齐与字节序；不支持 `packed`、位域、联合体（union）。

```yi
struct Packet {                 // 64 位目标
    tag: uint8                  // 偏移 0
    id: uint32                  // 偏移 4（1..3 填充）
    samples: float64[3]         // 偏移 8（大小 24，内联无对象头）
    flags: uint8                // 偏移 32
}                               // 总大小 40（33..39 尾部填充到 8 对齐）
```

`sizeof(Packet) == 40`，与同一目标上 C 编译器的默认布局一致；可用 `sizeof(结构体)`
与 C 侧的 `sizeof` 核对。`sizeof` 为编译期常量。

### 8.3 值语义与初始化

结构体是值类型，**默认分配在栈上**：局部变量直接内联存放整个结构体；全局变量与
其它结构体字段也内联在所属存储中，不会隐式堆分配。

```yi
var a: Vec3                    // 栈上，所有字节清零
a.x = 1.0
a.y = 2.0
a.z = 3.0

var b = Vec3 { x: 1.0, y: 2.0, z: 3.0 }   // 按字段名初始化
var c = Vec3 { z: 4.0 }                    // 未列出的字段清零：x=0, y=0, z=4.0
```

也可以用 `new` 显式分配到堆上：`new Struct`（空括号 `new Struct()` 等价）在堆上
分配 `sizeof(Struct)` 字节的裸结构体（**无对象头**、全零初始化），返回指向它的
`Ptr<Struct>`：

```yi
var hp: Ptr<Vec3> = new Vec3   // 堆上的 12 字节 Vec3，无对象头
hp.x = 1.0
hp.y = 2.0
print((string)hp.y)            // 2.0；hp.f 等价 (*hp).f
```

- 字面量写作 `类型名 { 字段: 值, ... }`：字段名必须存在且不能重复，顺序任意；未列出
  的字段全部清零。定长数组字段用同长度的数组字面量初始化：
  `Packet { tag: 1, id: 7, samples: [1.0, 2.0, 3.0], flags: [0, 1] }`。
  不支持按位置省略字段名的写法。
- 赋值、作为参数传入、作为返回值返回都按值**整体拷贝**（定长数组一并拷贝），副本
  之间互不影响。
- 没有 `nil`，不能与 `nil` 比较，不使用 ARC/`deinit`；不能继承、不能有方法。
- 数组字段按 `p.arr[i]` 读写；数组整体随结构体拷贝，不单独分配。
- 堆上的结构体是裸内存块（无对象头、不受 ARC 管理），用完必须显式释放，释放责任
  在调用方（与 C 的 `malloc`/`free` 一样）；也可以直接用 C 的 `malloc` 分配后把
  地址转成 `Ptr<Struct>`，由 C 的 `free` 释放。

### 8.4 指针与 C 结构体互通

- `&value` 取结构体值的首地址，得到 `Ptr<Struct>`（直接指向结构体第一字节，没有
  额外引用层）；`new Struct` 返回堆上裸结构体的 `Ptr<Struct>`；从 C 得到的地址用
  `(Ptr<Struct>)addr` 转换。
- `Ptr<Struct>` 的成员访问 `p.f` 等价 `(*p).f`，按字段偏移直接读写；`p[i]` 与
  `p ± n` 按 `sizeof(Struct)` 步进（见 2.6）。
- 因此 YI 结构体可以直接对应 C 结构体：C 函数原型中的 `T*` 写成 `Ptr<T>`，
  `const T*` 同样按 `Ptr<T>` 处理（YI 不做 const 检查）；按值传递/返回的结构体参数
  直接写类型名：

```yi
struct Timespec {
    tv_sec: int64
    tv_nsec: int64
}

extern function clock_gettime(clk_id: int32, tp: Ptr<Timespec>): int32

function monoSeconds(): int64 {
    var ts: Timespec
    if clock_gettime(1, &ts) != 0 {   // CLOCK_MONOTONIC = 1
        return 0
    }
    return ts.tv_sec
}
```

- 结构体字段与 C 结构体逐字段对齐：字段名不必相同（但建议一致），**顺序、类型宽度、
  定长数组长度必须完全一致**；布局不匹配会读到错误数据。
- C 侧把结构体作为值参数或返回值时，按目标 C ABI 的聚合体规则传递和返回（见 13.3）。
- C 结构体里的内联数组（`uint32_t values[4]`）对应 `values: uint32[4]`，与直接声明
  的 `T[N]` 一样没有对象头；C 函数形参里的数组会退化为指针，在 `extern` 声明中写
  `Ptr<T>`（直接声明的 `var a: T[N]` 用 `&a` 取得首元素地址）。

### 8.5 实现状态

> 本章是 C 兼容结构体、成员字段省略 `var` 与内联定长数组的**目标规范**。当前仓库里的
> 编译器仍把 `struct` 按 `class` 解析（`compiler/parser.y` 的 `parseClass`）、类成员
> 仍要求 `var`、定长数组仍按带对象头的堆数组实现；因此上面的成员语法、C 布局、字段
> 限制、值语义、栈上/堆上（`new`）分配、无对象头定长数组与 ABI 传递尚未生效，落地时
> 需要同步修改解析器、语义阶段、代码生成与链接导入。

---

## 9. 接口与枚举

```yi
interface Shape {
    area(): float
}
interface Angle {
    angle(): float
}

//接口聚合
interface Rect {
    Shape
    Angle
}

class Circle implements Rect {
    r: float = 1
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

## 10. 泛型

```yi
class Box<T> {
    value: T
    init(value: T) { this.value = value }
    get(): T { return this.value }
}

function firstOf<T>(a: Vector<T>): T {
    if a.isEmpty() { return nil }
    return a[0]
}

function maxOf<T>(a: T, b: T): int {
    return a > b ? a : b
}
```

泛型按"擦除"处理：类型参数在运行期是 16 字节装箱值的地址，类型只参与静态检查。

---

## 11. 模块与导入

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
`y.mod` 工程内的子目录也是独立模块，子目录模块之间互相引入同样必须使用上述严格
模块机制（模块路径、前缀访问、`export` 可见性，见 §11.1）。
runtime 编进同一个单元、符号不加包前缀，提供 `Object`/`String`/`Array<T>`/`Error`/`Event`、
`Buffer`（可增长字节缓冲，数值写入默认大端、另有 `writeUint*LE` 小端接口，兼作多段字符串
拼接工具）、容器 `Vector<T>` / `Set<T>` / `Map<K,V>` / `List<T>`、裸内存原语与启动代码。

**命名约定**：包内**全局函数**一律 snake_case 且尽量不带包名前缀（如 `sqrt`、`parse_int`、
`read_text`）；**成员方法**一律 camelCase（如 `st.readLine()`、`zw.bytes()`）。
同一包里的多份文件（如 `compress/zip.y`、`crypto/sha256.y`、`encoding/json.y`）共享包级
命名空间，因此用 `zip_*`、`sha256*`、`json_*` 前缀区分来源。

### 11.1 工程文件 y.mod

`y.mod` 是工程/模块的描述文件，放在工程根目录，用来声明默认目标平台、入口源文件、
输出路径与源文件列表；旧文件名 `yi.mod` 仍然兼容。编译器从当前目录起向上查找两级
（当前目录、上级、上上级），优先 `y.mod`，找不到同一个位置的再找 `yi.mod`。

相关命令：

- `y build`：按当前工程文件构建（默认使用向上查找到的 `y.mod`/`yi.mod`；
  `--mod <文件>` 可指定其它 mod 文件，见下）
- `y`（无参数）：有 `y.mod` 且写了 `entry` 时按工程构建
- `y --info`：打印当前找到的工程信息
- `y clean`：清理工程输出文件、`.dbg`/`.map`、库缓存 `.yar` 与中间产物（含 `.y/`
  构建目录）

**指定工程文件（`y build --mod <文件>`，目标规范，尚未实现）**

`y build` 默认使用按上面的查找规则找到的 `y.mod`（没有时找 `yi.mod`）；也可以加
`--mod <文件>` 直接指定一个 mod 文件，例如 `y build --mod y_dbg.mod`：

- `--mod` 指定的文件与 `y.mod` 格式完全相同；给出 `--mod` 后不再使用默认查找到的
  `y.mod`，路径相对当前目录解析，文件不存在（或没给 `--mod` 又找不到默认工程文件）
  报 `C0007`。
- mod 文件中的所有相对路径（`entry`、`sources`、`deps`/`modules`、`output`）都以
  该 mod 文件所在目录为基准解析；`.y/` 构建目录也与该 mod 文件同级。
- 用途是**同一工程、不同输出**：一个工程里可以放多个 mod 文件（如 `y.mod`、
  `y_dbg.mod`、`y_lib.mod`），分别声明不同的 `entry`、源文件子集、目标平台或
  输出路径；用 `y build --mod y_dbg.mod` 等切换构建，默认 `y.mod` 保持不变。
- 输出优先级仍为 `-o` > mod 文件的 `output` > `y build` 默认的 `.y/bin/`；
  目标优先级仍为命令行 `--target`/`--arch`/`--platform` > mod 文件的
  `arch`/`platform` > 本机默认。

`y.mod` 使用 YAML 子集，示例：

```yaml
name: ydb
version: 1.0.0
description: YI 调试器前端
arch: x64
platform: windows
entry: yidbg.y
output: ../bin/ydb.exe

sources:
  - yidbg.y
  - dbg_sym.y
  - "*.y"
  - "src/**/*.y"

modules:
  - runtime
```

解析规则：

- 每行是 `key: value`（标量键）或 `- item`（列表项）；`#` 开头的行是注释，空行忽略；
  值可以用单引号或双引号包裹（外层引号被去掉）；未加引号的值在 `#` 处截断为注释。
- 缩进不参与语义：`- item` 归属最近一个列表键；只支持 `sources`、`deps`、`modules`
  三个列表键，不支持行内列表（`[...]`）或嵌套映射；未识别的键被忽略。

| 键 | 作用 |
| --- | --- |
| `name` / `version` / `description` | 工程名、版本、说明（仅 `--info` 展示） |
| `arch` | 默认目标架构，见下方取值 |
| `platform` | 默认目标平台，见下方取值 |
| `entry` | 入口源文件（相对所用 mod 文件所在目录） |
| `output` | 默认输出文件路径（相对所用 mod 文件所在目录；省略时 `y build` 输出到 `.y/bin/`） |
| `sources` | 源文件列表（相对所用 mod 文件所在目录），支持通配符 |
| `deps` / `modules` | 依赖模块/目录列表，两个键行为相同 |

- `arch` 取值规范化为 `x64`（别名 `x86_64`/`amd64`）、`x86`（`i386`/`i686`）、
  `arm64`（`aarch64`）、`arm`（`armv7`/`armv6`）、`riscv`（`riscv64`）。
- `platform` 取值规范化为 `windows`（`win`/`win32`/`win64`）、`linux`
  （`gnu`/`gnu-linux`/`unix`）、`darwin`（`macos`/`mac`/`osx`）、`none`
  （`bare`/`baremetal`/`noos`/`freestanding`/`elf`，裸机）。
- 目标优先级：`--target` > `--arch`/`--platform` > 所用工程文件的 `arch`/`platform` >
  本机默认；输出优先级：`-o` > 所用工程文件的 `output` > `y build` 默认的 `.y/bin/`
  （非 `y build` 的单文件编译按入口文件推导）。
- 带显式源文件运行 `y` 时，`entry` 与 `sources` 不生效，但 `arch`/`platform` 与
  `deps`/`modules` 仍然生效。

**`y build` 的 `.y/` 构建目录**

执行 `y build` 时，在所用工程文件（`y.mod` 或 `--mod` 指定的文件）所在目录创建并
维护 `.y/` 构建目录，缓存、中间产物、
目标文件与生成的二进制全部放在里面：

| 目录 | 内容 |
| --- | --- |
| `.y/cache/` | 库缓存（runtime 与 modules 的 `.yar` 编译结果） |
| `.y/temp/` | 临时文件（汇编中间文件、链接临时文件等） |
| `.y/objs/` | 目标文件（各编译单元的 `.o`） |
| `.y/bin/` | 生成的二进制文件（可执行文件 / 库产物） |

- `.y/` 与所用工程文件同级，目录不存在时由 `y build` 自动创建；重复构建复用其中的
  缓存与目标文件。`.y/` 整体是可丢弃的构建产物，可随时删除后重新 `y build`，
  建议不纳入版本控制。
- 生成的二进制默认放在 `.y/bin/`；若工程文件写了 `output` 或命令行给了 `-o`，
  最终二进制写到指定路径（`output` 相对所用工程文件所在目录解析）。用多个 mod
  文件构建同一工程时，各 mod 文件应写各自的 `output`（或命令行 `-o`）以区分输出。
- 缓存目录默认为 `.y/cache/`（可用 `--cache-dir` 指定其它位置）；`y clean` 会清理
  `.y/` 下的缓存、临时文件、目标文件与二进制，以及 `output` 指定的输出。

`sources` 项的写法：

- 普通路径原样加入（如 `main.y`、`../modules/net/net.y`）；含 `*` 的项按通配符
  展开：`*` 匹配任意字符串、`?` 匹配单个字符；`dir/` 前缀决定目录，`**` 表示递归
  子目录。
  `*.y` 只收当前一层、`src/*.y` 收指定目录一层、`**/*.y` 递归整个工程目录；
  展开结果按路径字典序排序（保证不同文件系统下产物一致）；通配符一项没有匹配到任何
  文件时报错 `C0012`。

依赖与平台过滤：

- `deps` / `modules` 的每个条目依次在 `<编译器根>/modules/<名>`、`<编译器根>/<名>`、
  `<所用工程文件目录>/<名>` 查找目录，递归收集目录下所有 `.y` 加入编译；条目也可以直接写
  目录路径；三处都找不到时报错 `C0009`。
- 平台相关源文件按文件名后缀筛选：`_windows.y`、`_linux.y`、`_darwin.y`、
  `_unix.y`（linux/darwin）、`_none.y`/`_bare.y`（裸机）、`_test.y`（仅 `--test`
  模式）只在与目标平台/模式匹配时参与编译，不匹配的源文件被跳过；入口文件后缀不匹配
  报 `C0005`。对于显式列出的 `foo.y`，若同目录存在匹配当前目标的 `foo_windows.y` /
  `foo_linux.y` / ...（以及测试模式下的 `foo_test.y`），这些文件会自动作为伴随文件
  加入，不必逐个写进 `sources`。
- 入口文件所在目录若存在 `y.mod`（或 `yi.mod`），该目录下的所有 `.y`（不含子目录，
  同样按平台后缀过滤）自动并入同一工程单元，同一目录内的文件之间无需互相 `import`。
  子目录不在此列：工程根目录下的每个子目录都是一个独立模块，子目录模块之间必须按
  下面的严格模块机制互相引入。
- `y build` 找不到工程文件报 `C0007`、给了源文件参数报 `C0008`；`sources` 通配符
  无匹配报 `C0012`；依赖模块不存在报 `C0009`。

**子目录模块与严格模块引入（目标规范，尚未实现）**

在当前 `y.mod` 工程中，工程根目录（`y.mod` 所在目录）下的每个子目录都是一个独立
模块，按相对路径递归识别，模块名取相对路径（`/` 分隔，如 `lib/util`）；根目录
自身的 `.y` 属于主模块（包名为空）。同一模块目录内的 `.y` 文件共享该模块的包级
命名空间，可以互相裸名访问；**不同子目录（模块）之间互相引入必须使用与标准库包
相同的严格模块机制**：

- 只能用 `import "<模块路径>"` 或 `import "<模块路径>" as <别名>` 引入其它模块
  （模块路径相对 `y.mod` 所在目录，如 `import "lib/util"`；默认前缀为路径末段
  `util`，成员写 `util.greet(...)`，用 `as` 时写别名）；不支持选择性导入。
- 访问其它模块的成员必须带模块前缀，类同样可出现在类型位置与 `new` 里，枚举写成
  `模块前缀.枚举名.成员`；跨模块使用的顶层符号（函数、变量、类、接口、枚举等）
  必须在声明处加 `export`，否则报 `S0060`；裸写其它模块的符号报 `S0068`/`S0069`。
- 相对文件导入 `import "sub/util.y"`（含 `./`、`../`）只把该文件纳入编译单元，
  不构成跨模块可见性，不能用来绕过前缀与 `export` 规则。
- 模块归属只由源文件所在目录决定，与文件如何进入编译单元无关：无论通过 `entry`、
  `sources`、通配符（含 `**/*.y`）、`deps`/`modules`、伴随文件还是 `import` 展开
  加入，子目录中的文件仍归属其所在子目录模块。
- `runtime` 仍自动并入且其符号可在任意模块裸用，不受上述限制。
- 实现状态：该严格子目录模块隔离是目标规范，尚未实现。当前实现只按路径中的
  `modules/<包>/` 推导包名（`pkgOfPath`），`y.mod` 工程内文件（含子目录）包名
  均为空、共用同一命名空间，因此目前子目录之间可以不经 `import` 直接裸名互访。

---

## 12. 全局函数与模块包


### 12.1 全局函数

```yi
print("a", 1, true)        // 可变参数打印
assert(cond, "msg")        // 断言失败退出
panic("致命错误")          // 打印并退出
```

### 12.2 string 内置方法

`length isEmpty trim toUpperCase toLowerCase toString contains startsWith endsWith
indexOf charCodeAt charAt substring replace split toInt toFloat`

```yi
var s = "Hello, YI"
print(s.length)            // 9 get方式，只读
print(s.toUpperCase())     // "HELLO, YI"
print(s.charAt(0))         // "H"
print(s.charCodeAt(0))     // 72
print(s.split(","))        // ["Hello", " YI"]
print(atoi("42"))          // 42（strconv）
```

### 12.3 容器方法

```yi
var a: Vector<int> = []
a.push(1)                  // 追加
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


## 13. C 语言互操作（C 映射）

### 13.1 支持范围与实现状态

| 能力 | 规范 | 当前实现 |
| --- | --- | --- |
| C 函数声明与调用（`extern function`） | 支持 | Windows x64 系统 DLL 导入可用 |
| 标量类型 `int8..64` / `uint8..64` / `float32` / `float64` | 支持 | 部分：`float32` 仍按 double 传，32 位有符号返回值未符号扩展，Win64 浮点参数计数需修正 |
| C 兼容 `struct`（布局、按值传参/返回、`Ptr<T>`） | 支持（第 8 章） | 尚未实现：当前 `struct` 仍按 class 语义解析 |
| 定长数组 `T[N]`（直接声明与 struct 字段） | 支持：内联值、无对象头（见 2.7） | 尚未实现：当前仍按带对象头的堆数组处理 |
| 调用 C 语言实现的库（静态库/目标文件/自定义 DLL） | 支持 | 尚未实现：当前仅固定导入系统 DLL |
| 导出 YI 函数给 C | 见 13.6 | 仅 PE 导出表符号，无 C ABI 包装 |
| C 回调/函数指针、可变参数、C++ | 不支持 | — |

当前实现（C 结构体与 C 库链接尚未落地之前）：Windows x64 上未解析的 `extern` 符号
按名导入系统 DLL——默认 `msvcrt.dll`，部分 Win32 内核/线程/文件 API 归
`kernel32.dll`，winsock 名称归 `ws2_32.dll`（判断表写死在 `compiler/pe.y`）；被导入
的 DLL 里找不到名字时，程序在加载阶段失败（加载器报找不到过程入口点，进程无输出
退出）。Linux/ELF 链接器不做动态导入，未解析符号在链接时报"未解析符号"；其余架构
目前只能输出汇编/目标文件。

### 13.2 extern 声明与符号名

```yi
extern function c_strlen(s: Ptr<byte>): uint64     // 实际 C 符号 strlen
extern function memset(dst: Ptr<byte>, v: int32, n: uint64): Ptr<byte>
extern function c_remove(path: Ptr<byte>): int32   // 实际 C 符号 remove
extern "C" function c_getenv(name: Ptr<byte>): Ptr<byte>  // "C" 可写，仅作可读性
```

- `extern function` 只有签名、没有函数体（末尾分号可省略）；调用语法与普通函数相同。
- **声明名就是 C 符号名**，区分大小写，不加下划线或任何修饰。
- 唯一的名字改写规则：声明名以 `c_` 开头时，链接的 C 符号名去掉这个前缀
  （`c_remove`→`remove`、`c_getenv`→`getenv`、`c_free`→`free`），用来避开同包或
  程序里同名的 YI 函数。
- `extern "C"` 的字符串被解析后忽略，不改变任何行为（`extern` 本来就是 C ABI）。
- 作用域：直接写在用户程序（不属于任何包）里时按普通顶层函数名访问；写在
  `modules/` 的包里时只以「包名.名字」登记，供包内使用（如 `os/plat_windows.y`、
  `fs/fs_windows.y`、`net/net_windows.y`）。
- 签名里请使用与 C 原型完全对应的显式宽度类型（`int32`、`uint64`、`float64`…），
  不要用 `int`/`float` 这类平台宽度/别名类型代替 C 的 `int`/`double`；结构体、指针与
  定长数组按第 8 章和 13.5 映射。
- 不支持 `extern var` 声明（全局变量请用 C 访问函数）；不支持 C 可变参数声明；
  不要在 `extern` 签名里用 `string`/类/容器类型——它们会按对象引用原样传给 C，
  不做任何转换（C 字符串用 `Ptr<byte>` + `cstr()`/`String.fromCString`）。

### 13.3 调用约定与参数/返回值

`extern` 调用按目标平台的 C ABI 执行：标量按宽度放入整数/浮点寄存器，结构体按聚合体
规则传递和返回。

- Windows x64：前 4 个**参数位置**各占一个寄存器槽，浮点类型（`float32`/`float64`）
  放 `XMM0`–`XMM3`，整数/指针/小结构体放 `RCX`、`RDX`、`R8`、`R9`（按位置一一对应，
  不是整数与浮点各自计数）；第 5 个起入栈，调用方预留 32 字节影子空间，栈参数从
  `(%rsp)+32` 起。
- Linux（SysV x64）：前 6 个整数/指针参数进 `RDI`、`RSI`、`RDX`、`RCX`、`R8`、
  `R9`，前 8 个浮点参数进 `XMM0`–`XMM7`（各自计数），超出部分按顺序入栈。
- 标量：`int8..int64`/`uint8..uint64` 与指针走对应宽度的整数寄存器；`float32` 按
  32 位单精度、`float64` 按 64 位双精度走 XMM；返回值在 `%rax`/`%eax` 或 `%xmm0`，
  窄整型按 C ABI 的符号/零扩展规则处理（C 返回 `int32_t` 负值时 YI 侧得到 -1）。
- 结构体按值：
  - Windows x64：大小 1/2/4/8 字节的结构体按整数放进寄存器；其它大小由调用方分配
    临时副本并传指针。返回时 8 字节及以下走 `RAX`，更大的由调用方提供隐藏返回地址
    （通过 `RCX` 传入）。
  - Linux（SysV x64）：不超过 16 字节的结构体按 eightbyte 分类为 INTEGER/SSE 进
    整数/浮点寄存器（最多各两个）；更大的走栈/隐藏返回指针。具体以目标 ABI 为准。
  - 结构体形参/返回值直接写类型名，由编译器按上述规则生成传递序列；YI 自身普通函数
    （非 `extern`）的结构体按值语义传参/返回，内部寄存器约定由 YI 实现决定。
- 固定长度数组字段在结构体内联布局；作为 C 函数形参时数组退化为指针，`extern` 声明
  写 `Ptr<T>`。

> 当前实现注记：`compiler/backend_*.y` 的 `placeArgsC` 目前把浮点参数按 double 且
> 独立计数处理，`float32` 与 Win64 混合参数顺序尚未按上述 ABI 修正；32 位有符号
> 返回值也未做符号扩展（如 `atoi("-1")` 得到 `4294967295`）。这些属于待修实现问题，
> 以本节规范为准。

### 13.4 C 类型映射

| C 类型 | YI 写法 | 说明 |
| --- | --- | --- |
| `int8_t` / `signed char` | `int8` | 1 字节 |
| `uint8_t` / `unsigned char` | `uint8` | 1 字节 |
| `int16_t` / `short` | `int16` | 2 字节 |
| `uint16_t` / `unsigned short` | `uint16` | 2 字节 |
| `int32_t` / `int` | `int32` | 4 字节 |
| `uint32_t` / `unsigned int` | `uint32` | 4 字节 |
| `int64_t` / `long long` | `int64` | 8 字节 |
| `uint64_t` / `unsigned long long` | `uint64` | 8 字节 |
| `size_t` / `intptr_t` / `uintptr_t` / `ptrdiff_t` | 64 位目标 `uint64`/`int64`，32 位目标 `uint32`/`int32` | 指针宽度 |
| `float` | `float32` | 4 字节 |
| `double` | `float64`（`float` 是它的别名） | 8 字节 |
| `void*` / `T*` / `const T*` | `Ptr<T>` / `Ptr<byte>` | 8 字节（32 位目标 4 字节） |
| `char*`（C 字符串） | `Ptr<byte>` | YI `string` 不是 `char*` |
| `struct Foo` | `struct Foo` | 第 8 章；字段仅标量与定长数组 |
| `T field[N]`（结构体内） | `field: T[N]` | 内联数组，无对象头 |
| `T arg[]`（函数形参） | `Ptr<T>` | C 数组形参退化为指针 |
| `bool` / `_Bool` | 不能作 struct 字段；`extern` 签名用 `uint8`/`int32` | 按 0/非 0 解释 |
| `long double`、函数指针、`va_list` | 不支持 | — |

```yi
extern function c_strlen(s: Ptr<byte>): uint64
extern function memset(dst: Ptr<byte>, v: int32, n: uint64): Ptr<byte>
extern function c_remove(path: Ptr<byte>): int32

function main(): void {
    var s = "hello"
    print((string)c_strlen((Ptr<byte>)s.cstr()))   // 5

    var buf = new byte[](8)
    memset(&buf, 0, 8)
    buf[0] = 65
    print((string)buf[0])                          // 65
}
```

- 传入 YI `string` 要用 `s.cstr()`（返回内部 NUL 结尾字节缓冲的地址，当前返回类型是
  `int`，转 `(Ptr<byte>)`）；从 C 的 `char*` 构造 YI 字符串用
  `String.fromCString(addr)` / `String.fromCStringN(addr, n)`（会复制字节）。
- 可通过 `extern` 调 C 的 `malloc`/`free`（如 `extern function malloc(n: uint64): Ptr<byte>`、
  `extern function c_free(p: Ptr<byte>): void`）；C 堆内存不受 YI ARC 管理，需要手动
  配对释放。`new byte[](n)` 是连续字节缓冲，`&buf` 取元素首地址，可用于传 C 输出缓冲。

### 13.5 C 结构体、定长数组与指针

- YI `struct` 与 C 结构体二进制兼容（第 8 章）：字段顺序、类型宽度、定长数组长度与
  C 头文件一致即可直接互通；`sizeof` 结果应与 C 侧一致。
- 指针：`extern` 签名中的 `T*`/`const T*` 写成 `Ptr<T>`；`&value` 得到指向结构体
  首字节的 `Ptr<Struct>`；`new Struct` 在堆上分配裸结构体并返回 `Ptr<Struct>`；
  从 C 得到的地址用 `(Ptr<T>)addr` 转换。`p.f`、`p[i]`、`p ± n` 按结构体布局直接
  工作（见 8.4、2.6）。
- 按值：`extern function f(v: Packet): Packet` 按目标 C ABI 传递/返回结构体值
  （见 13.3）。
- 定长数组：结构体字段 `T[N]` 与 C 的 `T field[N]` 一一对应，内联存放、无额外头；
  通过 `p.arr[i]` 读写。直接声明的 `var a: T[N]` 同样无对象头，`&a` 得到指向首元素的
  `Ptr<T>`，可传给 C 函数；C 函数形参中的数组是指针，声明为 `Ptr<T>`。
- 指针字段：受 8.1 字段类型限制，C 结构体里的指针成员用同宽度整数保存地址
  （64 位目标 `uint64`，32 位目标 `uint32`），访问时再 `(Ptr<T>)field`。
- 传给 C 的动态字节缓冲用 `new byte[](n)`（连续内存），`&buf` 得到 `Ptr<byte>`。
- C 结构体含位域、`#pragma pack`、union、`long double` 或非默认对齐时不支持直接映射。

```yi
// 对照 C 侧：struct packet { uint8_t tag; uint32_t values[4]; uint8_t flags; };
struct Packet {
    tag: uint8          // 偏移 0
    values: uint32[4]   // 偏移 4（1..3 填充），大小 16
    flags: uint8        // 偏移 20
}                       // 总大小 24（21..23 尾部填充）

extern function lib_send(fd: int32, p: Ptr<Packet>, n: uint64): int32
extern function lib_make_packet(): Packet      // 按值返回

function main(): void {
    var pkt = Packet { tag: 1, values: [10, 20, 30, 40], flags: 1 }
    print((string)sizeof(Packet))               // 24
    print((string)pkt.values[2])                // 30
    // lib_send(1, &pkt, (uint64)sizeof(Packet)) // 假设已链接对应 C 库
    // var q = lib_make_packet()                // 按值返回，整体拷贝到 YI 结构体
}
```

### 13.6 导出到 C 与 C 库链接现状

- 顶层 `export function` 位于用户程序单元（不属于任何包）时，Windows x64 链接器会
  把导出名（YI 函数名）写入 PE 导出表，内部符号形如 `_YI_F_<名字>`；`modules/`
  包里的 `export` 只表示跨包可见，不写导出表。
- 导出函数沿用 YI 内部调用约定（`placeArgs`），没有按 C ABI 生成包装器或头文件；
  C 程序不能稳定地直接调用导出的 YI 函数，也不能直接使用 YI 的类/字符串/容器对象。
- C 库链接（规划、尚未实现）：目标是由工程配置/命令行把 C 静态库、目标文件或自定义
  DLL 交给链接器，使 `extern` 声明能解析任意 C 库符号；当前 Windows x64 只按符号名
  导入 `msvcrt`/`kernel32`/`ws2_32` 中的系统函数，Linux/ELF 与其它架构尚不支持链接
  外部 C 库。C 回调/函数指针、C 头文件自动生成、可变参数 C 函数也不支持。
- 明确不支持 C++（名字改编、类、引用、异常、模板均无支持）。

---

## 14. 完整示例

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
    n: int = 0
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
