# YI 语言设计文档 v1.0（bootstrap 编译器）

YI 是一门**静态类型、编译型、可自举**的系统级语言：源文件扩展名 `.y`，编译器自身用
YI 写成。自举链为：

```text
bin/by.exe      stage-0（C 实现）
   └─→ bin/y.exe    第一代 YI 编译器（old/）
          └─→ bin/y2.exe   第二代分层编译器（compiler/，MIR + 多目标后端）
                 └─→ 固定点（y2 编译自身，产物字节稳定）
```

本文是**语言规范**：语法 + 语义 + 运行时约定 + 工程约定，每章带 BNF 产生式，
完整文法汇总在[附录 A](#附录-a完整-bnf)。

> **版本说明**：本规范对应 **bootstrap 编译器（v0.5 规划线）**。与当前仓库
> `bin/y2.exe` 已落地能力的差异，统一列在[附录 C](#附录-c与当前实现的差异)，
> 未落地的条目按"目标规范"处理。

| 项目 | 取值 |
| --- | --- |
| 源文件 | `.y`（UTF-8，可带 BOM） |
| 工程文件 | `y.mod`（旧名 `yi.mod` 兼容） |
| 架构 | `x64`、`x86`、`arm`、`arm7`、`arm9`、`m3`、`m4`、`m0`、`mips`、`mips64`、`loongarch`、`arm64`、`riscv` |
| 平台 | `windows`、`linux`、`darwin`、`noos`（裸机） |
| 默认目标 | `x64` + 宿主平台 |
| 语句分隔 | 换行或分号（分号可省略） |

```yi
function main() {
    print("你好，YI")
}
```

注意：无返回值的函数**不写返回类型**（`void` 已从语言中删除）。

---

## 目录

1. [词法](#1-词法)
2. [类型系统](#2-类型系统)
3. [变量与常量](#3-变量与常量)
4. [表达式](#4-表达式)
5. [语句](#5-语句)
6. [函数、闭包与多返回值](#6-函数闭包与多返回值)
7. [类与对象](#7-类与对象)
8. [结构体（POD）](#8-结构体pod)
9. [接口与枚举](#9-接口与枚举)
10. [泛型](#10-泛型)
11. [模块、工程与构建](#11-模块工程与构建)
12. [标准库速查](#12-标准库速查)
13. [C 语言互操作](#13-c-语言互操作)
14. [诊断、优化与工具链](#14-诊断优化与工具链)
15. [完整示例](#15-完整示例)
- [附录 A：完整 BNF](#附录-a完整-bnf)
- [附录 B：速查表](#附录-b速查表)
- [附录 C：与当前实现的差异](#附录-c与当前实现的差异)

---

## 1. 词法

### 1.1 字符与位置

- 源文件按**字节**读入（UTF-8 不重新解码），字符串里的多字节字符原样保存。
- 文件开头的 UTF-8 BOM（`EF BB BF`）会被跳过。
- 行号、列号都从 **1** 开始；列按字节计数，换行符重置列号。

### 1.2 空白与注释

空白：空格、制表符、回车、换行。换行不产生 token，但**会影响字符串字面量**
（见 1.4）与 `return` 的取值（见 5.6）。

```yi
// 行注释：到行尾
/* 块注释：不支持嵌套，遇到第一个 */ 结束 */
```

未闭合的块注释报 `L0003`，未闭合的字符串报 `L0002`。

### 1.3 标识符与关键字

标识符：`[A-Za-z_][A-Za-z0-9_]*`。关键字共 **46** 个：

```
var   let     const    function  return   alias    extern
if    else    switch   case      default  for      while
break continue in      class     extends  interface
this  super   new      public    private  protected
static override weak   struct    enum     async    inline
await try     catch    finally   throw    import   export
is    as      test     true      false    nil
```

与上一版相比删除的关键字：`void`（无返回值不再声明）、`defer`、`using`、`unsafe`、
`where`。

**上下文关键字**（不在关键字表里，按语法位置识别）：`implements`（类声明）、
`get` / `set`（属性访问器）、`init` / `deinit`（特殊方法名）、`sizeof`（后跟 `(`）。

**关键字可以作为成员名**：`struct` / `class` / `interface` 的**字段名、方法名、属性名**
以及成员访问 `x.名字` 都允许关键字，用于对齐外部 API 或数据字段名：

```yi
struct Header {
    in: uint32            // in 是关键字，但这里是字段名
    size: uint32
}

class Packet {
    new: int = 0          // 关键字 new 作字段名
    is(): bool { return this.new > 0 }     // 关键字 is 作方法名
}

function main() {
    var h = Header { in: 1, size: 2 }
    print((string)h.in)
    var p = new Packet()
    p.new = 3
    print((string)p.is())
}
```

> 该能力属于 bootstrap 编译器的目标规范；当前 `bin/y2.exe` 的类体解析只接受
> 标识符作成员名（用关键字会报 `P0024`），见附录 C.2。

局部变量名、参数名、函数名、类名、接口名、枚举名仍然**不能**是关键字。

`let` 与 `var` 同义（都声明可变变量；`let`/`const` 在语义阶段标记为不可变）；
`async`/`await` 保留关键字但**暂不支持**（计划 0.5 版本实现，当前使用报错）。

### 1.4 字面量

**整数**：十进制、`0x` 十六进制、`0b` 二进制，允许 `_` 分隔（`0x1F`、`0b1010`、`1_000_000`）。
**浮点**：带小数点的形式（`3.14`、`1.0e9`）。

**字符**：单引号包裹**一个字节**，产出 ASCII 码（类型 `int`）：`'a'`、`'\n'`、`'\\'`、`'\''`。

**字符串**：双引号 `"..."` 或反引号 `` `...` ``。

两个新规则：

1. **字符串可以跨行**。字面换行**不进入**字符串值：跨行书写等价于把各行文本首尾相接。
   需要换行符请写 `\n`。
2. **相邻字符串自动拼接**。同一条表达式内，两个字符串字面量之间只允许空白、注释与换行，
   它们会被拼成一个字符串（与跨行书写是同一机制）。

```yi
var a = "hello"
var b = "hello" " " "world"        // 自动拼接 → "hello world"

var sql = "SELECT id, name "
          "FROM users "
          "WHERE id > 0"           // 跨行 → "SELECT id, name FROM users WHERE id > 0"

var greeting = "第一行
第二行"                                 // 跨行 → "第一行第二行"（不含换行）
print("要换行请写 \\n：a\nb")
```

转义序列：

| 写法 | 含义 |
| --- | --- |
| `\n` | 换行（10） |
| `\r` | 回车（13） |
| `\t` | 制表（9） |
| `\0` | NUL（0） |
| `\\` | 反斜杠 |
| `\"` | 双引号 |
| `\'` | 单引号 |
| `\x`（其它） | 丢弃反斜杠，保留 `x` |

### 1.5 运算符与标点

按 **3 字符 → 2 字符 → 1 字符**最长匹配：

| 长度 | 符号 |
| --- | --- |
| 3 | `...` |
| 2 | `==` `!=` `<=` `>=` `&&` `\|\|` `++` `--` `+=` `-=` `*=` `/=` `%=` `&=` `\|=` `^=` `=>` `->` `::` |
| 1 | `+` `-` `*` `/` `%` `=` `<` `>` `!` `&` `\|` `^` `~` `?` `:` `;` `,` `.` `(` `)` `[` `]` `{` `}` `@` `#` |

- **`<<` / `>>` 不合并成单个 token**：词法拆成两个 `<` / `>`，这样 `Vector<Vector<int>>`
  的两个 `>` 能被类型解析器逐个消费；表达式层的移位由表达式解析器把"相邻两个相同符号"
  组合成移位运算符（见 4.2）。
- **行首的 `*` 视为解引用**，不并成乘法，因此下面两行是"解引用赋值"：

```yi
var p = &x
*p = 99
```

### 1.6 词法 BNF

```bnf
identifier      ::= ( letter | "_" ) { letter | digit | "_" }
keyword         ::= ? 1.3 列出的 46 个保留字 ?
integer-literal ::= decimal | "0x" hex-digits | "0b" bin-digits
float-literal   ::= digits "." digits [ exponent ]
string-literal  ::= '"' { string-char | newline } '"'
                  | '`' { string-char | newline } '`'
char-literal    ::= "'" ( char | escape ) "'"
escape          ::= "\" ( "n" | "r" | "t" | "0" | "\" | '"' | "'" | char )
comment         ::= "//" { ? 除换行外的任意字符 ? }
                  | "/*" { ? 到第一个 "*/" 为止 ? } "*/"
```

---

## 2. 类型系统

### 2.1 基本类型

| 类型 | 宽度 | 说明 |
| --- | --- | --- |
| `bool` | 1 | `true` / `false`，按 0/非 0 解释 |
| `byte` `int8` `uint8` | 1 | 1 字节整数（`byte` 无符号） |
| `int16` `uint16` | 2 | 2 字节整数 |
| `int32` `uint32` | 4 | 4 字节整数 |
| `int64` `uint64` | 8 | 8 字节整数 |
| **`int` `uint`** | **目标字长** | 机器字长整数：64 位目标 8 字节，32 位目标 4 字节 |
| `float32` | 4 | 单精度浮点 |
| `float64` | 8 | 双精度浮点 |
| `string` | 目标字长（指针） | 字符串对象，等价于运行时类 `String` |
| `nil` | 目标字长 | 空引用（唯一的空值） |
| `any` | 目标字长 | 任意值；`Object` 是它的别名写法 |

已从语言中**删除**的类型名：

| 删除项 | 替代写法 |
| --- | --- |
| `void` | 不写返回类型（无返回值函数） |
| `isize` / `size_t` | `int` / `uint`（已经是机器字长） |
| `float` / `double` | `float64`（`float32` 表示单精度） |

宽度语义：

- 字段、定长数组元素、`Array<T>` 元素、指针解引用（`*p`、`p[i]`）都按**元素自然宽度**
  访存：读入时按符号/零扩展到机器字长，写回时截断到目标宽度。
- 局部变量与函数参数统一占一个字长槽，**算术按机器字长进行**，中间结果不会因窄类型
  溢出而回绕；只有写回字段/元素/指针目标时才截断。
- 有符号/无符号只影响比较、除法与右移（都按补码执行）。

### 2.2 引用类型与对象模型

类实例、字符串、容器都是**堆对象**，布局统一：

| 偏移 | 内容 |
| --- | --- |
| `0` | 类 id（类限定名的 FNV-1a 32 位哈希；`is` 判定用） |
| `8` | 引用计数 `rc` |
| `16` | 内建 kind（`Off.Flags`） |
| `24` | kind（`Off.Kind`） |
| `32` | 长度（`Len`） |
| `40` | 容量（`Cap`） |
| `48` | 数据指针（`Data`） |
| `56` | 辅助槽（容器元素字节宽度 `ESz`） |
| `64` | 辅助槽 2（容器元素装箱标签 `ETag`） |
| 之后 | 类字段（按声明顺序） |

内建 kind：

| kind | 类型 |
| --- | --- |
| 1 | `String` |
| 2 | `Vector<T>` / `List<T>` |
| 3 | `Map<K,V>` |
| 4 | `Set<T>` |
| 5 | `Buffer` |
| 7 | `File` |
| 8 | `Error` 及其派生 |
| 9 | `Event` |
| 10 | `Array<T>`（原生紧凑数组） |

所有类在未写显式父类时**隐式继承运行时类 `Object`**（提供 `typeName()` /
`toString()` / `equals()`），因此 `x is Object` 对任何非空引用为真。

### 2.3 容器类型

| 类型 | 语义 | 元素布局 |
| --- | --- | --- |
| `Array<T>` / `T[]` | 原生紧凑数组，长度不可变 | 按 `sizeof(T)` 紧凑存放 |
| `T[N]` | **内联定长数组值类型**（见 2.5） | 无对象头，`N * sizeof(T)` 字节 |
| `Vector<T>` | 动态数组，可增删 | 元素 16 字节装箱 |
| `List<T>` | 与 `Vector<T>` 同布局的序列（`new List<T>()` 创建） | 同上 |
| `Map<K,V>` | 哈希映射 | 条目 32 字节（键/值各一箱），空槽 tag = -1 |
| `Set<T>` | 哈希集合 | 与 Map 同布局，只用键槽 |
| `Buffer` | 可增长字节缓冲 | 1 字节元素 |

- 容器都是运行时类，编译任何程序都会自动并入 `runtime`，**不需要 `import`**。
- 容器是元素的**所有者**：写入时对引用元素 `retain`，删除/销毁时 `release`。
- **追加统一用 `push(x)`**（`Vector` / `List` / `Set`）；`add` 已删除。
- `Map`/`Set` 是开放寻址哈希表：容量为 2 的幂，装载因子超过 1/2 时翻倍；
  迭代顺序由槽位分布决定（不保证插入序）。

### 2.4 指针类型

裸指针写作 `Ptr<T>`，`&T` 是等价写法，宽度等于目标字长。

```yi
var x: int = 42
var p: Ptr<int> = &x
var v = *p            // 解引用读
*p = 99               // 解引用写
var q: Ptr<int> = p + 3
var w = q[-1]
var addr = (int)q            // 指针 → 整数（纯位直通）
var p2 = (Ptr<int>)0x1234    // 整数 → 指针（纯位直通）
var n = sizeof(int)          // 目标字长（x64 为 8）
```

规则：

- `*p` / `p[i]` / `p.f` / `p ± n` 要求接收者是 `Ptr<T>`，语义阶段按类型分派，
  与容器下标 `a[i]`、对象字段 `o.f` 互不冲突。
- `p[i]` 的地址 = `p + i * sizeof(T)`；`p ± n` 同理，单位是**元素**。
- 需要按字节偏移时先转整数：`*((Ptr<byte>)((int)p + off))`。
- `sizeof(T)` 为编译期常量：标量取 2.1 的宽度，`struct` 取布局大小，
  `T[N]` 返回 `N * sizeof(T)`。

### 2.5 定长数组 `T[N]`

`T[N]` 是**内联值类型**，与 C 数组一致：没有对象头、没有长度字段、不参与 ARC。

- `N` 必须是**整数字面量**；运行期长度用 `new T[](n)`。
- 第 `i` 个元素地址 = 基址 + `i * sizeof(T)`；下标不做越界检查。
- 直接声明即内联分配并清零；可用同长度数组字面量初始化（元素个数必须等于 `N`）。
- `&a` 得到指向首元素的 `Ptr<T>`（等价 `&a[0]`）。
- 值语义：赋值、传参、返回、放进结构体字段都**整体拷贝**。
- 没有 `length` 成员；不能用 `new` 分配。

```yi
var magic: uint8[4] = [127, 69, 76, 70]   // 内联 4 字节
var words: uint32[3]                       // 内联 12 字节，全 0
words[1] = 100
var p: Ptr<uint32> = &words
```

### 2.6 函数类型

`function(A, B): R` 表示函数值（闭包）；返回类型可省略，省略即"无返回值"。

- 函数值在内存里是 **16 字节闭包对象**：`[0]` = 代码地址，`[8]` = 外层栈帧指针（env）。
- 调用函数值写 `f(args)`，编译器生成间接调用。
- **闭包已实现**：lambda 可以读取外层函数的局部变量（通过 env 指向的外层栈帧）。

### 2.7 类型转换规则

`(T)x` 形式**只能用白名单内的类型名**：

`int/int8/int16/int32/int64`、`uint/uint8/uint16/uint32/uint64`、`byte`、
`float32/float64`、`bool/string/String/any`、`Vector/Map/Set/List/Buffer/Array/Error/Event/Object/Ptr`。

`(MyClass)x` 不会解析成强转；类之间的窄化用 `as`。

允许的转换（其余报 `S0034`）：

| 源 → 目标 | 允许 | 语义 |
| --- | --- | --- |
| 数值 ↔ 数值 | ✔ | 整数↔浮点真转换；窄化截断 |
| `string` → 数值/布尔 | ✔ | 按文本解析 |
| 数值/布尔/对象 → `string` | ✔ | 见下 |
| 任意 ↔ `any` / `Object` | ✔ | 装箱/位直通 |
| 引用、指针、函数值 → 整数 | ✔ | 纯位直通 |
| 整数 → 指针 | ✔ | 纯位直通 |
| 类 → 父类/接口 | ✔ | 指针不变 |
| 类型参数 ↔ 任意类型 | ✔ | 擦除后按装箱值处理 |

`(string)x` 的运行时规则：整数 → 十进制文本；`bool` → `"true"`/`"false"`；
浮点 → 最短往返文本；字符串 → 原值（补一次计数）；对象 → 调用 `toString()`
（没有实现则退化为类名）；`any`/泛型参数 → 堆对象取文本，其余当整数。

---

## 3. 变量与常量

```yi
var x = 1                       // 可变，类型由初始值推断
var y: int = 2                  // 可变，显式类型
let z = 3                       // 不可变（再次赋值报错）
const K = 4                     // 同上
var g: int                      // 未初始化：清零
var v: Vector<int> = []         // 显式容器类型
weak var w: Node = nil          // 弱引用（非拥有，不触发 deinit）
```

```bnf
global-var-decl ::= ( "var" | "let" | "const" ) single-var { "," single-var }
                    [ "=" expression ] [ ";" ]
var-decl        ::= ( "var" | "let" | "const" ) single-var { "," single-var }
                    [ "=" expression ]
single-var      ::= identifier [ ":" type ]
```

- 单个变量：类型可省略（推断）或只写类型（初值清零/`nil`）。
- **多个变量**：只在初始化表达式是"多返回值调用"时合法（见 6.5），
  个数必须与返回值个数一致；这是**唯一的绑定形式**，语言的解构语法已删除。
- 顶层全局变量与类字段的初值若不是字面量（`new` / `[]` / 调用等），
  编译器生成隐式全局初始化函数，在 `main` 之前执行。

---

## 4. 表达式

### 4.1 优先级与结合性

从低到高：

| 优先级 | 运算符 | 结合性 |
| --- | --- | --- |
| 1（最低） | `\|\|` | 左 |
| 2 | `&&` | 左 |
| 3 | `\|` | 左 |
| 4 | `^` | 左 |
| 5 | `&` | 左 |
| 6 | `==` `!=` `is` `as` | 左 |
| 7 | `<` `>` `<=` `>=` | 左 |
| 8 | `<<` `>>`（相邻 `<<`/`>>` 组合） | 左 |
| 9 | `+` `-` | 左 |
| 10（最高） | `*` `/` `%` | 左 |
| — | 三元 `? :` | 右 |
| — | 赋值 `=` `+=` `-=` `*=` `/=` `%=` `&=` `\|=` `^=` | 右 |

一元前缀：`-` `!` `~` `+` `&`（取地址） `*`（解引用） `++` `--`；
后缀：`++` `--`、成员 `.`、调用 `( )`、下标 `[ ]`。

### 4.2 表达式 BNF

```bnf
expression     ::= ternary [ assign-op expression ]
assign-op      ::= "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "&=" | "|=" | "^="
ternary        ::= binary
                 | binary "?" expression ":" expression
binary         ::= unary { binary-operator unary }
                 (* 优先级：|| 1, && 2, | 3, ^ 4, & 5, == != is as 6,
                    < <= > >= 7, << >> 8, + - 9, * / % 10 *)
unary          ::= ( "-" | "!" | "~" | "+" ) unary
                 | "&" unary | "*" unary
                 | ( "++" | "--" ) unary
                 | postfix
postfix        ::= primary { "." ( identifier | keyword )
                          | "(" [ arguments ] ")"
                          | "[" expression "]"
                          | "++" | "--" }
arguments      ::= argument { "," argument }
argument       ::= [ identifier ":" ] expression        (* 命名实参 *)
primary        ::= integer-literal | float-literal | string-literal | char-literal
                 | "true" | "false" | "nil" | "this" | "super"
                 | "new" type [ "(" [ arguments ] ")" ]
                 | "sizeof" "(" type ")"
                 | lambda
                 | "(" type ")" unary                     (* 强转，类型名限白名单 *)
                 | "(" expression ")"
                 | array-literal | map-literal | struct-literal
                 | identifier
array-literal  ::= "[" [ expression { "," expression } ] "]"
map-literal    ::= "{" [ expression ":" expression
                         { "," expression ":" expression } ] "}"
struct-literal ::= identifier "{" identifier ":" expression
                         { "," identifier ":" expression } "}"
lambda         ::= "(" [ lambda-param { "," lambda-param } ] ")"
                       "=>" ( expression | block )
lambda-param   ::= identifier                     (* 类型由调用上下文自动推导 *)
```

### 4.3 字面量与构造

```yi
var a = 42
var f = 3.5
var s = "text"
var c = 'A'
var ok = true
var nothing = nil

var nums: Vector<int> = [1, 2, 3]           // 数组字面量 → Vector<T>
var empty: Vector<int> = []                 // 空向量
var m: Map<string, int> = {"a": 1, "b": 2}  // 映射字面量
var me: Map<string, int> = {}               // 空映射
var pt = new Point(1, 2)                    // 构造类实例
var buf = new byte[](16)                    // 动态数组：16 个 byte
var fixed: int[4] = [0, 0, 0, 0]            // 定长数组（内联）
var v3 = Vec3 { x: 1.0, y: 2.0 }            // 结构体字面量（按字段名）
```

细节：

- 数组字面量元素类型由期望类型或首元素推断；`[1,2,3]` 是 `Vector<int>`。
  上下文是原生数组类型（`T[]` / `T[N]`）时构造紧凑 `Array<T>`。
- 映射字面量的键/值类型同样由上下文或首项推断；空 `{}` 需要上下文给出类型。
- 结构体字面量只在 `标识符 { 标识符 :` 形状下识别。
- `new T(args)`：分配对象 → 写字段默认值 → 调用 `init`；
  `new T[](n)` / `new T[n]`：原生数组（长度可为运行期表达式）；
  `new Struct`：堆上裸结构体，返回 `Ptr<Struct>`。

### 4.4 访问与调用

```yi
obj.field            // 字段读（field 可以是关键字）
obj.field = v        // 字段写
obj.method(a, b)     // 方法调用
pkg.func(x)          // 模块限定调用
Class.staticFn()     // 静态方法
arr[i]               // 容器下标（Vector/Array/Map）
p.f / p[i] / *p      // 指针访问（Ptr<T>）
f(1)                 // 调用函数值（闭包）
```

- 整包导入的模块，成员必须带包前缀（`fs.exists(...)`）；分组导入的成员可直接裸用
  （见 11.1）。
- 命名实参 `f(b: 2, a: 1)` 按形参名就位；未给出的形参必须有默认值或被补 0。
- 可变参数 `function sum(...xs: int)` 在函数体内是 `Vector<int>`；元素类型为
  `string` 时，数值实参在调用点自动转文本（`print`/`println`/`fmt.sprintf` 依赖它）。

### 4.5 `is` / `as`

- `x is T` → `bool`，仅在 `T` 是引用/容器/接口类型时有意义：
  - `x is Object` / `x is any`：非 `nil` 即为真；
  - `x is string`：按对象头 kind == 1 判定；
  - `x is Vector`/`Map`/`Set`/`Buffer`/`Array`/`Error`/`Event`：按 kind 判定；
  - `x is 类名` / `x is 接口名`：对"该类及其全部派生类（或实现该接口的类）"
    的类 id 逐个比较后合并；
  - `x is int`/`float64` 等**数值类型恒为 `false`**（数值没有类 id）。
- `x as T` → 静态窄化，**不做运行期检查**（直接沿用指针）。

### 4.6 字符串拼接

`a + b` 在**任一侧是 `string`** 时为拼接，另一侧自动转文本（规则同 2.7 的 `(string)`）：
`"n = " + 42` → `"n = 42"`。两侧都是数值时是算术加法，`+=` 同理。

```yi
var s = "合计：" + 3 + "/" + 4       // "合计：3/4"
var t = "x"
t += 1                               // "x1"
```

> 字面量层面的"跨行 + 相邻自动拼接"见 1.4；这里的 `+` 拼接用于变量与表达式。

---

## 5. 语句

语句之间用换行或分号分隔（分号可省略，空语句忽略）。

```bnf
block          ::= "{" { statement } "}"
statement      ::= ";" | block | var-decl | weak-var-decl
                 | if-stmt | while-stmt | for-stmt | switch-stmt
                 | return-stmt | break-stmt | continue-stmt
                 | throw-stmt | try-stmt | expression-stmt
weak-var-decl  ::= "weak" var-decl
```

### 5.1 条件分支

```yi
if x > 0 {
    print("正数")
} else if x < 0 {
    print("负数")
} else {
    print("零")
}
```

```bnf
if-stmt ::= "if" expression block [ "else" ( if-stmt | block ) ]
```

条件按"非 0 为真"求值；分支体必须是语句块（没有单语句形式）。

### 5.2 循环

```yi
var i = 0
while i < 10 {
    i += 1
}

var xs: Vector<int> = [1, 2, 3]
for v in xs { print(v) }          // 遍历容器

var m: Map<string, int> = {"a": 1}
for k, v in m { print(k, v) }     // 遍历映射（键, 值）

for var j = 0; j < 3; j += 1 {    // 计数循环（区间 a..b 已删除）
    print(j)
}
```

```bnf
while-stmt ::= "while" expression block
for-stmt   ::= "for" identifier "in" expression block
             | "for" identifier "," identifier "in" expression block
             | "for" ( "var" | "let" | "const" ) identifier "in" expression block
             | "for" [ var-decl | expression ] ";" [ expression ] ";"
                     [ expression ] block
```

可遍历类型：`Vector<T>`、`List<T>`、`Array<T>`、`T[N]`、`Map<K,V>`（两变量形式）、
`Set<T>`。**字符串不支持 `for-in`**，请用 `s.charCodeAt(i)`；计数循环用 C 风格
`for var i = 0; i < n; i += 1`（区间表达式 `a..b` / `a..=b` 已删除）。

### 5.3 `switch`

```yi
switch n {
case 1: print("一")
case 2, 3: print("二三")
default: print("其它")
}
```

```bnf
switch-stmt    ::= "switch" expression "{" { switch-item } "}"
switch-item    ::= case-clause | default-clause | ";"
case-clause    ::= "case" expression { "," expression } ":" { statement }
default-clause ::= "default" [ ":" ] { statement }
```

语义：按书写顺序对每个 `case` 值做相等比较，命中即执行并**结束整个 switch**
（**明确不贯穿**：没有 fallthrough，也不需要 `break`；`case` 后可列多个值；
`break` 只用于循环，switch 分支里不需要也不能写 `break` 来跳转到下一个分支）。

### 5.4 `try` / `catch` / `finally` / `throw`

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

throw Error.of("请求失败")
```

```bnf
try-stmt     ::= "try" block { catch-clause } [ "finally" block ]
catch-clause ::= "catch" [ "(" identifier [ ":" type ] ")" ] block
throw-stmt   ::= "throw" expression
```

语义：

- `catch (e: T)` 按 `T` 依次匹配抛出值的运行期类型；不写参数（`catch { }`）捕获任意值。
- 未捕获异常沿调用栈展开（每个调用点后检查"待处理异常"标志并立即返回），
  直到 `main`；仍未捕获时向 stderr 打印 `uncaught error: <msg>` 并 `exit(3)`。
- `finally` 无论正常结束还是异常展开都会执行。
- `throw` 的惯例值是 `Error`：用 `Error.of("消息")` 构造
  （构造签名 `init(desc: int, text: string)`）；`e.message()` 取文本，
  `e.stack()` 取抛出点采集到的调用栈。

> 资源清理：语言不再提供 `defer` / `using`，清理只由 ARC（局部对象离开作用域时
> `release`，计数归零前调用 `deinit`）完成。

### 5.5 `return` / `break` / `continue`

```bnf
return-stmt   ::= "return" [ expression { "," expression } ]
break-stmt    ::= "break"
continue-stmt ::= "continue"
```

- `return` 只有**在同一行**跟随表达式时才带返回值（换行/`}`/文件结束视为无返回）。
- 多条返回值用逗号分隔（见 6.5）；个数必须与函数的返回类型列表一致。
- 非"无返回值"函数缺少返回路径时，兜底返回 0/`nil`。

---

## 6. 函数、闭包与多返回值

### 6.1 函数声明

```yi
function add(a: int, b: int): int {
    return a + b
}

function greet(name: string = "世界") {   // 无返回类型：不需要写 void
    print("你好，" + name)
}

greet()                  // 默认值生效
greet(name: "YI")        // 命名实参

function sum(...xs: int): int {           // 可变参数
    var total = 0
    for v in xs { total += v }
    return total
}

extern function strlen(s: Ptr<byte>): uint64   // 外部声明（见 13 章）
```

```bnf
function-decl ::= "function" identifier [ type-params ] "(" [ parameters ] ")"
                  [ return-type ] block
parameters    ::= parameter { "," parameter }
parameter     ::= [ "..." ] identifier [ ":" type ] [ "=" expression ]
type-params   ::= "<" identifier { "," identifier } ">"
return-type   ::= ":" ( type | "(" type { "," type } ")" )
```

- **无返回值不写返回类型**；`void` 已删除，也不能出现在类型位置。
- 参数可省略类型（按 `any` 处理，不推荐）。
- 默认值只在调用点未给出该实参时求值。
- 方法的默认参数与可变参数和顶层函数完全一致：实例方法、静态方法、`init` 构造都支持；
  `...xs: T` 在方法体内同样是 `Vector<T>`，调用点把多余实参打包传入。
- 顶层函数可以重载（同名不同参数列表），调用点按实参打分选最匹配的一个。
- 泛型约束（`where`）语法已删除：类型参数不携带约束。

### 6.2 `inline`

`inline` 是声明修饰符（`inline function f(...)`），只是优化提示：

- 只有函数体**恰为一条 `return <表达式>`** 时才可能展开；多语句函数、带 `this` 的方法、
  泛型函数不参与。
- 形参在展开点被实参替换；同一形参出现多次时要求实参无副作用，否则放弃展开。
- `-O1` 起可用，`-O2`/`-O3` 更积极。

### 6.3 `init`：程序启动钩子

顶层 `function init()` 可以**重复定义**（不参与重载，不需要 `export`）。所有 `init`
在**全局变量初始化之后、`main` 之前**按声明顺序执行：

```yi
var g_ready: bool = false

function init() { g_ready = true }
function init() { print("初始化完成") }

function main() { print(g_ready) }   // true
```

约束：`init` 不能有参数，不能有返回类型。

### 6.4 Lambda 与闭包（已实现）

lambda 只能作为调用实参传递（如 `map` / `filter` / `reduce` / 接收函数类型形参的接口）。

```yi
function apply(v: int, f: function(int): int): int {
    return f(v)
}

function main() {
    var xs: Vector<int> = [1, 2, 3]
    var ys = xs.map((v) => v * 10)              // 表达式体
    var plus1 = xs.map((v) => v + 1)            // 参数与返回类型自动推导
    var block = xs.map((v) => { return v + 1 }) // 块体同样必须使用 =>

    // 捕获外层局部变量：lambda 作为实参传入
    var base = 100
    print((string)apply(5, (v) => v + base))    // 105
}
```

```bnf
lambda         ::= "(" [ lambda-param { "," lambda-param } ] ")"
                   "=>" ( expression | block )
lambda-param   ::= identifier
```

实现与约束：

- lambda **不使用 `function` 关键字**（`function` 只用于函数声明和函数类型）。
- lambda **必须使用 `=>`**：形如 `(x) => x + 1`、`(x) => { ... }`、`() => { ... }`；
  不接受省略 `=>` 的裸块体 `(x) { ... }`。
- lambda **只能作为调用实参**传递（`map` / `filter` / `reduce` / 回调 / `Thread.start` 等）；
  不能赋值给变量或字段、不能作为返回值、不能单独出现在其它表达式中，否则报 `S0096`。
- lambda **参数和返回值都不声明类型**（全自动推导）：参数类型来自调用上下文的函数类型，
  返回类型来自表达式体或 `return` 语句；写 `(x: int)` 或 `(x): int` 会报 `P0006`。
- 块体 lambda 没有 `return` 值时推导为无返回值。
- 闭包对象 16 字节：`[0]` 代码地址、`[8]` 外层栈帧指针；调用时作为隐含第 0 个实参。
- 闭包**可以读取**外层函数的局部变量（按"外层栈帧 + 槽偏移"读）。
  **不要修改**外层变量：捕获是只读快照语义，写回不保证生效。
- 闭包体的引用计数登记与外层隔离：lambda 返回时只释放自己的局部对象。

### 6.5 多返回值

YI 支持函数返回多个值；接收端用**多变量绑定**（不是解构语法，解构已删除）。

```yi
function divmod(a: int, b: int): (int, int) {
    return a / b, a % b
}

function minMax(xs: Vector<int>): (int, int) {
    var lo = xs[0]
    var hi = xs[0]
    for v in xs {
        if v < lo { lo = v }
        if v > hi { hi = v }
    }
    return lo, hi
}

function main() {
    var q, r = divmod(7, 2)            // q = 3, r = 1
    print((string)q + " 余 " + (string)r)

    var lo, hi = minMax([3, 1, 4, 1, 5])   // lo = 1, hi = 5
    print((string)lo + ".." + (string)hi)

    var a: int, b: int = divmod(9, 4)  // 允许显式标注类型
    var _, rest = divmod(9, 4)         // 用 _ 丢弃某个返回值
    print((string)a + " " + (string)rest)
}
```

规则：

- 返回类型写成 `: (T1, T2, ...)`；`return e1, e2` 的个数必须与之一致。
- 接收端 `var a, b = f(...)`：个数必须一致；可以用 `_` 占位丢弃。
- 多返回值**不是一等值**：不能赋给单个变量、不能作为实参传递、不能放进容器。
  需要保留整套结果时，请定义 `struct` 并按值返回。
- 多返回值在实现上走"隐藏返回缓冲"（与按值返回结构体同一机制），不产生堆对象。

---

## 7. 类与对象

### 7.1 声明

```yi
class Point {
    x: int = 0                 // 字段：可省略 var
    var y: int = 0             // 也可写 var / let / const

    init(x: int, y: int) {     // 构造函数
        this.x = x
        this.y = y
    }

    len2(): int {              // 实例方法（可写可选的 function 前缀）
        return this.x * this.x + this.y * this.y
    }

    static origin(): Point {   // 静态方法
        return new Point(0, 0)
    }

    deinit() {                 // 析构：引用计数归零前调用一次
        print("Point 释放")
    }
}

class Point3 extends Point {
    z: int = 0
    override len2(): int {     // 覆写
        return super.len2() + this.z * this.z
    }
}
```

```bnf
class-decl     ::= "class" identifier [ type-params ]
                   [ "extends" type-name { "," type-name } ]
                   [ "implements" type-name { "," type-name } ]
                   "{" { class-member } "}"
struct-decl    ::= "struct" identifier [ type-params ]
                   [ "extends" type-name { "," type-name } ]
                   [ "implements" type-name { "," type-name } ]
                   "{" { class-member } "}"
class-member   ::= { annotation | modifier }
                   ( field | method | init-decl | deinit-decl | getter | setter )
member-name    ::= identifier | keyword          (* 关键字可作成员名 *)
field          ::= [ ( "var" | "let" | "const" ) ] member-name ":" type
                   [ "=" expression ]
method         ::= [ "function" ] member-name [ type-params ]
                   "(" [ parameters ] ")" [ return-type ] block
init-decl      ::= "init" "(" [ parameters ] ")" block
deinit-decl    ::= "deinit" "(" ")" block
getter         ::= "get" member-name "(" ")" [ return-type ] block
setter         ::= "set" member-name "(" [ parameters ] ")" block
modifier       ::= "export" | "public" | "private" | "protected"
                 | "static" | "weak" | "override" | "inline"
annotation     ::= "@" identifier
```

### 7.2 字段与访问控制

- 字段两种写法等价：`x: int = 0` 与 `var x: int = 0`；**成员名可以是关键字**
  （`type: uint32`、`in: int`）。裸字段名后必须跟 `:`，方法名后跟 `(`，据此区分。
- 修饰符可组合，顺序任意：`private static`、`weak`、`override`、`inline`、
  `public`/`protected`/`private`/`export`。

**访问控制（严格生效）**：

| 修饰符 | 可见范围 |
| --- | --- |
| 省略 / `public` | 任何模块可见 |
| `protected` | **包内**可见（同包文件可访问，跨包不可） |
| `private` | **当前文件**内可见（同包其它文件也不可见） |
| `export` | 跨模块可见的顶层声明（模块边界的显式导出） |

- 越界访问报访问控制错误（`S0080`）；`private` 成员只在声明它的文件里可达。
- 包的概念见 11.1：`modules/<包>` 下的所有 `.y` 属于同一个包；
  `y.mod` 工程里每个子目录是一个子模块（子模块之间跨模块访问）。

- `static` **方法**可用（`Point.origin()`）；`static` **字段**可以声明，
  但当前后端不支持读写（报 `B0001`），共享状态请用顶层全局变量。
- `weak` 字段是**非拥有引用**：不参与 ARC 计数，不触发 `deinit`，用于打破循环引用。
- 字段默认值在 `new` 分配之后、`init` 之前写入；未写默认值的字段清零/`nil`。

### 7.3 属性访问器

```yi
class Celsius {
    c: int = 0
    get f(): int { return this.c * 9 / 5 + 32 }
    set f(v: int) { this.c = (v - 32) * 5 / 9 }
}

function main() {
    var t = new Celsius()
    t.f = 212
    print((string)t.f)     // 100
}
```

`get name() : T` / `set name(v: T)` 组合成属性 `name`，读写语法与字段相同。

### 7.4 对象生命周期（ARC）

| 场景 | 行为 |
| --- | --- |
| 局部变量初始化 | 新建值直接接管计数；借用值补 `retain` |
| 覆盖持有者（赋值） | 先 `release` 旧值，再 `retain`/接管新值 |
| 离开作用域 | 对持有者 `release`；`rc == 1` 时先调 `deinit` |
| 传参 | 被调方**借用**，不转移计数 |
| 返回 | 新建值直接交出；借用值补 `retain`；或把本作用域那份"移"给调用方 |
| 容器写入/删除 | 容器作为所有者 `retain` / `release` 元素 |

失败方向是安全的：漏 `release` 只会泄漏，多 `release` 才会踩内存，因此所有
`release` 都只在"确定持有计数"的登记表里做。**没有 `defer`/`using`**：
资源清理就是"局部对象离开作用域 + `deinit`"。

### 7.5 继承与多态

- `class B extends A`：单继承，字段按"父类字段在前"布局；方法按类 id 派发。
- `override` 只做标注；`super.method(...)` 调父类实现，`super(...)` 调父类构造。
- `A a = new B()` 后 `a.method()` 按运行期类型派发（虚调用）。
- 显式父类缺省时隐式继承 `Object`。

---

## 8. 结构体（POD）

`struct` 是 **C 兼容的 POD 值类型**：布局与 C 结构体一致，无对象头、无方法、
不参与 ARC。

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

struct Header {
    type: uint32        // 关键字作字段名（见 1.3）
    size: uint32
}
```

字段**只允许**：

| 类别 | 允许的类型 |
| --- | --- |
| 有符号整数 | `int8` `int16` `int32` `int64` |
| 无符号整数 | `uint8` `uint16` `uint32` `uint64` |
| 浮点 | `float32` `float64` |
| 定长数组 | `T[N]`（`T` 为上表标量，`N` 为正整数字面量） |

不允许：`bool`、`string`、`any`、`Ptr<T>`/`&T`、`int`/`uint`/`byte`
（宽度随目标变化）、类/接口/结构体引用、容器、`T[]`、函数类型、枚举、泛型参数。

`struct` 体内只允许字段声明：不支持字段默认值、访问修饰符、`static`/`weak`、
方法、`init`/`deinit`、`get`/`set`、`extends`/`implements` 与泛型参数；
只能声明在顶层；不支持嵌套 `struct` 字段。

### 8.2 内存布局（与 C 一致）

- 字段按声明顺序放置，每个字段偏移向上对齐到自然对齐（标量 = 字节宽度，
  定长数组 = 元素对齐）。
- 总大小补齐到最大对齐的整数倍（尾部填充）。
- 不支持 `packed`、位域、union；字节序随目标平台。

```yi
struct Packet {              // 64 位目标
    tag: uint8               // 偏移 0
    id: uint32               // 偏移 4（1..3 填充）
    samples: float64[3]      // 偏移 8（24 字节）
    flags: uint8             // 偏移 32
}                            // 总大小 40（33..39 填充）
```

### 8.3 值语义、初始化与堆分配

```yi
var a: Vec3                  // 栈上内联，全 0
a.x = 1.0

var b = Vec3 { x: 1.0, y: 2.0, z: 3.0 }   // 按字段名初始化
var c = Vec3 { z: 4.0 }                   // 未列出的字段清零

var hp: Ptr<Vec3> = new Vec3              // 堆上的裸结构体（无对象头）
hp.x = 1.0
print((string)hp.y)                       // 0.0；hp.f 等价 (*hp).f
```

- 赋值、传参、返回都**整体拷贝**（含内联数组）。
- 没有 `nil`，不能与 `nil` 比较；不参与 ARC，没有 `deinit`。
- `new Struct` 分配裸内存块，用完需自行释放（或用 C 的 `malloc`/`free`）。

### 8.4 指针与 C 互通

- `&value`：指向结构体首字节的 `Ptr<Struct>`；`new Struct`：堆上裸结构体的指针。
- `p.f` 等价 `(*p).f`；`p[i]`、`p ± n` 按 `sizeof(Struct)` 步进。
- C 结构体里的指针成员用同宽度整数保存地址，访问时再 `(Ptr<T>)field`。

```yi
struct Timespec {
    tv_sec: int64
    tv_nsec: int64
}

extern function clock_gettime(clk_id: int32, tp: Ptr<Timespec>): int32

function monotonic(): int64 {
    var ts: Timespec
    if clock_gettime(1, &ts) != 0 { return 0 }
    return ts.tv_sec
}
```

---

## 9. 接口与枚举

### 9.1 接口

```yi
interface Shape {
    area(): float64
}
interface Angle {
    angle(): float64
}

// 接口聚合：裸写接口名 = 并入它的方法集
interface Rect {
    Shape
    Angle
}

class Circle implements Rect {
    r: float64 = 1.0
    area(): float64 { return 3.14 * this.r * this.r }
    angle(): float64 { return 0.0 }
}

function main() {
    var s: Shape = new Circle()
    print((string)s.area())
}
```

```bnf
interface-decl ::= "interface" identifier
                   [ "extends" identifier { "," identifier } ]
                   "{" { interface-item } "}"
interface-item ::= ";" | ","
                 | identifier                          (* 聚合：并入该接口方法集 *)
                 | [ "function" ] member-name "(" [ parameters ] ")"
                   [ return-type ] [ ";" ]
```

- 接口是**结构化匹配**：类实现接口声明的全部方法即可赋值给接口类型；
  `implements` 只是声明性提示。
- 接口值 = 对象指针 + 接口表（`itab`）派发：调用点按接口方法槽间接跳转。
- `interface A extends B, C` 与 `interface A { B  C }` 等价。

### 9.2 枚举

```yi
enum Color: int {
    Red = 1
    Green = 2
    Blue = 4
}

function main() {
    var c = Color.Green
    print((string)c)          // 2
}
```

```bnf
enum-decl      ::= "enum" identifier [ ":" type ] "{" { enum-item } "}"
enum-item      ::= [ "," | ";" ] identifier [ "=" integer-literal ]
```

- 底层类型只做语法接受，枚举值本质是**整数常量**；未写值时取"前一项 + 1"，首项 0。
- 成员通过 `枚举名.成员` 访问；值必须是整数字面量。

---

## 10. 泛型

```yi
class Box<T> {
    value: T
    init(value: T) { this.value = value }
    get(): T { return this.value }
}

function firstOf<T>(xs: Vector<T>): T {
    return xs[0]
}

function gmap<T, U>(xs: Vector<T>, f: function(T): U): Vector<U> {
    var out: Vector<U> = []
    for x in xs { out.push(f(x)) }
    return out
}

function main() {
    var xs: Vector<int> = [1, 2, 3]
    var ys = gmap(xs, (v) => v * 10)   // → Vector<int>
    print((string)ys[0])                                         // 10
}
```

```bnf
type-params    ::= "<" identifier { "," identifier } ">"
named-type     ::= type-name [ "<" type { "," type } > ]
```

语义要点：

- **类型擦除**：泛型函数/方法只编译一份实现，类型参数在运行期不携带类型信息。
- **调用点推导**：自由泛型函数调用时按实参类型推导类型实参（含函数类型参数、
  类实参、指针与定长数组递归），并用结果替换声明返回类型。
- 符号名带实例化类型（如 `_YI_F_gmap$_int$_int`），函数体不复制。
- **不再有 `where` 约束**：类型参数不声明约束，也不会被检查。

---

## 11. 模块、工程与构建

### 11.1 导入、包与可见性

```yi
import "fs"                          // 整包导入：fs.exists(...)
import "net/http"                    // 子包：http.get(...)
import "fs" as f2                    // 模块别名：f2.exists(...)

// 分组导入：按名字引入成员（可重命名），引入后可直接裸用
import "fs" { exists, read_text as readText }
import "net" { TcpListener as Listener, path }

import "lib/util.y"                  // 相对文件导入（只加入编译单元）
```

```bnf
import-decl ::= "import" string-literal
                [ "as" identifier
                | "{" import-item { "," import-item } "}" ]
                [ ";" ]
import-item ::= member-name [ "as" identifier ]
```

三种形态：

| 形态 | 写法 | 成员访问 |
| --- | --- | --- |
| 整包导入 | `import "fs"` | 必须带前缀：`fs.exists(...)` |
| 模块别名 | `import "fs" as f2` | 用别名：`f2.exists(...)` |
| **分组导入** | `import "fs" { exists, read_text as readText }` | 直接裸用：`exists(...)`、`readText(...)` |

- 分组导入把成员引入**当前命名空间**，重命名用 `as`；与本地同名符号冲突时报错。
- 包路径只用于**定位目录**：`"fs"` → `modules/fs/` 下所有 `.y`（不递归子目录）；
  `"net/http"` → `modules/net/http/`。
- 查找顺序：当前工程 `modules/` → 编译器目录 `modules/`。
- 跨模块使用的顶层符号必须 `export`，否则报 `S0060`；整包导入时裸写成员报
  `S0068`/`S0069`。
- `runtime` 自动并入（容器、字符串、打印、内存原语、启动代码），不需要 `import`。
- 命名约定：全局函数 snake_case、成员方法 camelCase；同包多文件共享命名空间，
  用 `前缀_*`（`json_*`、`sha256*`、`zip_*`）区分来源。

**严格子目录模块隔离**：

- `modules/<包>/` 是**基础库**：包名 = 路径首段（`modules/net/http` → 包 `net/http`）。
- `y.mod` 工程**根目录下的每个子目录都是独立子模块**，模块名 = 相对路径（`/` 分隔，
  如 `lib/util`）；根目录自身的 `.y` 属于主模块。
- 同一模块目录内的 `.y` 共享命名空间，可裸名互访；**不同模块之间**必须按 11.1 的
  模块机制引入（`import` + 前缀或分组导入），并且被引用的顶层符号必须 `export`。
- 模块归属只由源文件所在目录决定：无论文件通过 `entry`、`sources`、通配符、
  `deps`/`modules`、伴随文件还是 `import` 展开加入，都归属其目录对应的模块。
- 相对文件导入（`import "sub/util.y"`）只把文件加入编译单元，**不构成跨模块可见性**。
- 分组导入同样支持类型成员：`import "semantic" { SemanticContext, Symbol }` 之后
  可直接裸用 `SemanticContext` 作为类型、`new` 目标或静态成员接收者（`S0088` 已取消）。
- 尚未迁移的旧工程可以在 `y.mod` 里写 `isolate: none` 退回单一命名空间；
  `compiler/y.mod` 已迁移为 `isolate: subdirs`（每个目录是一个子模块）。

### 11.2 工程文件 `y.mod`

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
  - "src/**/*.y"

modules:
  - runtime

clibs:                        # C 静态库 / 导入库 / 目标文件
  - ../lib/libminiutf8.a
  - ../lib/libz.a

ylibs:                        # YI 静态库（.yar：ZIP 归档，内含 MIR 编译产物）
  - ../build/libutil.yar
```

| 键 | 作用 |
| --- | --- |
| `name` / `version` / `description` | 工程名/版本/说明（`--info` 展示） |
| `arch` | 默认架构：`x64`/`x86`/`arm`/`arm7`/`arm9`/`m3`/`m4`/`m0`/`mips`/`mips64`/`loongarch`/`arm64`/`riscv` |
| `platform` | 默认平台：`windows`/`linux`/`darwin`/`none` |
| `entry` | 入口源文件（相对 mod 文件所在目录） |
| `output` | 输出路径（相对 mod 文件所在目录） |
| `sources` | 源文件列表，支持 `*`、`?`、`**` |
| `deps` / `modules` | 依赖目录列表（行为相同） |
| **`isolate`** | 子目录隔离：`subdirs`（默认，每个子目录是子模块）/ `none`（工程内同一命名空间） |
| **`clibs`** | **C 静态库/目标文件**（`.a`、`.o`；x64 COFF），按顺序交给链接器 |
| **`ylibs`** | **YI 静态库**（`.yar`：ZIP 归档，内含 `y2 build --lib` 编译出的 `.mir`） |

- 所有路径相对**所用 mod 文件**所在目录解析。
- `clibs`/`ylibs` 里的库按声明顺序参与链接：`clibs` 提供 C 符号（`extern` 声明由此
  解析），`ylibs` 提供已编译的 YI 模块：`--lib` 把库源码经前端/语义/降级为 MIR 后
  序列化进 ZIP（条目 `<库名>.mir`）；使用方登记后读取 `.mir`，按其中的 `decl` 接口
  合成声明参与语义检查，并把 MIR 函数并入代码生成（不再重新编译库源码）。
  `ylibs` 与同名源码同时出现时以 `.yar` 为准。
- 找不到库文件报 `C0009`；`ylibs` 版本不兼容（MIR 版本或格式非法）报 `C0012`。
- `isolate: none` 只给尚未迁移的旧工程用；`compiler/y.mod` 已使用 `isolate: subdirs`，
  新工程也不应写它。
- 平台后缀过滤同样适用于 `sources`：`_windows.y` / `_linux.y` / `_darwin.y` /
  `_unix.y` / `_none.y` / `_test.y` 只在与目标匹配时参与编译。

### 11.3 命令行

```text
y2 [选项] <入口.y> [更多.y ...]      直接编译
y2 build [选项]                     按 y.mod 编译工程
y2 clean [选项]                     清理工程产物
y2 run <文件.y> [选项] [-- 参数]     编译并立即运行
```

常用选项：`-o`、`--arch`、`--platform`、`--target`、`--list-targets`、`--info`、
`--mod`、`--lib`（产出 YI 静态库 `.yar`）、`--emit=tokens|ast|asm|obj|check`、
`-O0..-O3`、`-Os`/`-Oz`、`--no-opt`、`--no-regalloc`、`--parallel`、
`--leak-check`、`--memleak`、`-v`、`--version`。

### 11.4 构建与自举

```bash
bash build.sh                 # stage-0 → bin/y.exe → bin/y2.exe
bash compiler/build.sh        # 只构建编译器
bin/y2.exe build              # 用 y2 编译 compiler/ 工程（自举）
```

自举链：`by.exe`（C 实现）→ `y.exe`（`old/`）→ `y2.exe`（`compiler/`）。
到达固定点后，用 `y2` 编译 `compiler/` 得到的二进制与上一次产物**字节一致**。

---

## 12. 标准库速查

包都在 `modules/<包>/`；`runtime` 自动并入，其余需 `import`。

| 包 | 内容 |
| --- | --- |
| `runtime` | `Object`/`String`/`Array<T>`/`Vector<T>`/`List<T>`/`Map<K,V>`/`Set<T>`/`Buffer`/`Error`/`Event`、打印、内存原语、启动代码 |
| `core` | 数组/字符串/排序高阶函数（`arr_*`、`str_*`） |
| `strconv` | 数值 ↔ 文本（`itoa`/`atoi`/`parse_float`/`format_float_g`/`bool_text`/`itoa_base`） |
| `fmt` | `sprintf` / `printf` 风格格式化（`%d %s %x %f %e %g %c %%`） |
| `math` | `sqrt`/`sin`/`cos`/`pow`/`atan2` 等 |
| `io` / `fs` | 流与文件系统 |
| `os` | 参数、环境变量、进程、退出、睡眠、标准输出/错误 |
| 其余 | `time` `encoding` `crypto` `compress` `html` `image` `net` `thread` `sync` `unicode` `log` `testing` `bytes` |

### 12.1 `Object`

| 方法 | 说明 |
| --- | --- |
| `typeName(): string` | 类型名 |
| `toString(): string` | 文本形式（默认类名） |
| `equals(o): bool` | 相等判定（默认按引用） |

### 12.2 `String`（`string`）

`length`（属性）`isEmpty` `charCodeAt(i)` `charAt(i)` `substring(start, len)`
`indexOf(sub)` `contains(sub)` `startsWith(p)` `endsWith(p)` `compareTo(o)`
`equals(o)` `concat(o)` `trim()` `toUpperCase()` `toLowerCase()` `replace(a, b)`
`split(sep)` `repeat(n)` `toString()` `cstr()`

静态工厂：`String.alloc(n)`、`String.fromCString(p)`、`String.fromCStringN(p, n)`。

```yi
var s = "Hello, YI"
print((string)s.length)          // 9
print(s.toUpperCase())           // HELLO, YI
print(s.substring(0, 5))         // Hello
print(s.split(", "))             // ["Hello", "YI"]
```

### 12.3 `Vector<T>` / `List<T>`

`Vector<T>`：`length`（属性）`isEmpty` `empty` **`push(x)`** **`pop()`** `get(i)`
`set(i, x)` `insert(i, x)` `remove(i)` `removeValue(x)` `clear()` `first()` `last()`
`clone()` `copy()` `concat(o)` `slice(begin, cnt)` `reverse()` `indexOf(x)`
`contains(x)` `join(sep)` `foreach(f)` `map(f)` `filter(f)` `reduce(init, f)`
`toString()`

`List<T>`：`length()` **`push(x)`** `get(i)` `set(i, x)` `insert(i, x)` `remove(i)`
`clear()` `indexOf(x)` `contains(x)`（没有高阶/切片方法；用 `new List<T>()` 创建）

```yi
var v: Vector<int> = []
v.push(1)
v.push(2)
print((string)v.length)          // 2
print((string)v[0])              // 1（与 v.get(0) 等价）
print(v.join(","))               // "1,2"
```

> 追加统一叫 `push`；上一版的 `add` 已删除。

### 12.4 `Map<K,V>` / `Set<T>`

`Map`：`size()` `isEmpty()` `set(k, v)` `get(k)` `has(k)` `delete(k)` `clear()`
`keys()` `values()` `toString()`；下标 `m[k]` 等价 `get`/`set`。

`Set`：`size()` `isEmpty()` **`push(x)`** `remove(x)` `has(x)` `clear()` `values()`
`toString()`。

```yi
var m: Map<string, int> = {}
m["a"] = 1
print((string)m["a"])

var st: Set<string> = new Set<string>()
st.push("x")
print((string)st.has("x"))
```

### 12.5 `Array<T>`（原生数组 / `T[]`）

字段：`length`、`cap`、`data`、`esz`、`etag`。
方法：`isEmpty` `empty` `get(i)` `set(i, v)` `first()` `last()` `indexOf(v)`
`contains(v)` `clone()` `concat(o)` `slice(begin, cnt)` `join(sep)` `foreach(f)`
`map(f)` `filter(f)` `reduce(init, f)` `text()` `textAt(off, cnt)` `getUint8(i)`
`setUint8(i, v)` `toString()`

### 12.6 `Buffer`

`length()` `isEmpty()` `reserve(n)` `writeUint8/16/32/64(v)`（大端）
`writeUint16LE/32LE/64LE(v)` `writeBytes(p, n)` `writeString(s)` `appendBytes(b)`
`getUint8/16/32/64(i)` `setUint8/16/32/64(i, v)` `clear()` `resize(n)`
`textAt(off, n)` `text()` `toHex()` `bytes()` `toString()`；
静态构造 `Buffer.from(s)`、`Buffer.fromHex(s)`。

### 12.7 `Error` / `Event`

- `Error`：`init(desc: int, text: string)`、`message()`、`capture()`、`stack()`，
  静态工厂 `Error.of(text)`。派生：`RuntimeError`、`RangeError`、`TypeError`、
  `AssertionError`、`IOError`、`OverflowError`。
- `Event`：`set()`、`reset()`、`isSet()`、`wait()`、`waitTimeout(ms)`。

### 12.8 内建全局函数

| 函数 | 说明 |
| --- | --- |
| `print(...)` | 打印实参（空格分隔，不换行），每个实参先转字符串 |
| `println(...)` | 同上，末尾换行 |
| `assert(cond, msg)` | 失败时 stderr 打 `assertion failed: msg` 并 `exit(1)` |
| `panic(msg)` | stderr 打 `panic: msg` 并 `exit(2)` |
| `sizeof(T)` | 类型的字节宽度（编译期常量） |

### 12.9 `compress` 压缩

`import "compress"` 会一并导出 `zip` / `tar` / `gzip` / `zstd` / `xz` 子模块与根目录
的 `deflate` / `rle` / `util`，全部为纯 YI 实现（无外部依赖）。
归档类均用 `push(name, data)` 追加成员、`bytes()` 取归档字节；读取类用
`entries()` / `read(name)` / `has(name)`。

| 模块 | 接口 | 说明 |
| --- | --- | --- |
| `deflate` | `deflate_raw` / `inflate_raw` | 裸 DEFLATE（RFC 1951），动态 Huffman 压缩 |
| | `deflate` / `inflate` / `is_zlib` | zlib 容器（头 `78 01` + 裸流 + Adler-32） |
| `rle` / `util` | `rle_encode` / `rle_decode` / `ratio_text` | 游程编码与压缩比文本 |
| `zip` | `ZipWriter`：`push(name, data)` `bytes()`；`ZipReader(bytes)`：`entries()` `read(name)` `has(name)` | ZIP 归档，优先 deflate(method=8)，不变小时用存储(method=0) |
| | `zip_entries(b)` `zip_read(b, name)` `zip_has(b, name)` | ZIP 兼容函数 |
| `tar` | `TarWriter`：`push(name, data)` `bytes()`；`TarReader(bytes)`：`entries()` `read(name)` `has(name)` | tar（ustar）归档，可由 `tar` 命令解开 |
| | `tar_entries(b)` `tar_read(b, name)` `tar_has(b, name)` | tar 兼容函数 |
| `gzip` | `gzip_encode(data)` `gzip_decode(gz)` `is_gzip(b)` `gzip_size(gz)` | gzip（RFC 1952）：头 + 裸 deflate + CRC32 + 原始长度 |
| | `GzipWriter`：`encode(data)` `push(data)` `bytes()`；`GzipReader(gz)`：`valid()` `decode()` `size()` | gzip 类封装 |
| `zstd` | `zstd_compress(data)` `zstd_decompress(zst)` `is_zstd(b)` | Zstandard（RFC 8878）子集 |
| | `ZstdWriter`：`encode(data)` `push(data)` `bytes()`；`ZstdReader(zst)`：`valid()` `decode()` | zstd 类封装 |
| `xz` | `xz_compress(data)` `xz_decompress(xz)` `is_xz(b)` | XZ 容器 + LZMA2 子集（CRC32 校验） |
| | `XzWriter`：`encode(data)` `push(data)` `bytes()`；`XzReader(xz)`：`valid()` `decode()` | xz 类封装 |

```yi
import "compress"
import "bytes"

var zw = new compress.ZipWriter()
zw.push("a.txt", bytes.from_string("hello"))
var zb = zw.bytes()
print(bytes.to_string(compress.zip_read(zb, "a.txt")))   // hello

var gz = compress.gzip_encode(bytes.from_string("hi"))
print(compress.is_gzip(gz))                    // true

var xz = compress.xz_compress(bytes.from_string("data"))
var zr = new compress.XzReader(xz)
print(zr.valid())                              // true
```

实现边界：

- `zstd` 压缩端使用单段帧头、每块最多 128 KiB（全同字节用 RLE 块，其余用
  3 字节哈希链 LZ77 + Raw 字面量 + 预定义 FSE 序列），压缩不赢时退回 Raw 块；
  解压端支持 Raw/RLE/Compressed/Treeless 字面量段（单流与 4 流）、Huffman
  直接与 FSE 压缩权重、序列 FSE 模式 0–3、重复偏移与跨块历史；**不支持外部
  字典、不校验 xxHash64 校验和、不支持多帧拼接**，未强制执行 window size。
- `xz` 编码端为单 Block、单 LZMA2 过滤器、每 64 KiB 一个 chunk（可压缩用
  LZMA 范围编码，否则未压缩 chunk），容器使用 CRC32 校验；解码端支持 LZMA2
  未压缩/LZMA chunk、单过滤器 LZMA2 与 CRC32，跳过其它校验类型。
- 生成的 zip/tar/gz/zst/xz 字节流均可被系统 `unzip`/`tar`/`gzip`/`xz` 及
  Node `zlib` 解开。

---

## 13. C 语言互操作

### 13.1 支持范围

| 能力 | 状态 |
| --- | --- |
| `extern function` 声明与调用 | 支持 |
| 标量 `int8..64`/`uint8..64`/`float32`/`float64` | 支持 |
| C 兼容 `struct`（布局、**按值或指针**传参/返回） | 支持 |
| 定长数组 `T[N]`（直接声明与 struct 字段） | 支持（内联、无对象头） |
| 链接 C 静态库/目标文件（`y.mod` 的 `clibs`） | 支持（x64 COFF 目标文件/归档，按需拉起成员） |
| YI 静态库（`y.mod` 的 `ylibs`） | 支持（`.yar` 为 ZIP，内含 MIR 编译产物；使用方读取 MIR 参与代码生成） |
| 把 YI 函数导出给 C 调用 | **不在支持范围**（不生成 C ABI 包装） |
| C 回调/函数指针、可变参数、C++ | 不支持 |

### 13.2 声明与符号名

```yi
extern function c_strlen(s: Ptr<byte>): uint64      // 实际 C 符号 strlen
extern function memset(dst: Ptr<byte>, v: int32, n: uint64): Ptr<byte>
extern "C" function c_getenv(name: Ptr<byte>): Ptr<byte>
```

- `extern function` 只有签名、没有函数体（末尾 `;` 可省略）。
- **声明名就是 C 符号名**，区分大小写；以 `c_` 开头时链接名去掉前缀
  （`c_strlen` → `strlen`、`c_free` → `free`），用于避开同名的 YI 函数。
- 签名请写**显式宽度类型**（`int32`/`uint64`/`float64`…），不要用 `int`/`uint`
  （宽度随目标变化，除非确实对应 C 的 `long`/指针字长）。
- 不支持 `extern var`、C 可变参数；不要在签名里用 `string`/类/容器（会按对象指针
  原样传入，不做转换；C 字符串用 `Ptr<byte>` + `cstr()`）。

### 13.3 调用约定

- **Windows x64**：前 4 个**参数位置**各占一个寄存器槽，浮点走 `XMM0`–`XMM3`，
  整数/指针/小结构体走 `RCX`/`RDX`/`R8`/`R9`；第 5 个起入栈，调用方预留 32 字节
  影子空间。
- **Linux（SysV x64）**：前 6 个整数/指针参数走 `RDI`/`RSI`/`RDX`/`RCX`/`R8`/`R9`，
  前 8 个浮点参数走 `XMM0`–`XMM7`（各自计数），超出部分入栈。
- 返回值：整数/指针在 `RAX`，浮点在 `XMM0`；小结构体按 ABI 放寄存器，
  大结构体由调用方提供隐藏返回地址。
- YI 自身普通函数（非 `extern`）的传参/返回由编译器实现决定。

### 13.4 C 类型映射

| C 类型 | YI 写法 |
| --- | --- |
| `int8_t` / `signed char` | `int8` |
| `uint8_t` / `unsigned char` | `uint8` |
| `int16_t` / `short` | `int16` |
| `uint16_t` / `unsigned short` | `uint16` |
| `int32_t` / `int` | `int32` |
| `uint32_t` / `unsigned int` | `uint32` |
| `int64_t` / `long long` | `int64` |
| `uint64_t` / `unsigned long long` | `uint64` |
| `size_t` / `intptr_t` / `uintptr_t` | `uint` / `int`（机器字长） |
| `float` | `float32` |
| `double` | `float64` |
| `void*` / `T*` / `const T*` | `Ptr<byte>` / `Ptr<T>` |
| `char*`（C 字符串） | `Ptr<byte>`（YI `string` 不是 `char*`） |
| `struct Foo` | `struct Foo`（字段仅标量与定长数组） |
| `T field[N]` | `field: T[N]` |
| `T arg[]`（形参） | `Ptr<T>` |
| `bool` / `_Bool` | `extern` 签名用 `uint8` 或 `int32`（按 0/非 0） |
| `long double`、函数指针、`va_list` | 不支持 |

### 13.5 结构体参数/返回值：值或指针

`extern` 声明里，结构体既可按**值**传/返，也可用 `Ptr<Struct>` 传地址，
两种都支持，按目标 C ABI 处理：

```yi
struct Packet {
    tag: uint8
    values: uint32[4]
    flags: uint8
}

// 按值返回 + 按指针传参
extern function lib_make_packet(): Packet
extern function lib_send(fd: int32, p: Ptr<Packet>, n: uint64): int32

// 按值传参 + 按值返回
extern function lib_roundtrip(p: Packet): Packet

function main() {
    var pkt = lib_make_packet()                  // 按值返回，整体拷进 YI 结构体
    print((string)pkt.values[2])

    var local = Packet { tag: 1, values: [10, 20, 30, 40], flags: 1 }
    lib_send(1, &local, (uint64)sizeof(Packet))  // 传地址（最常用）
    var echoed = lib_roundtrip(local)            // 按值传参、按值返回
    print((string)echoed.tag)
}
```

规则：

- **按值**：形参/返回类型直接写结构体名；布局必须与 C 完全一致（字段顺序、宽度、
  数组长度）。
- **按指针**：写成 `Ptr<Struct>`，YI 侧用 `&local`（栈上值）或 `new Struct`（堆上）
  取地址；C 侧声明为 `T*` / `const T*`。
- 字段比较与拷贝按布局进行；含位域/`#pragma pack`/union 的 C 结构体不支持直接映射。
- C 结构体的指针成员用同宽度整数保存地址，用时再 `(Ptr<T>)field`。

---

## 14. 诊断、优化与工具链

### 14.1 诊断码前缀

| 前缀 | 阶段 | 示例 |
| --- | --- | --- |
| `L` | 词法 | `L0001` 非法字符、`L0002` 未结束字符串、`L0003` 未结束注释 |
| `P` | 语法 | `P0002` 期望类型名、`P0003` 数组长度非字面量、`P0021` 顶层不允许该声明 |
| `S` | 语义 | `S0020` 未定义标识符、`S0034` 不支持的转换、`S0060` 未导出、`S0068` 缺模块前缀、`S0080` 访问控制违规 |
| `B` | 后端/MIR | `B0001` MIR 暂不支持该构造 |
| `C` | 驱动/工程 | `C0004` 缺少 `main`、`C0007` 找不到工程文件、`C0009` 依赖/库缺失 |

诊断格式：`路径:行:列: error[码]: 消息`。

### 14.2 优化与代码生成

- 默认 `-O1`；`-O2` 起做单表达式函数内联；`-O0`/`--no-opt` 关闭优化。
- 寄存器分配：线性扫描，只用**被调者保存寄存器**（`RBX`/`RSI`/`RDI`/`R12`–`R15`），
  跨调用无需落栈；存在循环回边时区间保守延伸到函数末尾。`--no-regalloc` 强制走栈槽。
- 传参与返回值使用 `RCX`/`RDX`/`R8`/`R9`/`RAX` 与 `XMM0..3`，与分配池不冲突。
- 死代码消除、常量折叠、`--parallel` 函数级并行代码生成。
- 运行期内存统一由运行时分配器给出；引用计数归零即销毁对象，没有暂停式 GC。

### 14.3 中间产物与自检

- `--emit=tokens|ast|asm|obj|check` 分别停在词法/语法/汇编/目标文件/语义检查。
- `-v` 打印各阶段信息与 MIR 文本（`func 名字` … `end`）。
- `--leak-check` 打印分配统计；`--memleak` 跟踪存活块并在退出时输出泄漏报告。
- `bash examples/run_all.sh` 跑全量示例回归（编译 + 运行 + 与 `expect/` 比对）。

---

## 15. 完整示例

```yi
// 斐波那契前 n 项之和；演示多返回值、闭包、容器、结构体、枚举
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

function divmod(a: int, b: int): (int, int) {
    return a / b, a % b
}

class Counter {
    n: int = 0
    tick() { this.n += 1 }
    value(): int { return this.n }
}

struct Pair {
    a: int32
    b: int32
}

enum Mode: int {
    Idle = 0
    Run = 1
}

function main() {
    var c = new Counter()
    var i = 0
    while i < 5 { c.tick(); i += 1 }

    var nums: Vector<int> = []
    var j = 0
    while j < 10 { nums.push(j * j); j += 1 }

    var squares = nums.map((v) => v * 2)

    var p = Pair { a: 1, b: 2 }
    var table: Map<string, int> = {"only": 1}
    var set: Set<string> = new Set<string>()
    set.push("x")

    var q, r = divmod(17, 5)

    print("counter =", (string)c.value())
    print("fibSum(10) =", (string)fibSum(10))
    print("nums =", nums)
    print("squares[3] =", (string)squares[3])
    print("pair =", (string)(p.a + p.b))
    print("map =", (string)table["only"], "set has x =", (string)set.has("x"))
    print("mode =", (string)Mode.Run)
    print("divmod =", (string)q, "余", (string)r)
}
```

---

## 附录 A：完整 BNF

EBNF 约定：`::=` 定义、`|` 选择、`[ x ]` 可省略、`{ x }` 重复 0 次以上、
`( x )` 分组、`"x"` 终结符、`? x ?` 自然语言说明。

```bnf
(* ---------- 程序与声明 ---------- *)

program         ::= { ";" | top-declaration }

top-declaration ::= { annotation | modifier } declaration-head

declaration-head ::= import-decl | function-decl | extern-decl
                   | class-decl | struct-decl | interface-decl
                   | enum-decl | alias-decl | global-var-decl | test-decl

modifier        ::= "export" | "public" | "private" | "protected"
                  | "static" | "weak" | "override" | "inline" | "async"
annotation      ::= "@" identifier

import-decl     ::= "import" string-literal
                    [ "as" identifier
                    | "{" import-item { "," import-item } "}" ] [ ";" ]
import-item     ::= member-name [ "as" identifier ]

function-decl   ::= "function" identifier [ type-params ]
                    "(" [ parameters ] ")" [ return-type ] block
extern-decl     ::= "extern" [ string-literal ] "function" identifier
                    [ type-params ] "(" [ parameters ] ) [ return-type ] [ ";" ]

return-type     ::= ":" ( type | "(" type { "," type } ")" )

class-decl      ::= "class" identifier [ type-params ] [ extends ] [ implements ]
                    "{" { class-member } "}"
struct-decl     ::= "struct" identifier [ type-params ] [ extends ] [ implements ]
                    "{" { class-member } "}"
extends         ::= "extends" type-name { "," type-name }
implements      ::= "implements" type-name { "," type-name }

interface-decl  ::= "interface" identifier
                    [ "extends" identifier { "," identifier } ]
                    "{" { interface-item } "}"
interface-item  ::= ";" | ","
                  | identifier
                  | [ "function" ] member-name "(" [ parameters ] ")"
                    [ return-type ] [ ";" ]

enum-decl       ::= "enum" identifier [ ":" type ]
                    "{" { [ "," | ";" ] identifier [ "=" integer-literal ] } "}"

alias-decl      ::= "alias" identifier [ "=" ] type [ ";" ]
global-var-decl ::= ( "var" | "let" | "const" ) single-var { "," single-var }
                    [ "=" expression ] [ ";" ]
test-decl       ::= "test" string-literal block

class-member    ::= { annotation | modifier } member-head
member-head     ::= field-decl | method-decl | init-decl | deinit-decl
                  | getter-decl | setter-decl | ";"
member-name     ::= identifier | keyword          (* 关键字可作成员名 *)
field-decl      ::= [ ( "var" | "let" | "const" ) ] member-name ":" type
                    [ "=" expression ]
method-decl     ::= [ "function" ] member-name [ type-params ]
                    "(" [ parameters ] ")" [ return-type ] block
init-decl       ::= "init" "(" [ parameters ] ")" block
deinit-decl     ::= "deinit" "(" ")" block
getter-decl     ::= "get" member-name "(" ")" [ return-type ] block
setter-decl     ::= "set" member-name "(" [ parameters ] ")" block

parameters      ::= parameter { "," parameter }
parameter       ::= [ "..." ] identifier [ ":" type ] [ "=" expression ]
type-params     ::= "<" identifier { "," identifier } ">"

(* ---------- 类型 ---------- *)

type            ::= function-type | pointer-type | named-type { array-suffix }
function-type   ::= "function" "(" [ type { "," type } ] ")" [ return-type ]
pointer-type    ::= "&" type | "Ptr" "<" type ">"
named-type      ::= type-name [ "<" type { "," type } ">" ]
type-name       ::= identifier { "." identifier }
array-suffix    ::= "[" [ integer-literal ] "]"

(* ---------- 语句 ---------- *)

block           ::= "{" { statement } "}"
statement       ::= ";" | block | var-decl | weak-var-decl
                  | if-stmt | while-stmt | for-stmt | switch-stmt
                  | return-stmt | break-stmt | continue-stmt
                  | throw-stmt | try-stmt | expression-stmt

var-decl        ::= ( "var" | "let" | "const" ) single-var { "," single-var }
                    [ "=" expression ]
single-var      ::= identifier [ ":" type ]
weak-var-decl   ::= "weak" var-decl

if-stmt         ::= "if" expression block [ "else" ( if-stmt | block ) ]
while-stmt      ::= "while" expression block

for-stmt        ::= "for" identifier "in" expression block
                  | "for" identifier "," identifier "in" expression block
                  | "for" ( "var" | "let" | "const" ) identifier "in"
                        expression block
                  | "for" [ var-decl | expression ] ";" [ expression ] ";"
                        [ expression ] block

switch-stmt     ::= "switch" expression "{" { switch-item } "}"
switch-item     ::= case-clause | default-clause | ";"
case-clause     ::= "case" expression { "," expression } ":" { statement }
default-clause  ::= "default" [ ":" ] { statement }

return-stmt     ::= "return" [ expression { "," expression } ]
break-stmt      ::= "break"
continue-stmt   ::= "continue"
throw-stmt      ::= "throw" expression

try-stmt        ::= "try" block { catch-clause } [ "finally" block ]
catch-clause    ::= "catch" [ "(" identifier [ ":" type ] ")" ] block
expression-stmt ::= expression

(* ---------- 表达式 ---------- *)

expression      ::= ternary [ assign-op expression ]
assign-op       ::= "=" | "+=" | "-=" | "*=" | "/=" | "%="
                  | "&=" | "|=" | "^="

ternary         ::= binary [ ".." binary | "..=" binary ]
                  | binary "?" expression ":" expression

binary          ::= unary { binary-operator unary }
binary-operator ::= "||" | "&&" | "|" | "^" | "&"
                  | "==" | "!=" | "is" type | "as" type
                  | "<" | "<=" | ">" | ">=" | "<<" | ">>"
                  | "+" | "-" | "*" | "/" | "%"

unary           ::= ( "-" | "!" | "~" | "+" ) unary
                  | "&" unary | "*" unary
                  | ( "++" | "--" ) unary | postfix

postfix         ::= primary { "." member-name
                           | "(" [ arguments ] ")"
                           | "[" expression "]"
                           | "++" | "--" }

primary         ::= integer-literal | float-literal | string-literal
                  | char-literal | "true" | "false" | "nil"
                  | "this" | "super"
                  | "new" type [ "(" [ arguments ] ")" ]
                  | "sizeof" "(" type ")"
                  | lambda
                  | "(" type ")" unary
                  | "(" expression ")"
                  | array-literal | map-literal | struct-literal | identifier

arguments       ::= argument { "," argument }
argument        ::= [ member-name ":" ] expression

lambda            ::= "(" [ lambda-parameter { "," lambda-parameter } ] ")"
                      "=>" ( expression | block )
lambda-parameter  ::= identifier

array-literal   ::= "[" [ expression { "," expression } ] "]"
map-literal     ::= "{" [ entry { "," entry } ] "}"
entry           ::= expression ":" expression
struct-literal  ::= identifier "{" field-init { "," field-init } "}"
field-init      ::= member-name ":" expression
```

---

## 附录 B：速查表

### B.1 关键字（46）

```
var let const function return alias extern
if else switch case default for while break continue in
class extends interface this super new
public private protected static override weak
struct enum async inline await
try catch finally throw import export is as test
true false nil
```

已删除：`void`、`defer`、`using`、`unsafe`、`where`。

### B.2 上下文关键字

`implements`、`get`、`set`、`init`、`deinit`、`sizeof`
（关键字还可以作成员名，见 1.3）

### B.3 运算符

| 类别 | 符号 |
| --- | --- |
| 算术 | `+` `-` `*` `/` `%` |
| 位运算 | `&` `\|` `^` `~` `<<` `>>` |
| 比较 | `==` `!=` `<` `<=` `>` `>=` |
| 逻辑 | `&&` `\|\|` `!` |
| 类型 | `is` `as` `(T)x` `sizeof(T)` |
| 其它 | `? :` |
| 自增自减 | `++` `--`（前缀与后缀） |
| 赋值 | `=` `+=` `-=` `*=` `/=` `%=` `&=` `\|=` `^=` |
| 指针 | `&x` `*p` `p[i]` `p.f` `p ± n` |

### B.4 类型宽度

| 宽度 | 类型 |
| --- | --- |
| 1 | `bool` `byte` `int8` `uint8` |
| 2 | `int16` `uint16` |
| 4 | `int32` `uint32` `float32` |
| 8 | `int64` `uint64` `float64` |
| 目标字长 | `int` `uint` `string` `nil` `any` `Ptr<T>` |

已删除：`void`、`isize`、`size_t`、`float`、`double`。

### B.5 对象头与装箱

| 偏移 | 含义 |
| --- | --- |
| `0` | 类 id（FNV-1a 32 位） |
| `8` | 引用计数 |
| `16` / `24` | 内建 kind（Flags / Kind） |
| `32` / `40` / `48` | 长度 / 容量 / 数据指针 |
| `56` / `64` | `Aux`（容器 `ESz`）/ `Aux2`（容器 `ETag`） |
| 之后 | 类字段 |

装箱值（16 字节）：`[0]` tag、`[8]` 载荷；tag：`0` nil、`1` bool、`2` int、
`3` uint、`4` float、`5` ref。
kind：`1` String、`2` Vector/List、`3` Map、`4` Set、`5` Buffer、`7` File、
`8` Error、`9` Event、`10` Array。

### B.6 访问控制

| 修饰符 | 可见范围 |
| --- | --- |
| 省略 / `public` | 任何模块 |
| `protected` | 包内 |
| `private` | 当前文件 |

---

## 附录 C：与当前实现的差异

本规范是 **bootstrap 编译器（v0.5 规划线）** 的语言定义。当前仓库
`bin/y2.exe` 的落地情况如下：

### C.1 已落地

- 词法/语法/语义检查、五架构机器码后端、PE/ELF 链接、自举固定点。
- 类/继承/虚调用/接口派发/属性访问器/`init`/`deinit`/`weak`/ARC。
- **闭包**：lambda 捕获外层局部变量、函数类型与间接调用。
- `struct` POD（C 布局、字面量、`new Struct`、`Ptr<Struct>` 字段与下标、
  按值传参/返回）；定长数组 `T[N]` 真内联（无对象头、值语义拷贝）。
- 泛型（类型擦除 + 调用点实参推导 + 符号名实例化）。
- 异常（`throw`/`try`/`catch`/`finally`，返回式栈展开）。
- 容器与标准库；`extern function`；结构体按值/按指针传给 C。

### C.2 新规范条目在 y2 的落地方式

| 条目 | 实现 |
| --- | --- |
| `int`/`uint` 机器字长 | `TypeTable` 按目标字长注册（`wordSize`）：x64/arm64/riscv 为 8 字节，x86/arm/arm7/arm9/m3/m4/m0/mips 为 4 字节 |
| `nil` 为机器字长 | `nil` 类型宽度取 `wordSize` |
| 关键字作成员名 | 类体字段/方法/属性名与成员访问、结构体字面量字段名都接受关键字 |
| 删除 `void` | 关键字表移除；`parseTypeName` 只接受标识符，`: void` 报 `S0015` |
| 删除 `float` / `double` / `isize` / `size_t` | 类型表中已无这些名字，写错报 `S0015`；浮点统一 `float32`/`float64` |
| `Vector`/`List`/`Set` 的 `add` → `push` | 容器与示例全部改名；`Vector.add` 仅保留给第一代编译器内部生成的调用 |
| 删除 `defer` / `using` / `unsafe` | 关键字表移除，语句解析分支删除；资源释放改由 ARC + `deinit` |
| 删除解构 | `var (` 起手报 `P0029`，提示改写 `var a, b = f()` |
| 多返回值 `: (T1, T2)` | `return a, b` + `var a, b = f()`；调用方提供隐藏返回缓冲（每槽 8 字节），被调方逐值写入，引用值在 `return` 时转移计数。限制：返回值不能是 POD 结构体/定长数组（报 `S0087`） |
| 分组导入 `import "pkg" { a, b as c }` | 类型成员在签名解析前登记，函数与全局变量在签名解析后按别名登记到该文件的文件作用域；函数、全局、class/struct/interface/enum 均可用；跨包成员必须 `export` |
| 删除 `where` | 关键字表移除，`where` 约束不再解析 |
| 严格访问控制 | 默认 `public`；`protected` 限同包；`private` 限当前文件；越界报 `S0080`（成员访问、静态成员、跨包导入都会检查） |
| 字符串跨行 + 相邻自动拼接 | 词法层：字面换行不进入字符串值，相邻字符串字面量（中间只允许空白/注释）拼成一个 token |
| `y.mod` 的 `clibs` | 真实链接：程序先产出 COFF 目标文件，再由 `CoffLinker` 与 C 目标文件/归档一起按 AMD64 规则应用重定位（REL32/ADDR64/ADDR32/ADDR32NB/SECREL/SECTION）并写 PE；归档成员"按需拉起"，系统 DLL 导入生成跳转桩 |
| `y.mod` 的 `ylibs` | `y2 build --lib` 把工程源码编译成 MIR（完整字段文本序列化）并打成 ZIP（`.yar`，条目 `<库名>.mir`）；使用方读取 ZIP 内的 `.mir`：接口 `decl` 合成空体函数声明参与语义检查，MIR 函数并入优化/代码生成，不再编译库源码 |
| 严格子目录模块隔离 | `isolate: subdirs`（默认）：工程每个子目录是独立子模块，跨子模块必须先用 `import` 引入（整包/别名/分组），取消隐式模块访问与跨包短名类回退，跨模块使用未 `export` 的顶层符号报 `S0060`；`modules/` 下的基础库仍按首段取包名；compiler 自身已迁移为每层一个子模块 |
| 不导出 YI 函数给 C | 一致（y2 只有 PE 导出表符号，无 C ABI 包装） |

### C.3 尚未在 y2 落地

| 条目 | 说明 |
| --- | --- |
| `clibs` 的目标范围 | 只支持 x64/windows 的 COFF 目标文件与归档（`.o`/`.a`）；MSVC 导入库（`.lib` 里的 `xxx.dll` 成员）与 32 位目标报 `C0009` |
| `ylibs` 的导出范围 | `.yar` 是目标无关的 MIR（ZIP 压缩）编译产物包；当前导出非 `private` 顶层函数及其依赖闭包，类/结构体定义、全局变量与模块级 `init` 暂不随库导出 |

### C.4 其它限制（两个版本一致）

| 项 | 现状 |
| --- | --- |
| `async` / `await` | 语法保留，**计划 0.5 版本实现**，当前使用报 `P0020`/`P0004` |
| 反射（`@meta`、`modules/reflect`、JSON/YAML 反射编解码） | 已整体移除；`examples/apps/61_meta_reflect.y` 不参与回归 |
| `for-in` 遍历字符串 | 不支持（请用 `charCodeAt`） |
| 具名函数作为函数值传递 | 不支持（请用 lambda） |
| `static` 字段读写 | 后端不支持（`B0001`）；`static` 方法可用 |
| `(UserClass)x` 强转 | 不支持（用 `as`） |
| `x is int` 等数值类型判定 | 恒为 `false` |
| `switch` 穿透 | 不支持（每分支自动结束） |
| C 回调/函数指针、可变参数、C++ | 不支持 |

---

## 附录 D　目标矩阵与汇编覆盖

### D.1 目标矩阵（`y2 --list-targets`）

| 架构 | 三元组 | 指令集 / 模式 | 调用约定 | 产物 |
| --- | --- | --- | --- | --- |
| `x64` | `x86_64-<os>-gnu` | x86-64 | SysV / Win64 | PE32+ / ELF64（可执行 + 目标文件） |
| `x86` | `i386-<os>-gnu` | IA-32 | cdecl | COFF 目标文件 |
| `arm` | `armv7-<os>-gnu` | ARMv7-A（A32） | AAPCS32 | ELF32（可执行 + 目标文件） |
| `arm7` | `armv4t-<os>-gnu` | ARMv4T（A32） | AAPCS32 | ELF32（可执行 + 目标文件） |
| `arm9` | `armv5te-<os>-gnu` | ARMv5TE（A32） | AAPCS32 | ELF32（可执行 + 目标文件） |
| `m3` | `thumbv7m-none-gnu` | ARMv7-M（Thumb-2） | AAPCS32 | ELF32（可执行 + 目标文件） |
| `m4` | `thumbv7em-none-gnu` | ARMv7E-M（Thumb-2） | AAPCS32 | ELF32（可执行 + 目标文件） |
| `m0` | `thumbv6m-none-gnu` | ARMv6-M（Thumb-1） | AAPCS32 | ELF32（可执行 + 目标文件） |
| `arm64` | `aarch64-<os>-gnu` | AArch64 | AAPCS64 | ELF64（可执行 + 目标文件） |
| `mips` | `mipsel-<os>-gnu` | MIPS32 r2（o32） | o32 | ELF32（可执行 + 目标文件） |
| `mips64` | `mips64el-<os>-gnu` | MIPS64 r2（n64） | n64 | ELF64（可执行 + 目标文件） |
| `loongarch` | `loongarch64-<os>-gnu` | LoongArch64（LA64） | LP64 | ELF64（可执行 + 目标文件） |
| `riscv` | `riscv64-<os>-gnu` | RV64IM + A | LP64 | ELF64（可执行 + 目标文件） |

各 ARM 变体的差异：
| 能力 | `arm`（v7-A） | `arm7`（v4T） | `arm9`（v5TE） | `m3`（v7-M） | `m4`（v7E-M） | `m0`（v6-M） |
| --- | --- | --- | --- | --- | --- | --- |
| 指令状态 | A32 | A32 | A32 | Thumb-2 | Thumb-2 | Thumb-1（全 16 位） |
| `movw`/`movt` | 有 | **无**（改走文字池 `ldr rd,[pc,#off]`） | **无**（同左） | 有 | 有 | **无**（文字池 `ldr rd,[pc,#imm8*4]`） |
| 硬件除法 | `sdiv` | **无**（内联软件除法助手） | **无**（同左） | `sdiv` | `sdiv` | **无**（内联软件除法） |
| 条件执行 | 指令条件码 | 指令条件码 | 指令条件码 | IT 块（编码器自动生成） | IT 块（同左） | **无**（改写成 `b<inv>` 短跳转） |
| 帧指针 | r11 | r11 | r11 | r11 | r11 | r7（Thumb-1 够不着 r11，槽位按 `[sp+偏移]` 访问） |
| 分支范围 | ±32MB | ±32MB | ±32MB | ±16MB | ±16MB | 条件 ±256 / 无条件 ±2KB（超范围报错） |
| 函数符号 | 偶数地址 | 偶数地址 | 偶数地址 | **st_value LSB=1** | **st_value LSB=1** | **st_value LSB=1** |
| 重定位 | CALL / MOVW / MOVT | CALL / ABS32 | CALL / ABS32 | THM_CALL / THM_MOVW / THM_MOVT | 同左 | THM_CALL / ABS32 |

`arm7`/`arm9`/`m0` 的两处回退是内建实现，不依赖外部运行时：
文字池在函数末尾统一铺开（`ldr` 的立即数在落盘前回填），
32 位有符号除法用一段内联助手（逐位长除法 + 符号修正），
因此 `--emit=obj` 与直接产出静态可执行文件都不产生未定义符号。

### D.2 手写汇编（`.s` → 目标文件）

汇编器按 `--arch` 自动选择语法与目标文件格式，与编译器共用同一套编码路径：

| 架构 | 语法 | 覆盖范围 | 输出的目标文件 |
| --- | --- | --- | --- |
| `x64` / `x86` | Intel（`asm_assembler.y`） | 传送/算术/逻辑/移位/乘除、`movzx`/`movsx`/`movsxd`、`adc`/`sbb`、`inc`/`dec`、`rol`/`ror`/`rcl`/`rcr`/`shl`/`shr`/`sar`、`bt` 族、`bswap`、`xchg`、`cmovcc`、`setcc`、`push`/`pop`/`call`/`jmp`/`jcc` | COFF（x64 Linux 下为 ELF64） |
| `x64` / `x86` | Intel SIMD（`asm_x86_simd.y`） | MMX（`padd`/`psub`/`pmul`/`pack`/`punpck`/`psll` 族/`pshufw`/`emms`）、SSE（`movaps`/`movups`/`movss`/`movsd`/算术/比较/`shufps`/`movmskps`）、SSE2（`movdqa`/`movdqu`/`movd`/`movq`/整数 `p*` 指令/`pshufd`/`pslldq`）、SSE3（`addsub`/`hadd`/`hsub`/`movddup`）、SSSE3（`pshufb`/`phadd`/`pabs`/`palignr`/`pmulhrsw`）、SSE4.1（`ptest`/`pmulld`/`pminsb` 族/`pmovsx`/`pmovzx`/`round`/`blend`/`pblendw`/`pinsr`/`pextr`/`dpps`/`pclmulqdq`）、SSE4.2（`pcmpestr*`/`pcmpistr*`/`crc32`）、AVX（上述指令的 `v` 形式，VEX 两/三字节前缀、`xmm`/`ymm` 随寄存器宽度定 `VEX.L`、`vzeroupper`/`vperm2f128`/`vpermilps`/`vbroadcastss`/`vinsertf128`/`vextractf128`/`vptest`）、FMA3（`vfmadd`/`vfmsub`/`vfnmadd`/`vfnmsub` 的 132/213/231 与 `vfmaddsub`/`vfmsubadd`） | COFF（x64 Linux 下为 ELF64） |
| `arm` / `arm7` / `arm9` | ARM（`asm_arm.y`） | 数据处理 16 条（条件码 + S + 三种操作数）、`movw`/`movt`、乘法族（`mul`/`mla`/`umull`/`umlal`/`smull`/`smlal`）、`ldr`/`str`/`ldrb`/`strb` 全部寻址方式、`ldrh`/`strh`/`ldrsb`/`ldrsh`/`ldrd`/`strd`、`ldm`/`stm`（ia/ib/da/db + 栈别名）、`push`/`pop`、`swp`/`swpb`、`mrs`/`msr`、`bx`/`blx`、`clz`、`qadd` 族、`smul<x><y>`/`smla<x><y>`、`sdiv`/`udiv`、`adr`、`b`/`bl`（条件）、`swi`/`svc`、`bkpt`、`ldr rd,=expr`（文字池） | ELF32（EM_ARM） |
| `m3` / `m4` | Thumb-2（`asm_thumb.y`） | 数据处理 16 条（条件码自动套 IT）、16 位短形式（`movs`/`adds`/`subs`/`cmp`/`and`/`eor`/`orr`/`tst`/`mul`/`mvn`/`neg`/`push`/`pop`/`rev` 族/`sxtb` 族/`cbz`/`cbnz`/`it`）、32 位形式（`movw`/`movt`/`adc`/`sbc`/移位/`ldm`/`stm`/`ldrd`/`strd`/`mla`/`sdiv`/`udiv`/`clz`）、`ldr`/`str` 家族、`b`/`b.cond`/`bl`/`bx`/`blx`、`svc`/`bkpt` | ELF32（EM_ARM，Thumb 符号） |
| `m0` | Thumb-1（`asm_thumb1.y`） | 只接受 16 位编码：`movs`/`mov`/`adds`/`add`/`subs`/`sub`（含 `sp` 形式）、`cmp`、`and`/`orr`/`eor`/`bic`/`mvn`/`tst`、`adc`/`sbc`/`neg`/`rsb`/`mul`、`lsl`/`lsr`/`asr`（立即数与寄存器）、`ldr`/`str`/`ldrb`/`strb`/`ldrh`/`strh`/`ldrsb`/`ldrsh`（立即数偏移、寄存器偏移、`sp` 相对）、`push`/`pop`、`b`/`b.cond`/`bl`/`bx`/`svc`/`nop`；出现 32 位专有指令（`movw`/`it`/`sdiv` 等）直接报错 | ELF32（EM_ARM，Thumb 符号） |
| `arm64` | AArch64（`asm_arm64.y`） | `mov`/`movz`/`movn`/`movk`/`adr`、`add`/`sub`/`adds`/`subs`（立即数/移位寄存器/扩展）、`and`/`orr`/`eor`/`bic`/`orn`/`eon`/`ands`（位掩码立即数）、`adc`/`sbc`、`mul`/`madd`/`msub`/`mneg`/长乘/`udiv`/`sdiv`、`lsl`/`lsr`/`asr`/`ror`（立即数与寄存器）、位域族、`csel` 族、`clz`/`rbit`/`rev` 族、`cmp`/`cmn`/`tst`、`ldr`/`str` 家族（无符号/有符号/前索引/后索引/寄存器偏移）、`ldp`/`stp`、`b`/`bl`/`b.cond`/`cbz`/`cbnz`/`tbz`/`tbnz`/`br`/`blr`/`ret`、`svc`/`brk`/`hlt`/`nop` | ELF64（EM_AARCH64） |
| `riscv` | GNU as（`asm_riscv.y`） | RV32/64 I（算术、逻辑、移位、比较、分支、跳转、访存、`lui`/`auipc`）、M 扩展（乘除取余及 `*w`）、A 扩展（`lr`/`sc`/`amo*`）、系统指令（`ecall`/`ebreak`/`fence`/CSR）、伪指令（`li`/`la`/`mv`/`not`/`neg`/`seqz` 族/`beqz` 族/`j`/`jr`/`ret`/`call`/`tail`/`nop`） | ELF64（EM_RISCV） |
| `mips` / `mips64` | MIPS（`asm_mips.y`） | 算术 `addu/daddu/subu/dsubu/and/or/xor/nor/slt/sltu`、立即数 `addiu/daddiu/addi/andi/ori/xori/slti/sltiu/lui`、移位立即数与寄存器形式、乘除 `mult/multu/div/divu/mfhi/mflo`、访存 `lb/lbu/lh/lhu/lw/lwu/ld/sb/sh/sw/sd`、分支 `beq/bne/beqz/bnez/blez/bgtz/bltz/bgez/b`、跳转 `j/jal/jr/jalr`、`syscall/break`、伪指令 `li/la/move/not/neg/mul/div/rem/ret`（延迟槽自动补 `nop`） | ELF32（mips）/ ELF64（mips64），EM_MIPS |
| `loongarch` | LoongArch（`asm_loongarch.y`） | 算术 `add.d/sub.d/and/or/xor/nor/slt/sltu/mul.d/div.d/mod.d`、立即数 `addi.d/slti/sltui/andi/ori/xori/lu12i.w/lu32i.d/lu52i.d`、移位 `slli.d/srli.d/srai.d/slli.w/srli.w/srai.w` 与寄存器形式、访存 `ld.b/ld.h/ld.w/ld.d/ld.bu/ld.hu/ld.wu/st.*`、分支 `beq/bne/blt/bge/bltu/bgeu/beqz/bnez/b`、跳转 `bl/jirl`、`syscall/break/nop`、伪指令 `li.d/la/la.local/move/not/neg/ret` | ELF64（EM_LOONGARCH） |

汇编入口与 C 工具链里的 `as` 对应：

```bash
y2 app.s --arch=arm7 --emit=obj -o app.o     # 输出 ELF32（EM_ARM）
y2 app.s --arch=m3   --emit=obj -o app.o     # Thumb-2，符号带 Thumb 位
y2 app.s --arch=m4   --emit=obj -o app.o     # Thumb-2，符号带 Thumb 位
y2 app.s --arch=m0   --emit=obj -o app.o     # Thumb-1（只接受 16 位指令）
y2 app.s --arch=arm64 --emit=obj -o app.o    # ELF64（EM_AARCH64）
y2 app.s --arch=mips   --emit=obj -o app.o   # ELF32（EM_MIPS，o32）
y2 app.s --arch=mips64 --emit=obj -o app.o   # ELF64（EM_MIPS，n64）
y2 app.s --arch=loongarch --emit=obj -o app.o  # ELF64（EM_LOONGARCH）
y2 app.s --arch=riscv --emit=obj -o app.o    # ELF64（EM_RISCV）
```

x64/x86 的 SIMD 覆盖到 MMX / SSE / SSE2 / SSE3 / SSSE3 / SSE4.1 / SSE4.2 /
AVX / FMA3 的常用指令（见上表），AVX 的 256 位整数指令属于 AVX2，
编码按通用的 VEX 形式发出；ARM 目标的 VFP/NEON、RISC-V 的 F/D 扩展、
MIPS 的 MSA、LoongArch 的 LSX/LASX 仍不在汇编覆盖范围内，
出现在源码里会报 `A0001`（未知指令）。

### D.3 后端源码组织

`compiler/backend/` 按架构分目录，公共设施留在根下（`compiler/` 下不再有 `src/`，`main.y` 直接与 `y.mod` 同级；每个目录是一个子模块，通过 `export` + `import` 互相引用）：

| 目录 | 内容 |
| --- | --- |
| `backend/` | `byte_emitter.y`（字节发射与重定位）、`mir_codegen.y`（后端接口与工厂）、`register_allocator.y` |
| `backend/x86/` | `x64_encoder.y`、`x86_encoder.y`、`x64_codegen.y`、`x86_codegen.y`、`coff32_writer.y`、`import_table.y`、`asm_assembler.y`、`asm_x86_simd.y` |
| `backend/arm/` | `arm_encoder.y`（A32）、`thumb2_encoder.y`、`thumb1_encoder.y`、`arm_codegen.y`、`asm_arm.y`、`asm_thumb.y`、`asm_thumb1.y`、`arm64_encoder.y`、`arm64_codegen.y`、`asm_arm64.y` |
| `backend/riscv/` | `riscv_encoder.y`、`riscv_codegen.y`、`asm_riscv.y` |
| `backend/mips/` | `mips_encoder.y`（mips32/mips64 共用）、`mips_codegen.y`、`asm_mips.y` |
| `backend/loongarch/` | `la64_encoder.y`、`la64_codegen.y`、`asm_loongarch.y` |

每个架构目录内固定三件套：`*_encoder.y`（指令编码）、`*_codegen.y`
（MIR → 机器码 + ELF 写出）、`asm_*.y`（手写汇编 → 目标文件）。
`compiler/y.mod` 的 `sources` 段按同样的分组登记，新增架构时两边一起加。
