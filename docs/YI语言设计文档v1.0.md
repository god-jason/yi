# YI 语言设计文档

**版本：1.0**\
**语言名称：YI Language**\
**设计方向：AI Native / IoT / Robot / Automation**\
**源文件后缀：`.y`**\
**目标文件后缀：`.yo`**\
**发行库后缀：`.yar`**\
**实现语言：C（初代）、YI（自举后）**\
**执行架构：AOT 原生编译，仅生成二进制文件**

------------------------------------------------------------------------

# 1. 项目定位

YI Language 是一门面向 AI、IoT、机器人和自动化控制场景设计的轻量级编程语言，以 YIR 作为中间表示，编译为原生二进制后运行，不提供解释执行。

设计目标：

1. 语法简洁，便于 AI 理解、生成和修改代码。
2. 以 YIR 作为唯一中间表示，所有目标后端都从同一份 YIR 出发。
3. 只产原生代码：编译结果为 ELF / PE / Mach-O 可执行文件或目标文件。
4. 运行效率接近 C，无解释器开销，可在 MCU 与实时场景使用。
5. 支持静态类型、动态类型（`any`）、泛型和面向对象。
6. 支持异步任务、事件驱动和设备控制。
7. 支持与 C 语言双向互操作，可直接链接 C 静态库与 ASM 目标文件。
8. 一套源码可编译到多 CPU、多系统。
9. 运行时库、标准库与外设能力模块化，避免将 AI 能力耦合进语言核心。

执行方式：

| 模式 | 入口 | 过程 | 适用场景 |
| --- | --- | --- | --- |
| AOT 原生 | 生成的 ELF / PE | YIR → LIR → 机器码 → 链接 | 全部场景：开发调试、发行、MCU、实时控制 |

目标平台（CPU × 系统）：

| CPU | Windows | Linux | macOS | NOOS |
| --- | --- | --- | --- | --- |
| arm (ARMv7) | 不支持 | 支持 | 不支持 | 支持 |
| arm64 (AArch64) | 支持 | 支持 | 支持 | 支持 |
| x86 (i686) | 支持 | 支持 | 已停止支持 | 支持 |
| x64 | 支持 | 支持 | 支持 | 支持 |
| riscv (RV32 / RV64) | 不支持 | 支持 | 不支持 | 支持 |

产物格式：

| 系统 | 可执行文件 | 目标文件 / 发行库 |
| --- | --- | --- |
| Windows | PE（`.exe`） | COFF（`.yo`）、`.yar` |
| Linux | ELF | ELF（`.yo`）、`.yar` |
| macOS | Mach-O | Mach-O（`.yo`）、`.yar` |
| NOOS | ELF 或裸二进制，由链接脚本决定 | ELF（`.yo`）、`.yar` |

核心方向：为 AI 生成和理解代码优化语法，为 MCU 与 IoT 优化代码体积与内存占用，为所有场景提供原生编译能力。

## 1.1 实现路径

YI 语言使用 C 实现初代编译器，再用 YI 自举：

| 阶段 | 实现语言 | 目标 |
| --- | --- | --- |
| 第一步 | C | 实现完整工具链：前端、YIR、优化、原生后端、运行时与标准库 |
| 第二步 | YI | 用 YI 重写前端与编译器，实现自举编译（YI 编译 YI） |
| 第三步 | YI | 用 YI 重写运行时核心与后端，C 版本退役 |

约束：

1. 第一阶段以 C 为唯一实现语言，产物是标准可执行文件，不依赖其他高层语言工具链。
2. 第二阶段起编译器源码迁移到 YI，C 版编译器保留为引导编译器（bootstrap compiler）。
3. 第二阶段完成后，YI 编译器必须能编译自身，且产物与 C 版逐项一致，用 25.7 的一致性测试校验。
4. 第三阶段由 YI 重写运行时核心与代码生成后端，使编译器自身完全自举。
5. 自举过程中允许保留 C 实现的平台底层（系统调用、内存分配、线程），但语言语义实现必须在 YI 中可替换。
6. 每一步都必须保持 YIR 语义与运行时 ABI 不变，否则自举产物无法与既有目标文件互操作。

# 2. 总体架构

采用统一前端、统一 IR、单执行后端（原生代码）的架构。

``` text
        YI Source (.y)   C 静态库 (.a/.lib)   ASM 目标文件 (.o/.obj)
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        |   Lexer   |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        |  Parser   |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        |    AST    |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        | Semantic  |             |                     |
        | TypeCheck |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        |    HIR    |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        | YIR (SSA) |<-- 优化 ---+                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        |    LIR    |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        +-----------+             |                     |
        | arm/arm64 |             |                     |
        | x86/x64   |             |                     |
        | riscv     |             |                     |
        +-----------+             |                     |
              |                   |                     |
              v                   |                     |
        目标文件 .yo --------------+                     |
              |                                         |
              v                                         |
      Linker (ld/lld/link)                              |
              |                                         |
              v                                         |
      ELF / PE 可执行文件                                |
              |                                         |
              +-----------------------------------------+
                     |
                     v
           运行时库 (对象模型 / ARC / Task / Event / Stdlib)
```

编译路径固定为 `源码 → HIR → YIR → LIR → 机器码 → 目标文件 → 链接`，只有一条路径，不存在解释执行分支。

## 2.1 设计原则

1. 统一语言语义，所有目标后端不得产生行为差异。
2. 语言核心保持小型化，网络、设备、AI 等功能通过标准库或第三方静态库提供。
3. MCU 与 NOOS 端优先考虑代码体积、静态内存和可裁剪能力。
4. PC 端可以使用完整的 ARC、异常、并发与调试能力。
5. C 互操作优先使用明确的 ABI、所有权和生命周期约定。
6. 产物必须是标准目标文件与标准可执行文件，能被系统链接器、调试器、性能工具识别。
7. 语法优先保持一致性，避免为单个场景引入过多特殊语法。
8. 不提供解释器与 JIT：所有代码在编译期为具体目标生成机器码。
9. 中间表示只有一份：YIR 是唯一中间表示，禁止再维护第二套中间格式。

## 2.2 运行时库

运行时以静态库形式与用户代码一起链接，随可执行文件发行：

- 对象模型与类型描述符。
- 字符串、Vector、Map、List、Set、Buffer。
- 固定长度数组。
- Struct 与 Ptr。
- Function、Callback、Lambda、闭包。
- Class、Interface、Object、Enum。
- 属性访问器。
- ARC 引用计数与内存分配器。
- Task、Event Loop、并发同步。
- Error 与异常。
- 启动桩与模块初始化。
- Native 符号绑定。

## 2.3 后端一致性

不同 CPU、不同系统、不同后端实现必须共享：

- 类型规则与运算符语义。
- 类型转换与溢出规则。
- 对象布局与生命周期规则。
- Struct 布局与 ABI 规则。
- 异常处理与 ARC 引用计数规则。
- 指针访问规则。
- Task 调度语义。
- C ABI 与运行时 ABI。
- 标准库接口。

不同目标之间可以存在性能与 ABI 差异，但语言语义不得不同。

# 3. 文件、模块与包

## 3.1 文件后缀

| 类型 | 后缀 | 说明 |
| --- | --- | --- |
| 源文件 | `.y` | YI Language 源代码 |
| 目标文件 | `.yo` | 编译产物，实际格式为 ELF / COFF / Mach-O |
| 发行库 | `.yar` | YI 目标文件归档，可交给链接器或作为发行单元 |

`.yo` 是标准目标文件，扩展名仅用于区分来源，可以直接被 C 程序、系统链接器和其他语言链接。
`.yar` 是发行库，用于分发可复用的 YI 模块与目标文件。
不提供应用包格式：发行单位就是可执行文件或 `.yar` 发行库。
不提供中间表示分发格式与字节码格式。

## 3.2 模块导入

``` javascript
import device from "device"
import math from "math"

import { Motor, Servo } from "device"
import { Motor as StepperMotor } from "device"
```

支持：

- 默认导入。
- 命名导入。
- 别名导入。
- 相对路径导入。
- 标准库导入。
- 外部 C 静态库符号导入。
- 编译期依赖检查。

## 3.3 模块导出

``` javascript
export class Motor {
}

export function start(): void {
}

export const MAX_SPEED: int = 3000
```

未导出的符号默认模块私有。

## 3.4 模块初始化与卸载

模块可提供约定的初始化与清理入口：

``` javascript
export function init(): void {
    print("module init")
}

export function dispose(): void {
}
```

规则：

1. 每个模块只初始化一次。
2. 依赖模块优先初始化。
3. 禁止循环初始化依赖（编译期报错）。
4. 初始化失败时打印错误并终止程序，退出码非 0。
5. 程序退出时按依赖逆序执行清理。
6. 初始化函数不得有参数和返回值。
7. `init` / `dispose` 由编译器生成注册表，在 `main` 前后调用。

## 3.5 包管理

`package.json` 描述模块、构建方式与链接依赖：

``` json
{
    "name": "robot-control",
    "version": "1.0.0",
    "language": "YI",
    "entry": "main.y",
    "sources": ["src/*.y"],
    "build": {
        "default": "x86_64-linux-gnu",
        "targets": ["x86_64-linux-gnu", "thumbv7em-noos-eabihf"]
    },
    "link": {
        "static": ["libmotor.a", "libcrypto.lib"],
        "objects": ["startup.o"],
        "libdirs": ["vendor/lib"],
        "ldflags": ["-T", "link.ld"]
    }
}
```

1. `build.default` 为默认目标三元组，编译产出一个可执行文件。
2. `build.targets` 列出需要额外生成的目标，每个目标产出一个可执行文件。
3. `link` 声明需要链接的 C 静态库、ASM 目标文件与链接参数，链接期解析符号。
4. 包依赖同时支持 YI 源码模块与 C 静态库。
5. 发行单位是可执行文件或 `.yar` 发行库，不提供额外打包格式。

# 4. 关键字

建议关键字集合：

``` text
var let const

function return alias
extern

if else switch case default
for while break continue in

class extends
interface
this super new

public private protected
static override weak

struct enum

async await run

try catch finally throw
defer using

import export

is as

unsafe

test
```

说明：

- 变量声明支持 `var` 与 `let`，两者完全等价，仅书写风格不同。
- `function` 用于顶层函数声明；Class 与 Interface 的成员声明不写 `function`。
- `alias` 用于类型别名和命名 Callback 类型。
- `extern` 用于声明外部 C 函数与全局变量，以及外部库符号。
- `interface` 用于接口契约、接口组合和泛型约束。
- `is` 用于类型判断。
- `as` 用于受检查的引用类型转换。
- `unsafe` 用于显式标记不安全内存操作。
- `defer`、`using` 用于确定性资源释放。
- `switch` 支持整数、Enum 与 `string` 类型的分支。
- `test` 为测试运行器保留字，不属于运行时核心语法。
- `get`、`set` 是属性访问器声明语法，不是独立控制语句关键字。
- `weak` 修饰引用类型的弱引用字段，避免循环引用。
- `init`、`deinit`、`dispose` 是 Class 约定的特殊成员名，不作为关键字。

不提供：`trait`、`impl`、`implements`、`abstract`、`typeof`、`instanceof`。

# 5. 词法基础

## 5.1 注释

支持三种注释：

``` javascript
// 单行注释

/*
 * 多行注释
 */

/// 文档注释，用于生成 API 文档
function start(): void {
}
```

文档注释支持函数、Class、Interface、Struct、Enum 和模块。

## 5.2 标识符与命名

支持英文字母、数字和下划线，数字不能作为首字符。

| 对象 | 命名规范 | 示例 |
| --- | --- | --- |
| 变量 | snake_case | `motor_speed` |
| 函数 | snake_case | `motor_start()` |
| Class / Interface / Struct / Enum | PascalCase | `MotorController` |
| 常量 | UPPER_SNAKE_CASE | `MAX_SPEED` |

## 5.3 字符串

``` javascript
var name = "robot"
var text = 'hello world'

var message = "hello\nworld"
var path = "D:\\WORK\\iot-os"
```

规则：

- UTF-8 编码，字符串不可变。
- 支持转义字符、拼接、比较、切片。
- 字符串以字节偏移作为底层索引单位，同时提供 Unicode 字符遍历接口，避免把字节长度误当作字符数量。
- 不使用模板字符串，格式化统一通过拼接与 `(string)` 转换完成。

``` javascript
var text = "Device: " + name + ", Speed: " + (string)speed
```

字符串接口见 22.2。

## 5.4 变量声明

变量声明支持 `var` 与 `let`，两者语义完全等价，仅书写风格不同：

``` javascript
var speed = 1000
let name = "robot"

var count: int32 = 0
let enabled: bool = false
```

1. `var` 与 `let` 都声明可变变量，同一作用域内不允许重复声明同名变量。
2. 两者不产生任何类型、内存或生命周期差异。
3. 常量使用 `const`，初始化后不可重新赋值。
4. 变量可以只声明不初始化，此时按类型零初始化；`let` 与 `var` 规则一致。

``` javascript
var total: int      // 0
let flag: bool      // false
```

## 5.5 自动语句结束

支持换行结束语句，也允许使用分号。

``` javascript
var speed = 1000

if speed > 500 {
    print("high speed")
}
```

词法分析需要正确处理换行与表达式续行，避免将多行表达式错误拆分。

# 6. 基础类型

## 6.1 内置类型

| 类型 | 说明 |
| --- | --- |
| `nil` | 空值 |
| `bool` | 布尔类型 |
| `int` | 有符号整数，宽度等于目标平台字长（32 或 64 位） |
| `uint` | 无符号整数，宽度等于目标平台字长（32 或 64 位） |
| `float` | 默认 64 位浮点数 |
| `string` | 字符串 |
| `bytes` | 不可变字节序列 |
| `any` | 动态类型 |
| `void` | 无返回值 |

固定宽度数值类型：

``` text
int8   int16   int32   int64
uint8  uint16  uint32  uint64
float32  float64
```

规则：

1. `int`、`uint` 是**平台字长类型**：在 32 位目标上是 32 位，在 64 位目标上是 64 位，宽度与指针一致，等价于 C 的 `intptr_t` / `uintptr_t`。
2. `float` 固定为 64 位，`float32` / `float64` 与其他平台无关。
3. 跨平台二进制协议、文件格式、硬件寄存器必须使用固定宽度类型，禁止使用 `int` / `uint`。
4. Struct 字段只允许固定宽度类型，因此不允许 `int` / `uint` / `float`（见 16.3）。
5. 整数字面量默认类型为 `int`；超出 `int` 范围时必须显式标注为 `int64` / `uint64`，否则编译报错。
6. 需要与目标字长严格一致时使用 `int` / `uint`，例如 C 的 `size_t`、`ptrdiff_t`、指针差值。

与 C 的 `size_t`、`ptrdiff_t` 对接直接使用 `uint`、`int`，宽度天然一致，规则见 26.4。

## 6.2 any 与 Object

- `any`：可保存任意运行时值，包括数值、字符串、数组、Map、Struct、Ptr、Class 实例和 Callback。
- `Object`：所有 Class 实例的根类，只表示 Class 对象体系。
- `Ptr<T>`：非托管指针。

三者不可混用：`any` 可以存放 `Object` 实例，但 `Object` 不能存放整数、Struct 或 Ptr。

## 6.3 类型推导

``` javascript
var a = 100        // int
var b = 3.14       // float
var c = "hello"    // string
var d = true       // bool

var list = [1, 2, 3]        // Vector<int>
var users = {"tom": 18}     // Map<string, int>
```

空集合无法推导元素类型，必须显式标注：

``` javascript
var values: Vector<int> = []
var users: Map<string, int> = {}
```

支持上下文推导与显式声明：

``` javascript
var speed: float = 1000.0
var x: int32 = 100
var y: float32 = 3.14
```

## 6.4 类型兼容规则

| 类型关系 | 规则 |
| --- | --- |
| 相同类型 | 允许 |
| int32 → int64 | 允许 |
| int64 → int32 | 显式转换 |
| uint32 → int32 | 显式转换 |
| int → int32 | 32 位目标同宽允许，64 位目标窄化显式 |
| int32 → int | 32 位目标同宽允许，64 位目标宽化允许 |
| int → float | 允许数值转换 |
| float → int | 显式转换，向零截断 |
| 整数缩窄 | 显式转换，默认检查溢出 |
| Class → 父类 | 隐式向上转换 |
| 父类 → 子类 | 使用 `as` |
| Class → Interface | 隐式接口转换 |
| Interface → Class | 使用 `as` |
| T → any | 允许 |
| any → T | 运行时检查 |

`int` / `uint` 与固定宽度整数之间的转换按实际宽度判定：同宽或宽化允许隐式转换，窄化必须显式转换并检查溢出。
| Struct → Struct | 同布局类型按值复制 |
| 数值溢出 | 默认检查并抛异常，提供显式 Wrap 操作 |

数值转换的溢出、截断与浮点精度损失必须由语言规定，不依赖 C 编译器的未定义行为。

## 6.5 nil 规则

1. `nil` 只能赋给引用类型：Class、Interface、Object、Callback、Ptr、Vector、Map、List、Set、Buffer、Task。
2. 基础数值、Bool、Struct、Enum 不允许赋值为 `nil`。
3. 引用类型默认可以为 `nil`，访问前应判空。
4. `?.` 与 `??` 用于空值安全访问和默认值。
5. 不提供可选类型 `T?` 语法。

``` javascript
var motor: Motor = nil

if motor != nil {
    motor.start()
}

var title = motor?.name ?? "unknown"
```

# 7. 运算符与表达式

## 7.1 运算符清单

| 类别 | 运算符 |
| --- | --- |
| 算术 | `+ - * / %` |
| 自增自减 | `++ --` |
| 比较 | `== != > < >= <=` |
| 逻辑 | `&& \|\| !` |
| 位运算 | `& \| ^ ~ << >>` |
| 赋值 | `= += -= *= /= %=` |
| 位赋值 | `&= \|= ^= <<= >>=` |
| 空值处理 | `??` |
| 可选访问 | `?.` `?.[]` `?.()` |
| 条件 | `?:` |
| 区间 | `..` `..=` |
| 类型判断 | `is` |
| 类型转换 | `as` |
| 指针 | `& * ->` |

`&` 根据语法上下文区分按位与和取地址。词法与语法分析必须明确一元与二元运算符的优先级。

## 7.2 优先级与结合性

| 优先级 | 运算符 |
| --- | --- |
| 最高 | `()` `[]` `.` `->` `?.` |
|  | `!` `~` `*`（解引用） `&`（取地址） 一元 `+ -` `++ --` |
|  | `as` `is` |
|  | `* / %` |
|  | `+ -` |
|  | `<< >>` |
|  | `< <= > >=` |
|  | `== !=` |
|  | `&` |
|  | `^` |
|  | `\|` |
|  | `&&` |
|  | `\|\|` |
|  | `??` |
|  | `?:` |
| 最低 | `=` `+=` `-=` `*=` 等赋值运算 |

赋值运算符右结合，其余二元运算符左结合。

`&&`、`||`、`??` 必须短路求值：

``` javascript
if user != nil && user.active {
    print("active")
}
```

## 7.3 位运算

``` javascript
var flags: uint32 = 0

flags |= 0x01
flags |= 0x04

if (flags & 0x01) != 0 {
    print("enabled")
}

var value = flags >> 1
```

位运算仅允许整数类型参与。必须明确：

- 移位结果的类型。
- 移位量的合法范围（默认 0 ~ 位宽-1，越界抛异常）。
- 有符号右移为算术右移，无符号右移为逻辑右移。
- 整数溢出默认检查，`Wrap` 语义需显式调用。

## 7.4 自增自减

``` javascript
var i = 0

i++
i--

++i
--i

var a = i++     // 返回自增前的值
var b = ++i     // 返回自增后的值
```

仅允许作用于数值类型的可写变量、Struct 字段和固定数组元素。

## 7.5 三元表达式

``` javascript
var result = condition ? 100 : 200
```

三元表达式仅用于简单条件表达式，不替代完整的 `if`。

## 7.6 Range 区间表达式

``` javascript
for i in 0..10 {
    print(i)      // 0 ~ 9，左闭右开
}

for i in 0..=10 {
    print(i)      // 0 ~ 10，左右闭区间
}
```

规则：

- `a..b` 左闭右开，`a..=b` 双闭。
- 仅支持整数区间，支持负值。
- 不允许隐式产生无限区间。
- Range 可作为 `for in` 的迭代源，不是一等值类型。

# 8. 流程控制

## 8.1 if / else

``` javascript
if condition {
    doSomething()
} else if other {
    doOther()
} else {
    doFallback()
}
```

条件表达式必须是 `bool`，不使用隐式真值转换。

## 8.2 switch

``` javascript
switch value {
    case 1:
        print("one")
        break

    case 2, 3:
        print("two or three")
        break

    default:
        print("other")
}
```

`switch` 支持整数、Enum 与 `string` 类型：

``` javascript
switch command {
    case "start", "run":
        motor.start()
        break

    case "stop":
        motor.stop()
        break

    case "reset":
        motor.reset()
        break

    default:
        print("unknown command")
}
```

规则：

- `case` 支持多值。
- 默认不贯穿，需显式 `break`。
- `switch` 是语句，不是表达式；需要返回值时使用 `if`/`else` 或多个返回点。
- 分支表达式的类型必须与 `switch` 值类型一致。
- `string` 比较按内容逐字节比较，大小写敏感。
- 每个 `case` 常量必须是编译期常量，不允许变量或函数调用。
- 编译器应把字符串 `switch` 编译为哈希跳转或顺序比较，并保证不产生重复 `case`。

## 8.3 for

``` javascript
for var i = 0; i < 10; i++ {
    print(i)
}
```

## 8.4 while

``` javascript
while condition {
    doSomething()
}
```

## 8.5 foreach

``` javascript
var values: Vector<int> = [1, 2, 3]

for value in values {
    print(value)
}

for key, value in users {
    print(key, value)
}

for i in 0..100 {
    print(i)
}
```

统一迭代协议：

``` javascript
interface Iterator<T> {
    next(): T
    hasNext(): bool
}
```

Vector、Map、List、Set、Buffer、string 均按迭代协议提供遍历能力。

## 8.6 break / continue

``` javascript
for value in values {
    if value < 0 {
        continue
    }

    if value > 100 {
        break
    }
}
```

# 9. 函数与 Callback

## 9.1 普通函数

``` javascript
function add(a: int, b: int): int {
    return a + b
}

var result = add(10, 20)
```

函数支持：参数与返回类型声明、默认参数、命名参数、可变参数、重载、递归、Lambda、闭包、作为参数和返回值。

## 9.2 默认参数

``` javascript
function connect(host: string, port: int = 1883, timeout: int = 5000): bool {
    return true
}

connect("127.0.0.1")
connect("127.0.0.1", 8883)
```

1. 默认值放在参数列表右侧。
2. 默认值必须是编译期常量。
3. 调用时按位置或名称省略。

## 9.3 命名参数

``` javascript
function move(x: float, y: float, speed: int = 100): void {
}

move(x = 10, y = 20, speed = 500)
```

1. 位置参数必须出现在命名参数之前。
2. 命名参数必须与声明名称一致。
3. 同名参数不得重复传值。

## 9.4 可变参数

``` javascript
function sum(...values: Vector<int>): int {
    var result = 0

    for value in values {
        result += value
    }

    return result
}

var total = sum(1, 2, 3, 4)
```

1. 可变参数只能有一个，且必须在参数列表末尾。
2. 函数内部表现为只读 `Vector<T>` 视图；调用点由编译器收集实参。
3. MCU 上应避免每次调用产生堆分配，可优先使用栈上数组。
4. 可变参数仅用于 YI 内部函数；`extern` 声明不支持 C 变参函数，需要时由 C 包装函数转发。
5. 可变参数函数不能被 `export` 导出为 C ABI 函数。

## 9.5 函数重载

``` javascript
function print(value: int): void {
}

function print(value: string): void {
}

function print(value: float): void {
}
```

1. 重载解析依据参数数量、参数类型和命名参数。
2. 不允许仅按返回类型重载。
3. 不允许仅按可否为空重载。
4. 继承链中的同名方法默认要求 `override`，不允许意外覆盖。

## 9.6 alias 类型别名

``` javascript
alias DeviceId uint32
alias ByteArray uint8[256]
alias DeviceMap Map<string, int>
alias callback function(int): void
```

类型别名不创建新的运行时类型，仅提供可读名称。

## 9.7 Callback 类型

``` javascript
alias callback function(int): void

function onTimeout(value: int): void {
    print(value)
}

var cb: callback = onTimeout
cb(100)
```

多参数与返回值：

``` javascript
alias DataCallback function(int, string): void
alias CompareCallback function(int, int): int
```

Callback 语义：

1. Callback 是函数引用，不等同于数据指针。
2. Runtime 保存函数入口及必要的闭包上下文。
3. 参数与返回值必须符合声明的函数签名。
4. 宿主接口可将 Callback 映射为 C 函数指针加 `userdata`。
5. MCU 可提供不捕获闭包的轻量 Callback 模式。

## 9.8 Lambda

完整形式与目标 Callback 类型一致：

``` javascript
var cb: callback = function(value: int): void {
    print(value)
}
```

简写形式：

``` javascript
var add = (a: int, b: int): int => a + b

var printValue = (value: int): void => {
    print(value)
}
```

## 9.9 闭包

``` javascript
function counter(): callback {
    var count = 0

    return function(value: int): void {
        count += value
        print(count)
    }
}
```

1. 默认按引用捕获外部变量。
2. 支持显式按值捕获。
3. 捕获上下文独立于栈帧生命周期，捕获的引用计入 ARC 引用计数。
4. 闭包捕获 `self` 默认为强引用；对象持有该闭包时会形成循环引用，必须使用 `weak` 捕获打断。
5. 无捕获 Lambda 可以转换为 Native C 函数指针。
6. MCU 最小模式可关闭 `weak` 支持，此时闭包环境与外部引用必须通过固定内存池或显式释放接口管理。

## 9.10 调用约定

1. 调用参数数量与类型必须与声明一致，可变参数与默认参数在编译期展开。
2. 递归深度受运行时栈限制，编译器可提供最大栈深度分析。
3. 默认调用约定为 YI 内部约定，由编译器与运行时统一实现。
4. 与 C 交互的函数使用 C ABI，规则见 26 章。
5. 可变参数函数（`...values`）编译为固定参数数组视图，不做 C 变参展开。

## 9.11 extern 外部函数声明

`extern` 声明在当前编译单元之外定义的函数或全局变量：

``` javascript
extern function floor(v: float64): float64
extern function memset(dst: Ptr<uint8>, value: int32, size: uint): Ptr<uint8>

extern var errno: int32
extern var stdout: Ptr<void>
```

规则：

1. `extern function` 只声明签名，不生成函数体。
2. `extern function` 的参数与返回类型必须使用 C 兼容类型，规则见 26.4。
3. `extern var` 声明外部全局变量，直接访问符号地址。
4. `extern` 声明默认使用 C ABI，不支持 C++ 名称修饰符号。
5. 符号名默认与声明名一致；需要映射到不同符号名时，在签名末尾使用 `as "符号名"`：

``` javascript
extern function get_pid(): int32 as "getpid"
extern var last_error: int32 as "errno"
```

6. 外部符号由链接器解析，找不到符号时报链接错误。
7. 第一版不允许 `extern` 变参函数（如 `printf`），需要时通过 C 包装函数转发。
8. `extern` 符号只在链接期解析，不提供运行期动态查找。

## 9.12 export 与 C ABI 导出

`export function` 除了供其他 YI 模块导入，同时可以被 C 调用：

``` javascript
export function motor_start(speed: int32): int32 {
    return 0
}
```

编译后直接生成 C 符号：

``` c
extern int32_t motor_start(int32_t speed);
```

规则：

1. 导出的函数名与 C 符号名一致，不做名称修饰。
2. 参数与返回值必须使用 C 兼容类型；`string`、`Vector`、Class 等托管类型不允许出现在导出签名中。
3. 允许的类型：基础数值、`bool`、Enum、Struct、`Ptr<T>`、`Ptr<void>`、Callback。
4. 导出函数不得让异常跨越 C 边界；未捕获异常终止进程。
5. 导出函数中的 ARC 对象必须在本函数内释放完毕，不得把引用计数归零延迟到 C 侧。
6. `export var`、`export const` 导出为全局符号，C 侧可直接读写。
7. 需要在模块间导出托管类型 API 时，把函数定义为导出 Class 的静态方法或实例方法；`export function` 专用于 C 兼容的扁平函数。
8. `export class`、`export interface`、`export enum`、`export struct` 只导出语言级类型，不产生 C 符号。

详见 26.6。

## 9.13 内置函数

内置函数由编译器与运行时直接提供，无需 `import`，不需要声明即可调用：

``` javascript
print("motor", 1000, true)
assert(speed > 0, "invalid motor speed")
panic("unreachable")
```

| 函数 | 签名 | 说明 |
| --- | --- | --- |
| `print` | `print(...values: any): void` | 输出到标准输出，参数以空格分隔，末尾换行 |
| `assert` | `assert(cond: bool, message: string = ""): void` | 断言，失败抛 `AssertionError` |
| `panic` | `panic(message: string): void` | 立即终止程序，不可恢复，不可被捕获 |
| `sizeof` | `sizeof(T): uint` | 编译期求值，返回类型字节大小 |
| `offsetof` | `offsetof(T, field): uint` | 编译期求值，返回字段字节偏移 |

规则：

1. 内置函数不属于任何模块，不进入导出表，不能取地址，不能赋值给 Callback。
2. 不允许在同一作用域声明与内置函数同名的函数或变量。
3. `print` 支持基础类型、`string`、Enum、Struct、Class（调用 `toString()`）与集合的调试格式输出。
4. `assert` 在开发版默认开启，Release 版可通过编译选项关闭；数组越界、空指针等安全边界检查不随之关闭。
5. `panic` 不可关闭，始终生效。
6. `sizeof`、`offsetof` 在编译期完成常量折叠，不产生运行期调用。
7. 实现方式：由运行时静态库提供实现，编译期直接链接。
8. `min`、`max`、`abs` 等数学函数不属于内置函数，来自 `math` 标准库。

# 10. 泛型

泛型约束统一使用 Interface。

## 10.1 泛型函数

``` javascript
function identity<T>(value: T): T {
    return value
}

var a = identity<int>(100)
var b = identity("hello")
```

支持显式指定与自动推导。

## 10.2 Interface 约束

``` javascript
interface Comparable {
    compare(other: any): int
}

function sort<T: Comparable>(items: Vector<T>): void {
}
```

## 10.3 多接口约束

``` javascript
interface Reader {
    read(): int
}

interface Closer {
    close(): void
}

function process<T: Reader + Closer>(obj: T): void {
    obj.read()
    obj.close()
}
```

`+` 表示类型必须同时满足多个 Interface，不表示 Class 多重继承。

## 10.4 泛型类型推导

``` javascript
function find<T: Comparable>(items: Vector<T>, target: T): int {
    return -1
}

var index = find([1, 2, 3], 2)          // T 推导为 int
var index2 = find<int>([1, 2, 3], 2)    // 显式指定
```

无法从参数推导时必须显式指定，否则编译错误。

## 10.5 泛型 Class

``` javascript
class Box<T> {
    var value: T

    init(value: T) {
        this.value = value
    }

    set(value: T): void {
        this.value = value
    }

    get(): T {
        return this.value
    }
}

var box: Box<int> = new Box<int>(100)
box.set(200)
var value = box.get()
```

## 10.6 泛型 Interface

``` javascript
interface Container<T> {
    add(value: T): void
    get(index: int): T
    size(): int
}
```

## 10.7 实现方式

1. 采用泛型单态化（Monomorphization），按具体类型生成函数与 Class 实例。
2. 第一版不支持泛型 Struct。
3. 单态化结果不跨模块共享，模块内部可去重。

# 11. Interface 与聚合

Interface 描述行为契约，不保存实例字段，不允许直接实例化。

**Interface 的成员声明不写 `function`，形式为 `名称(参数): 返回类型`。**

## 11.1 基本接口

``` javascript
interface Reader {
    read(): int
}

interface Writer {
    write(value: int): void
}
```

## 11.2 隐式实现

Class 实现了 Interface 要求的全部方法即满足该接口，不需要额外声明。

``` javascript
class File {
    read(): int {
        return 0
    }

    write(value: int): void {
    }
}
```

`File` 同时满足 `Reader` 和 `Writer`。

## 11.3 接口聚合

Interface 可以嵌入其他 Interface：

``` javascript
interface ReadWriter {
    Reader
    Writer
}

interface Closer {
    close(): void
}

interface ReadCloser {
    Reader
    Closer
}

interface ReadWriteCloser {
    ReadWriter
    Closer
}
```

聚合接口自动包含被嵌入接口的全部方法。

## 11.4 聚合规则

1. Interface 可以嵌入一个或多个 Interface。
2. 支持多层嵌入。
3. 不允许循环嵌入。
4. 相同签名的方法重复出现时合并为一个要求。
5. 同名但签名不同的方法产生编译错误。
6. Interface 不包含实例字段。
7. Interface 不允许直接实例化。
8. Interface 不允许定义构造函数。
9. Interface 不允许定义默认方法实现。
10. Interface 可用于变量、参数、返回值和泛型约束。
11. Class 仍然只允许单继承。
12. Interface 聚合不构成 Class 多重继承。

## 11.5 接口分发

1. 静态类型已知的具体类型调用在编译期直接绑定，生成直接调用指令。
2. 以 Interface 类型持有的对象走接口表分发，接口表在编译期生成并写入只读数据段。
3. 接口表按 Interface 的方法签名与顺序固定布局，实现类型在编译期确定槽位。
4. 泛型约束在单态化后全部变为直接调用，不产生运行期查表。
5. 接口表中包含类型标识，用于 `is` 判断与 `as` 受检查转换。

# 12. Class 与单继承

Class 负责对象状态、方法和代码复用，只支持单继承。

**Class 的成员声明不写 `function`，方法形式为 `名称(参数): 返回类型 { }`。**

## 12.1 基本声明

``` javascript
class Device {
    var id: int = 0

    start(): void {
        print("start")
    }

    stop(): void {
    }
}

class Motor extends Device {
    var speed: int = 0

    override start(): void {
        print("motor start")
    }
}
```

## 12.2 构造函数 init

``` javascript
class Motor {
    var speed: int = 0

    init(speed: int = 0) {
        this.speed = speed
    }
}

var motor = new Motor(1000)
```

规则：

1. 构造函数名称统一为 `init`。
2. `init` 允许按参数签名重载，同一签名只能存在一个。
3. `init` 支持默认参数与命名参数。
4. `init` 不允许声明返回类型，不允许返回值。
5. 子类构造时先初始化父类，再执行自身 `init`。
6. 通过 `super.init(...)` 显式调用父类构造。
7. 构造失败通过异常处理，此时不产生可用实例。

## 12.3 dispose、deinit 与 using

内存由 ARC 管理，引用计数归零时调用 `deinit`。需要提前、确定性释放 Native 资源时使用显式 `dispose()`：

``` javascript
class File {
    init(path: string) {
    }

    dispose(): void {
    }

    deinit {
        this.dispose()      // 兜底，dispose 必须幂等
    }
}
```

作用域自动释放：

``` javascript
using file = openFile("config.json") {
    // use file
}
```

规则：

1. 离开作用域时自动调用 `dispose()`。
2. 正常退出、`return`、异常、取消任务时都必须执行。
3. `dispose()` 不得有参数和返回值，且必须幂等。
4. `using` 由编译器展开，第一版不引入所有权系统。
5. 未实现 `dispose()` 的类型不能用于 `using`。
6. `deinit` 是内存回收时的最后一道释放，不能替代 `using` 的确定性释放语义。

## 12.4 继承规则

1. 每个 Class 最多有一个直接父类。
2. 所有 Class 默认继承 `Object`。
3. 不支持多重 Class 继承。
4. 子类可访问父类 `public`、`protected` 成员。
5. `private` 成员仅能由声明它的 Class 访问。
6. 子类重写父类方法必须使用 `override`，签名必须兼容。
7. 构造顺序为父类到子类，析构顺序为子类到父类。
8. 不允许继承环。
9. 抽象契约由 Interface 表达，不提供 `abstract class`。

继承链示例：

``` text
Object
  |
Device
  |
Motor
  |
StepperMotor
```

## 12.5 可见性

``` javascript
class Device {
    public var id: int = 0
    protected var status: int = 0
    private var secret: int = 0
}
```

默认可见性为 `public`，以降低嵌入式脚本的声明负担；项目可通过编译选项强制显式可见性。

## 12.6 static 与 static const

``` javascript
class Device {
    static const MAX_COUNT: int = 64
    static var count: int = 0

    static getCount(): int {
        return Device.count
    }
}
```

1. Static 成员属于 Class，不属于实例。
2. `static const` 必须是编译期常量。
3. Static 成员与方法不参与实例布局。

## 12.7 Object

`Object` 是所有 Class 的根类：

``` javascript
class Object {
    toString(): string
    equals(other: Object): bool
    hashCode(): uint
}
```

- `any` 保存任意运行时值。
- `Object` 只表示 Class 实例。
- `Ptr<T>` 为非托管指针。

## 12.8 override 与 super

``` javascript
class Motor extends Device {
    init() {
        super.init()
    }

    override start(): void {
        super.start()
        print("motor start")
    }
}
```

`super` 只能访问直接父类的构造与方法，不能跳过层级。

# 13. 属性访问器

支持 `get` 和 `set`，成员声明同样不写 `function`：

``` javascript
class Motor {
    private var _speed: int = 0

    get speed(): int {
        return this._speed
    }

    set speed(value: int) {
        this._speed = value
    }
}
```

使用：

``` javascript
var motor = new Motor()
motor.speed = 1000

var speed = motor.speed
```

## 13.1 规则

1. get/set 必须属于 Class。
2. 同名 get/set 组成一个属性。
3. get 返回类型与 set 参数类型必须一致。
4. 只定义 get 为只读属性，只定义 set 为只写属性。
5. 普通字段与属性访问器不能同名重复定义。
6. 禁止异步 get/set。
7. 禁止递归访问自身，例如 `get speed(): int { return this.speed }`。
8. 支持 static 属性访问器。
9. 编译器区分字段访问与属性访问器调用。

## 13.2 属性校验与计算属性

``` javascript
class Motor {
    private var _speed: int = 0

    get speed(): int {
        return this._speed
    }

    set speed(value: int) {
        if value < 0 || value > 5000 {
            throw new RangeError("invalid speed")
        }

        this._speed = value
    }
}

class Rectangle {
    var width: float = 10
    var height: float = 20

    get area(): float {
        return this.width * this.height
    }
}
```

## 13.3 static 属性访问器

``` javascript
class System {
    private static var _version: string = "1.0"

    static get version(): string {
        return System._version
    }
}
```

# 14. 集合类型

集合类型统一采用首字母大写命名：

- `Vector<T>` 动态连续数组
- `Map<K, V>` 哈希映射
- `List<T>` 链表
- `Set<T>` 唯一元素集合
- `Buffer` 可变二进制缓冲区（编译器二进制拼装用）
- `Array<T>` 原生数组 `type[]` / `type[n]`（元素不装箱，1 或 8 字节元素）
- `byte` 字节（等价 `uint8`）
- `T[N]` 固定长度数组

## 14.1 Vector

``` javascript
var nums: Vector<int> = [1, 2, 3, 4]

nums.add(5)
nums.remove(0)

var value = nums[0]
var size = nums.length
```

接口：

``` text
add(value)          insert(index, value)   remove(index)
removeValue(value)  get(index)             set(index, value)
clear()             contains(value)        indexOf(value)
slice(start, end)   length                 capacity
```

## 14.2 Map

``` javascript
var users: Map<string, int> = {"tom": 18}

users["jack"] = 20

var age = users["tom"]

if users.has("tom") {
    print(users["tom"])
}

users.delete("tom")
```

接口：

``` text
get(key)     set(key, value)   has(key)    delete(key)
clear()      keys()            values()    size
```

规则：

1. 下标读取不存在的 Key 返回 `nil`，因此区分"不存在"与"值为 nil"必须使用 `has()`。
2. 第一版 Key 支持整数、`string`、`bool`，Key 必须具备确定的哈希与相等语义。
3. Map 字面量使用 `{"key": value}` 形式。

## 14.3 List

``` javascript
var list: List<int> = []

list.add(10)
list.add(20)
list.insert(1, 15)

var value = list.get(1)
list.remove(0)
```

接口：

``` text
add(value)   insert(index, value)   remove(index)
removeValue(value)   get(index)    first()
last()       contains(value)        clear()     size
```

MCU 环境建议支持节点池或自定义分配器，避免频繁动态分配。

## 14.4 Set

``` javascript
var ids: Set<int> = new Set<int>()

ids.add(100)
ids.add(200)
ids.add(100)

print(ids.size)     // 2

ids.remove(100)

if ids.has(200) {
    print("exists")
}

var other: Set<int> = Set.from([200, 300])
```

接口：

``` text
add(value)   remove(value)   has(value)   clear()
values()     union(other)    intersect(other)
difference(other)            size
```

说明：`Set` **不使用 `{}` 字面量**，以避免与 `Map` 字面量产生语法歧义；使用 `new Set<T>()` 或 `Set.from(Vector<T>)` 构造。

## 14.5 Buffer

可变二进制缓冲区：

``` javascript
var buffer: Buffer = new Buffer()

buffer.writeUint8(0x12)
buffer.writeUint16(0x3456)
buffer.writeBytes([1, 2, 3, 4])

var value = buffer.readUint16()
buffer.clear()
```

接口：

``` text
append(data)      write(offset, data)   read(offset, length)
slice(offset, length)                  resize(size)
clear()           getUint8(offset)      getUint16(offset)
getUint32(offset) getInt32(offset)     getFloat32(offset)
setUint8(offset, value)                setUint16(offset, value)
setUint32(offset, value)               length
capacity
```

默认字节序为小端，同时提供显式指定大小端的接口。

`bytes` 是不可变字节序列，`Buffer` 是可变的连续缓冲区。

## 14.6 固定长度数组

``` javascript
var data: uint8[256]

data[0] = 0x12
```

1. 固定长度数组长度必须是编译期常量。
2. 内存连续，布局确定，可用于 Struct 字段和 C 互操作。
3. 与动态 `Vector<T>` 是不同类型，不隐式互转。
4. 支持通过 `Ptr<T>` 访问首元素地址。

## 14.7 函数式方法

以下为 `Vector<T>` 的标准库方法，不是语法关键字：

``` javascript
var values = [1, 2, 3, 4, 5]

var doubled = values.map((x: int): int => x * 2)

var filtered = values.filter((x: int): bool => x > 2)

var total = values.reduce((sum: int, x: int): int => sum + x, 0)
```

规则：

1. `map`、`filter` 分配新集合，`reduce` 只维护累加器。
2. `reduce` 的初始值必须显式提供。
3. 遍历期间禁止结构性修改，违反时抛 `RuntimeError`。
4. MCU 应支持预分配与容量控制。

## 14.8 初始化规则

| 写法 | 类型 |
| --- | --- |
| `[1, 2, 3]` | `Vector<int>` |
| `{"key": 1}` | `Map<string, int>` |
| `[]` | 需显式标注 `Vector<T>` |
| `{}` | 需显式标注 `Map<K, V>` |
| `new Set<T>()` / `Set.from(...)` | `Set<T>` |
| `new Buffer()` | `Buffer` |
| `T[N]` | 固定长度数组，零初始化 |

# 15. Ptr 指针

指针类型使用 `Ptr<T>`，用于 C 互操作、设备寄存器、DMA 和固定内存访问。Ptr 不属于 ARC 管理的引用，不参与引用计数。

## 15.1 声明与取地址

``` javascript
var p: Ptr<int32> = nil

var value: int32 = 100
p = &value
```

取地址仅允许用于具有实际存储地址的变量、固定数组元素和符合规范的 Struct 字段。

## 15.2 解引用

``` javascript
var result: int32 = *p

*p = 200
```

解引用前必须保证指针有效且非 `nil`。

## 15.3 访问 Struct 字段

``` javascript
struct MotorConfig {
    speed: int32 = 0
    acceleration: int32 = 0
}

var config: MotorConfig
var p: Ptr<MotorConfig> = &config

p->speed = 1000
p->acceleration = 500
```

`p->field` 与 `(*p).field` 语义等价。

## 15.4 访问数组与下标

``` javascript
var buffer: uint8[256]
var p: Ptr<uint8> = &buffer[0]

p[0] = 0x12
p[1] = 0x34
```

1. `p[index]` 等价于 `*(p + index)`，但第一版不开放通用指针算术语法。
2. 下标访问的边界由调用方或调试 Runtime 保证。

## 15.5 转换与比较

``` javascript
var p1: Ptr<uint8> = nil
var p2 = (Ptr<int32>)p1

if p2 != nil {
    print("valid")
}
```

1. 指针转换必须显式执行。
2. 支持 `==`、`!=`，以及与 `nil` 比较。
3. 第一版不支持 `p + 10`、`p1 - p2`、`p1 < p2`。

## 15.6 操作范围

第一版支持：`nil`、`&`、`*`、`->`、`[]`、`==`、`!=`、显式类型转换。

第一版不开放：通用指针算术、指针大小比较、跨对象指针减法。

## 15.7 安全规则

1. Ptr 是非托管指针，不由 ARC 释放，也不增加目标对象的引用计数。
2. Ptr 不自动延长被指向对象的生命周期。
3. 禁止解引用 `nil`。
4. 指针越界由程序员负责，调试 Runtime 可提供检查。
5. 禁止把对象地址保存到 ARC 无法跟踪的位置；ARC 不移动对象，但对象在引用计数归零时立即释放，Ptr 不延长其生命周期。
6. 跨异步任务保存指针必须由调用方保证有效期。

## 15.8 unsafe

``` javascript
unsafe {
    var p: Ptr<uint32> = (Ptr<uint32>)address

    *p = 0x12345678
}
```

`unsafe` 用于：任意地址访问、原生指针转换、外部内存访问、硬件寄存器访问、DMA 缓冲区。

`unsafe` 可关闭部分语言级检查，但不能绕过 Runtime 的内存保护与资源限制。

## 15.9 C ABI

``` c
typedef struct {
    int32_t speed;
    uint8_t enabled;
} MotorConfig;

void motor_set_config(MotorConfig *config);
```

C 函数通过 `extern` 声明后直接调用，链接 C 静态库，YI 侧签名使用 `Ptr<MotorConfig>`：

``` javascript
import motor from "motor"

struct MotorConfig {
    speed: int32
    enabled: uint8
}

function apply(config: MotorConfig): void {
    motor.setConfig(&config)
}
```

指针直接传递地址，不进行数据复制或序列化。

Runtime 为 Ptr 设置独立类型标签 `YI_TYPE_POINTER`，不得简单视为普通整数。

# 16. Struct

Struct 用于固定内存布局的数据结构，面向 MCU、硬件寄存器、协议数据和 C 互操作。

## 16.1 声明与字段默认值

``` javascript
struct MotorConfig {
    speed: int32 = 0
    acceleration: int32 = 0
    mode: uint8
    reserved: uint8[3]
}
```

字段声明格式：

``` text
字段名: 类型
字段名: 类型 = 默认值
```

未指定默认值时按零初始化：

- 整数为 0。
- 浮点数为 0.0。
- 固定数组全部元素为 0。
- 嵌套 Struct 递归零初始化。

显式默认值必须是编译期常量，不允许函数调用或动态表达式。

## 16.2 支持的字段类型

``` text
int8  int16  int32  int64
uint8 uint16 uint32 uint64
float32 float64
```

同时支持固定长度数组与嵌套 Struct：

``` javascript
struct Point {
    x: float32 = 0.0
    y: float32 = 0.0
}

struct DeviceConfig {
    id: uint32 = 0
    position: Point
    samples: int16[8]
}
```

## 16.3 禁止的字段类型

不允许：`int`、`uint`、`float`（平台相关宽度）、`string`、`bytes`、`any`、`Vector`、`Map`、`List`、`Set`、`Buffer`、`Class`、`Interface`、`Object`、`Callback`、`Enum`、其他 Struct 的动态成员、`Ptr`（生命周期不明确时）、任何 ARC 管理的对象。

## 16.4 字面量初始化

``` javascript
var point: Point = {
    x: 100.0,
    y: 200.0
}
```

1. Struct 字面量必须能通过目标类型确定，与 Map 字面量靠上下文类型区分。
2. 未给出的字段使用默认值或零初始化。
3. 不支持动态字段、方法或运行时增删字段。

## 16.5 值语义

``` javascript
var a: Point
var b: Point

a.x = 100.0

b = a       // 完整数据复制
b.x = 200.0 // a.x 仍为 100.0
```

Struct 采用值语义，赋值与传参执行完整复制；如需避免复制，使用 `Ptr<Struct>`。

## 16.6 内存布局

1. 字段按声明顺序布局。
2. 对齐遵循目标 ABI 或显式布局配置。
3. 固定数组连续存储，嵌套 Struct 按其自身布局嵌入。
4. Struct 不参与 ARC 引用计数。
5. Struct 与 C Struct 共享内存布局，不做字段转换。

布局配置：

``` text
struct_pack = native | 1 | 2 | 4 | 8
struct_alignment = native | 1 | 2 | 4 | 8
```

跨平台二进制协议必须使用明确的序列化接口，不能假定不同平台 ABI 完全一致。

## 16.7 布局查询

``` javascript
var size = sizeof(MotorConfig)
var offset = offsetof(MotorConfig, speed)
```

`sizeof`、`offsetof` 在编译期求值，可用于静态断言与协议校验。

## 16.8 C 语言映射

``` javascript
struct Point {
    x: int32
    y: int32
}
```

``` c
typedef struct {
    int32_t x;
    int32_t y;
} Point;
```

双方共享同一块内存，不进行字段复制、转换或序列化。

# 17. Enum

## 17.1 声明

``` javascript
enum DeviceStatus {
    STOPPED = 0
    RUNNING = 1
    ERROR = 2
}
```

支持显式值与自动递增：

``` javascript
enum Flag {
    A          // 0
    B          // 1
    C = 10
    D          // 11
}
```

## 17.2 底层类型

``` javascript
enum DeviceStatus: uint8 {
    STOPPED = 0
    RUNNING = 1
    ERROR = 2
}
```

1. 默认底层类型为 `int32`。
2. 可显式指定整数底层类型。
3. 不允许字符串作为底层类型。

## 17.3 规则

1. Enum 具有独立类型身份，不同 Enum 之间不允许隐式赋值。
2. 相同 Enum 类型可以比较。
3. 转换为整数必须显式进行。
4. 整数转换为 Enum 时进行范围与有效值检查。
5. Enum 可用于 `switch` 分支。

# 18. Error 与异常处理

## 18.1 Error 体系

`Error` 是统一错误基类：

``` javascript
class Error extends Object {
    var code: int = 0
    var message: string = ""
    var cause: Error = nil
}
```

建议派生类型：

``` text
Error
 ├── RuntimeError
 ├── TypeError
 ├── RangeError
 ├── ParseError
 ├── IOError
 ├── NetworkError
 ├── TimeoutError
 ├── CancelError
 └── OutOfMemoryError
```

## 18.2 try / catch / finally

``` javascript
try {
    openFile("config.json")
} catch (e: IOError) {
    print(e.message)
} finally {
    print("finished")
}
```

## 18.3 多类型 catch

``` javascript
try {
    start()
} catch (e: IOError) {
    print("io error")
} catch (e: TypeError) {
    print("type error")
} catch (e: Error) {
    print("unknown error")
}
```

Catch 按从具体类型到父类型匹配，最多命中一个分支。

## 18.4 throw

``` javascript
function openFile(path: string): void {
    throw new IOError("open failed")
}
```

1. `throw` 的表达式必须是 `Error` 或其派生类实例。
2. Runtime 内部错误统一转换为 Error 对象，保留错误码、消息与 `cause` 链。

## 18.5 异常规则

1. 同步异常沿调用栈传播，使用表驱动展开：Linux / macOS 用 DWARF CFI，Windows 用 SEH / UNWIND_INFO。
2. 异步任务中未捕获异常使 Task 进入 `FAILED`，异常保存在 Task 中。
3. `finally` 在正常结束、异常退出和任务取消时执行。
4. `defer` 与 `using` 的清理先于 `finally` 执行。
5. 一个 `defer` 出错不得跳过其余清理操作。
6. 内存不足时运行时必须提供确定的错误路径。
7. 异常不得跨越 C 边界传播；从 C 回调进入 YI 时抛出的异常必须在同一次调用内处理完。
8. 与 C++ 的异常机制不互通，不生成 C++ 兼容的异常表。
9. 可编译期关闭异常支持，此时 `throw`、`try` 报编译错误。

## 18.6 defer

``` javascript
function process(): void {
    var file = openFile("config.json")

    defer file.dispose()

    // process file
}
```

规则：

- 函数退出时执行。
- 多条 `defer` 按后进先出执行。
- 正常 `return`、异常退出、任务取消时均执行。

## 18.7 MCU 错误码模式

资源受限场景可裁剪异常机制，改用错误码返回模式，但必须保持同一 API 的语义一致：

- 关闭异常时，错误通过返回值或错误输出参数传递。
- 关闭异常后不得改变标准库函数的契约。

# 19. Event 事件体系

`Event` 是事件数据基类，不等同于事件总线。

``` javascript
class Event extends Object {
    var type: string = ""
    var timestamp: int64 = 0
    var source: Object = nil
}
```

派生事件：

``` javascript
class DeviceEvent extends Event {
    var deviceId: int = 0
}

class TimerEvent extends Event {
    var timerId: int = 0
}
```

事件总线独立实现：

``` javascript
eventBus.on("device.online", onDeviceOnline)

eventBus.emit(new DeviceEvent())

eventBus.off("device.online", onDeviceOnline)
```

事件模块支持：

- 事件注册、发布、订阅。
- 一次性订阅。
- 取消订阅。
- 事件过滤。
- 异步事件队列。
- 事件优先级。

分发规则：

1. 同一事件的订阅者按优先级从高到低调用。
2. 默认在事件循环中异步分发，`emitSync()` 提供同步分发。
3. 单个订阅者抛出异常不影响其他订阅者，异常上报为 `RuntimeError`。
4. 事件总线对订阅者持有强引用，订阅者必须在销毁前调用 `off()` 取消订阅，否则构成循环引用。
5. 一次性订阅在首次分发后自动解除，不保留强引用。

# 20. 内存管理与生命周期

## 20.1 ARC 引用计数

YI Language 采用与 Swift 一致的 ARC（Automatic Reference Counting）管理堆对象生命周期，不使用垃圾回收器。

1. 编译器在引用赋值、传参、返回、作用域结束时自动插入保留（retain）与释放（release）。
2. 引用计数归零时立即调用 `deinit` 并回收内存，释放时机确定，没有 GC 停顿与扫描周期。
3. ARC 只管理对象的引用计数，不移动对象，因此对象地址在其生命周期内稳定。
4. 值类型（基础类型、Struct、固定数组）不参与引用计数。
5. 语言不暴露 `retain`/`release` 调用，引用计数完全由编译器插入与 Runtime 维护。

``` javascript
var a = new Motor()   // 引用计数 1
var b = a             // 引用计数 2
b = nil               // 引用计数 1
a = nil               // 引用计数 0，deinit 执行，内存回收
```

## 20.2 三种内存区域

| 区域 | 用途 | 管理方式 |
| --- | --- | --- |
| Stack | 局部变量、调用帧 | 自动释放 |
| Heap | Class、集合、字符串、闭包 | ARC 引用计数 + 分配器 |
| Native | Ptr 目标、硬件资源、DMA | 手动管理 |

Struct 默认采用值语义，存储位置由变量上下文决定。

## 20.3 引用类型

| 引用类型 | 是否增加计数 | 说明 |
| --- | --- | --- |
| `strong`（默认） | 是 | 普通字段、变量、参数、返回值 |
| `weak` | 否 | 对象释放后自动置 `nil`，必须显式判空 |

``` javascript
class Node {
    var name: string = ""
    weak var parent: Node = nil
}
```

规则：

1. `weak` 只能修饰引用类型字段与局部变量，不能修饰基础类型、Struct、固定数组。
2. `weak` 引用不参与 `deinit` 触发判定。
3. 对象引用计数归零时，指向它的全部 `weak` 引用在同一次释放流程中置 `nil`。
4. `weak` 读取结果是可空引用，使用前必须判空。
5. 第一版不提供 `unowned`，避免产生悬垂引用。

## 20.4 禁止循环引用

**强引用环会导致引用计数永不归零，对象永不释放，语言规范禁止构造循环引用。**

``` javascript
class Parent {
    var children: Vector<Child> = []
}

class Child {
    weak var parent: Parent = nil      // 反向引用必须为 weak
}
```

规则：

1. 禁止两个或多个对象之间通过 `strong` 引用形成直接或间接的引用环。
2. 双向关系必须有一侧使用 `weak`，通常由子对象持有父对象的弱引用。
3. 集合元素（`Vector`、`Map`、`List`、`Set`）默认为强引用；容器把自身作为元素加入自身属于循环引用。
4. 闭包捕获 `self` 默认为强引用，持有闭包的对象不应再被 `self` 强引用，否则构成环。
5. 编译器必须静态检查能够判定的强引用环并报编译错误。
6. 调试 Runtime 可开启引用环检测，扫描强引用图，发现环时报 `RuntimeError` 并输出环路径。
7. 不允许依赖 `deinit` 打破强引用环，环中对象的 `deinit` 永远不会被调用。
8. 无法在编译期判定的环由开发者负责，发布前应通过 `alint` 检查。

## 20.5 deinit 析构

``` javascript
class File {
    init(path: string) {
    }

    deinit {
        // 释放 native 资源
    }
}
```

规则：

1. 引用计数归零时自动调用一次，调用后对象不可再访问。
2. `deinit` 不允许参数、不允许返回值、不允许手动调用。
3. 先执行 `deinit` 主体，再释放字段引用的对象。
4. 字段的释放顺序不做语言级保证，`deinit` 中不得依赖其他字段的存活状态。
5. `deinit` 中不得抛出异常；发生的异常被 Runtime 捕获并上报，不向外传播。
6. `deinit` 中不得把 `self` 交给外部保存，禁止对象复活。
7. 循环引用中的对象不会执行 `deinit`。

## 20.6 dispose 与 using

`deinit` 是内存回收时的兜底析构。需要提前、确定性释放 Native 资源时，仍使用显式 `dispose()`：

``` javascript
using file = openFile("config.json") {
    // use file
}
```

1. `dispose()` 用于释放文件、句柄、DMA 缓冲区等 Native 资源。
2. `using` 离开作用域时自动调用 `dispose()`。
3. `dispose()` 必须幂等，重复调用不得产生副作用。
4. 已 `dispose()` 的对象再次使用时行为必须明确，默认抛 `RuntimeError`。

## 20.7 内存分配器

运行时通过统一分配器接口获取内存，接口由宿主提供：

| 成员 | 说明 |
| --- | --- |
| `alloc(size)` | 分配指定字节数，失败返回 `nil` |
| `realloc(ptr, size)` | 调整已分配块大小 |
| `free(ptr)` | 释放块 |
| `userdata` | 调用方上下文，原样回传 |

可替换为系统分配器、固定内存池、静态分配或自定义分配器。

MCU 可配置最大堆大小、最大对象数、最大字符串长度和最大容器容量。

## 20.8 所有权约定

Native 资源区分三种关系：

| 关系 | 含义 | 释放方 |
| --- | --- | --- |
| Borrowed | 借用，运行时负责 | 提供方 |
| Owned | 运行时管理 | 运行时 |
| Shared | 共享资源 | 引用计数 |

第一版不引入 Rust 式所有权语法，通过宿主接口显式声明所有权与生命周期。

## 20.9 MCU 约束

ARC 释放时机确定、无扫描停顿，适合 MCU 与实时场景。支持以下裁剪与限制：

1. 固定内存池、对象池、静态分配。
2. 最大对象数、最大堆空间、最大递归深度、最大容器容量。
3. 可关闭 `weak` 支持，进入仅强引用的最小模式；此时反向引用必须显式置 `nil`。
4. 引用计数宽度按平台配置，计数溢出必须检测并抛 `RuntimeError`。
5. 闭包环境、集合与字符串在高频分配场景下应使用固定池或显式释放接口。


# 21. 异步任务与并发

## 21.1 Task 类型

``` javascript
var task: Task<int>
```

Task 表示异步任务的状态与最终结果。

``` text
PENDING
RUNNING
COMPLETED
FAILED
CANCELLED
```

## 21.2 async / await / run

``` javascript
async function download(): int {
    await Timer.sleep(1000)
    return 0
}

var task = run download()

var result = await task
```

`run` 将任务提交到就绪队列；`await` 挂起当前任务直到目标任务结束。

## 21.3 Task 接口

``` text
start()        cancel()       wait()
isDone()       isRunning()    isCancelled()
getResult()    getError()     status
```

## 21.4 并行与聚合

``` javascript
var task1 = run download()
var task2 = run upload()

await Task.all([task1, task2])

var first = await Task.any([task1, task2])
```

- `Task.all`：全部完成才完成，任一失败则整体失败。
- `Task.any`：任一完成即完成，返回该结果。

区分并发与并行：MCU 第一版只要求协作式并发；PC Runtime 可用线程池实现并行，但语言层数据竞争规则必须一致。

## 21.5 延时与超时

``` javascript
await Timer.sleep(1000)

var result = await Task.timeout(download(), 5000)
```

时间单位统一为毫秒。

## 21.6 任务取消

``` javascript
var task = run download()
task.cancel()
```

1. 采用协作式取消。
2. 在 `await`、调度点或显式检查点响应。
3. 取消时执行 `defer`、`using` 与 `finally` 清理。

## 21.7 并发同步

标准库提供：

``` text
Mutex
Semaphore
Channel<T>
WaitGroup
Atomic<T>
```

这些能力由 Runtime 与平台适配层提供，No-OS 环境可裁剪。

## 21.8 调度模型

1. 运行时库提供统一任务调度接口：创建、就绪队列、执行、等待、恢复、取消、异常传播、结果获取。
2. Windows、Linux、macOS 上默认使用线程池 + 就绪队列实现，任务可在不同线程上继续执行。
3. NOOS 与 FreeRTOS 上由 Event Loop 与定时中断驱动，采用协作式调度，不创建线程。
4. 跨线程恢复任务时，运行时负责必要的同步；ARC 引用计数在该模式下必须使用原子计数。
5. C 异步库完成回调必须转换 Task 完成事件，`Task.complete()` 可在任意线程调用。
6. 关闭线程支持的 NOOS 目标中，`Task` 退化为单线程协作任务。

# 22. 标准库

标准库按功能模块化，不全部放入运行时核心。除内置函数（9.13）外，其余能力均需通过 `import` 引入。

## 22.1 标准库模块

| 模块 | 主要内容 |
| --- | --- |
| `core` | Object、String、Vector、Map、List、Set、Buffer、Iterator |
| `math` | Math、Number、Random、单位转换、三角函数 |
| `time` | Date、DateTime、Timer、Stopwatch、时区 |
| `os` | 环境变量、进程信息、路径、退出码、系统信息、延时 |
| `io` | Stream、Reader、Writer、缓冲流、内存流、EOF 与错误 |
| `file` | File、目录操作、文件属性、临时文件 |
| `net` | TCP、UDP、DNS、Socket、地址类型 |
| `http` | HTTP 客户端与服务端、请求、响应、Header、超时 |
| `mqtt` | MQTT 客户端、连接、订阅、发布、QoS |
| `crypto` | Hash（MD5/SHA1/SHA256）、HMAC、AES、RSA、Base64、Hex、CRC |
| `json` | JSON 解析、序列化、校验 |
| `log` | 分级日志、输出目标、格式化、日志级别 |
| `flag` | 命令行参数、子命令、默认值、用法说明 |
| `sync` | Task、Mutex、RWMutex、Semaphore、Channel、WaitGroup、Atomic、Once |
| `event` | Event、EventBus |
| `device` | GPIO、UART、SPI、I2C、ADC、PWM、CAN、RTC |

``` javascript
import os from "os"
import log from "log"

log.info("cwd = " + os.getcwd())
```

`Number`、`Math`、`Date`、`JSON` 为静态工具类：不允许实例化，不允许实例字段与方法，可提供静态只读常量。

## 22.2 String

``` text
length       isEmpty()      contains()      startsWith()
endsWith()   indexOf()      substring()     replace()
split()      trim()         toUpperCase()   toLowerCase()
```

索引以 UTF-8 字节为底层单位，Unicode 字符遍历使用专用接口。

## 22.3 Number

``` javascript
var a = Number.parseInt("123")
var b = Number.parseFloat("3.14")

var valid = Number.isNaN(a)
var finite = Number.isFinite(b)

var text = Number.toString(a)
```

``` text
parseInt()   parseFloat()   isNaN()   isFinite()
toString()   format()
```

## 22.4 Math

``` javascript
var a = Math.abs(-10)
var b = Math.max(10, 20)
var c = Math.sqrt(100)
var d = Math.pow(2, 10)
var e = Math.clamp(120, 0, 100)
```

``` text
abs()   min()   max()    floor()   ceil()    round()
sqrt()  pow()   sin()    cos()     tan()     asin()
acos()  atan()  log()    log10()   exp()     random()
clamp()
```

## 22.5 time

``` javascript
var now = Date.now()
var timestamp = Date.timestamp()
var text = Date.format(timestamp, "YYYY-MM-DD HH:mm:ss")
var parsed = Date.parse("2026-12-18 10:00:00")
```

``` text
now()   timestamp()   parse()   format()   add()
subtract()   diff()
```

1. 时间戳统一为 `int64` Unix 毫秒。
2. Date 仅提供静态函数，不通过 `new Date()` 创建实例。
3. 日期拆分结果使用专用 `DateTime` Struct。
4. `Timer.sleep(ms)` 返回 Task，可被 `await`。
5. `Stopwatch` 提供 `start()`、`stop()`、`elapsed()`，用于耗时统计。

## 22.6 json

``` javascript
var obj = JSON.parse('{"id":100,"name":"robot"}')
var text = JSON.stringify(obj)
var valid = JSON.validate(text)
```

``` text
parse()   stringify()   validate()
```

JSON 支持基础类型、Vector、Map、Struct 和按规则开放序列化的 Class；Ptr 不参与 JSON 序列化。

## 22.7 Stream 与 io

Stream 是统一的字节流抽象，文件、网络、内存、加密都通过同一组接口接入。

``` javascript
enum SeekWhence: uint8 {
    BEGIN = 0
    CURRENT = 1
    END = 2
}

interface Reader {
    read(buffer: byte[], size: uint): int
}

interface Writer {
    write(buffer: byte[]): int
}

interface Seeker {
    seek(offset: int64, whence: SeekWhence): int64
}

interface Flusher {
    flush(): void
}

interface Closer {
    close(): void
}

interface Stream {
    Reader
    Writer
    Seeker
    Flusher
    Closer
}
```

语义：

1. `read` 返回实际读取字节数，返回 `0` 表示到达流末尾（EOF），负数不表示错误。
2. `write` 返回实际写入字节数，写入不完整时由调用方继续写入剩余部分。
3. `read` / `write` 的 `byte[]` 由调用方提供并复用，避免每次调用分配内存。
4. `seek` 返回新的绝对位置；不支持定位的流抛 `IOError`。
5. `close()` 必须幂等，重复调用不产生副作用。
6. 所有 IO 错误统一抛 `IOError`，并保留系统错误码到 `Error.code`。
7. 默认语义是同步阻塞；异步使用 `net`、`file` 提供的 Task 版本接口。

标准实现：

| 实现 | 说明 |
| --- | --- |
| `FileStream` | 文件读写，支持 seek |
| `MemoryStream` | 基于 `byte[]` 的内存流，支持 seek |
| `BufferedReader` | 带缓冲的读取包装，减少系统调用 |
| `BufferedWriter` | 带缓冲的写入包装，需显式 `flush()` |
| `TcpStream` | TCP 连接流，支持半关闭 |
| `UdpStream` | UDP 数据报流，不支持 seek |
| `PipeStream` | 进程管道 |
| `CipherStream` | 加密/解密包装流，装饰其他 Stream |

``` javascript
var file = File.open("config.json")

defer file.close()

var buffer = new Buffer()
buffer.resize(4096)

var count = file.read(buffer, 4096)

while count > 0 {
    process(buffer, count)
    count = file.read(buffer, 4096)
}
```

装饰流可以组合：

``` javascript
var raw = File.open("data.bin")
var buffered = new BufferedReader(raw, 8192)
var cipher = new CipherStream(buffered, key)

using stream = cipher {
    stream.read(buffer, 1024)
}
```

## 22.8 file

``` javascript
var file = File.open("config.json")

defer file.close()

var text = file.readAll()
```

``` text
open()   create()   remove()   rename()   exists()
stat()   listDir()  mkdir()    mkdirAll() removeDir()
tempFile()   readAll()   writeAll()   append()
```

`File` 实现 `Stream`，可直接作为 `Reader` / `Writer` 传给其他 API。

## 22.9 net、http、mqtt

网络模块：TCP、UDP、DNS、Socket 与地址类型，异步接口返回 Task。

``` javascript
var conn = await net.dial("tcp", "127.0.0.1:8080")

defer conn.close()

conn.write(buffer)
```

HTTP：

``` javascript
var resp = await http.get("https://example.com/api", timeout = 5000)

print(resp.status, resp.body)
```

MQTT：

``` javascript
var client = new mqtt.Client("tcp://broker:1883", "yi-device-01")

client.onMessage(function(topic: string, payload: Buffer): void {
    print(topic, payload.length)
})

await client.connect()
client.subscribe("device/command", qos = 1)
client.publish("device/status", payload, qos = 1)
```

## 22.10 crypto、log、flag、sync、os

`crypto`：

``` javascript
var digest = crypto.sha256(data)
var text = crypto.base64Encode(data)
var ok = crypto.hmacVerify(key, data, signature, "sha256")
```

`log`：

``` javascript
log.setLevel(log.Level.INFO)

log.debug("connect %s", host)
log.info("started")
log.error("failed: " + e.message)
```

提供 `debug`、`info`、`warn`、`error` 四级，支持输出到控制台、文件与自定义 Writer。

`flag`：

``` javascript
flag.defineInt("port", 8080, "listen port")
flag.defineBool("verbose", false, "enable verbose log")

flag.parse()

var port = flag.getInt("port")
var verbose = flag.getBool("verbose")
```

`sync`：提供 `Mutex`、`RWMutex`、`Semaphore`、`Channel<T>`、`WaitGroup`、`Atomic<T>`、`Once` 与 `Task` 相关接口。

`os`：

``` javascript
var cwd = os.getcwd()
var home = os.getenv("HOME")
var pid = os.getpid()

os.exit(0)
```

## 22.11 device

设备模块：GPIO、UART、SPI、I2C、ADC、PWM、CAN、RTC，通过平台适配套件与 C 静态库实现，接口跨平台保持一致。

# 23. 运行时库设计

运行时以静态库形式存在，链入最终可执行文件。

## 23.1 模块划分

``` text
runtime/
├── object/
├── type/
├── boxing/
├── string/
├── array/
├── map/
├── list/
├── set/
├── buffer/
├── function/
├── closure/
├── class/
├── interface/
├── struct/
├── pointer/
├── exception/
├── arc/
├── allocator/
├── startup/
├── task/
├── event/
├── module/
├── native/
└── debug/
```

## 23.2 对象模型

所有引用计数对象共享统一对象头，逻辑结构固定：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `type` | 类型描述符引用 | 指向只读类型表 |
| `ref_count` | `uint32` | 强引用计数 |
| `flags` | `uint32` | 弱引用表标记、已析构标记等 |

1. Class 实例、`Vector`、`Map`、`List`、`Set`、`Buffer`、`string`、`bytes`、闭包、`Task` 均以此对象头开头。
2. 基础数值、`bool`、Enum、Struct、固定长度数组是值类型，没有对象头。
3. 对象头字段顺序由运行时 ABI 固定，所有目标后端必须一致。
4. ARC 操作直接作用于 `ref_count`，编译器在 YIR 中插入明确的 retain / release 指令。
5. 对象头的具体布局由实现阶段决定：初代 C 运行时使用 C 结构体，自举后使用 YI 结构体，字段语义不变。

## 23.3 类型描述符

| 字段 | 说明 |
| --- | --- |
| `name` | 类型名，用于调试与错误信息 |
| `type_id` | 全局唯一类型编号 |
| `kind` | 类别：基础类型、Struct、Class、Interface、Enum |
| `size` / `align` | 字节大小与对齐 |
| `parent` | 父类描述符，无父类为 `nil` |
| `interfaces` | 接口表引用 |
| `fields` / `field_count` | 字段描述符数组与数量 |
| `deinit` | 析构入口，引用计数归零时调用 |

类型描述符在编译期生成，放入只读数据，用于 `is`、`as`、接口分发、`deinit` 与调试信息。

## 23.4 值表示

运行时提供两种值表示，二者共享同一套对象模型与 ARC：

| 表示 | 使用场景 | 说明 |
| --- | --- | --- |
| 原生表示 | 静态类型的局部变量、字段、参数 | 基础类型在寄存器/栈中，对象为对象引用 |
| 装箱表示 | `any` 字段与 `any` 容器元素 | 带标签的统一 16 字节值 |

装箱值的标签：

``` text
NIL     空值
BOOL    布尔
INT     有符号整数（统一以 64 位存放）
UINT    无符号整数
FLOAT   浮点（64 位）
OBJECT  对象引用
```

1. 只有 `any` 场景使用装箱值，静态类型代码全部使用原生表示。
2. `string`、`Vector`、`Map`、Class 实例装入 `any` 时是对象引用加标签。
3. 装箱与拆箱由 YIR 指令显式表达，代码生成阶段展开为标签判断与分支。
4. 对象赋值到装箱值时执行 retain，覆盖时执行 release，由生成的代码保证。
5. 装箱值固定为 16 字节，与目标指针宽度无关。

## 23.5 Ptr

`Ptr<T>` 编译为目标平台原生指针，不携带运行期元数据。

调试版本可附带目标类型描述符用于越界与类型检查，发布版本移除。

## 23.6 ARC 与运行时入口

运行时对外只暴露两组入口：引用计数操作与运行时生命周期。

| 入口 | 说明 |
| --- | --- |
| `retain(object)` | 增加强引用计数 |
| `release(object)` | 减少强引用计数，归零时执行 `deinit` |
| `runtime_init()` | 初始化运行时，返回状态码 |
| `runtime_shutdown()` | 释放运行时资源 |

1. `retain` / `release` 由编译器插入，用户代码不可直接调用。
2. 多线程目标使用原子引用计数，单线程与 NOOS 目标可使用非原子计数。
3. 弱引用表由运行时维护，引用计数归零时统一置 `nil`。
4. `runtime_init` 在 `main` 之前由编译器生成的启动桩调用；NOOS 目标由启动代码显式调用。
5. 引用计数归零立即执行 `deinit` 并归还内存。
6. Struct 固定内存、固定长度数组不作为引用计数对象管理。
7. 循环引用不参与回收，规范层面禁止构造循环引用。
8. 初代由 C 实现，自举后由 YI 实现；接口语义不随实现语言变化。

# 24. IR 中间语言

IR 是前后端的唯一契约：前端只生成 IR，后端只消费 IR。所有语言语义（ARC、异常、接口分发、泛型单态化）必须在 IR 中显式表达，不允许遗漏到后端各自实现。

## 24.1 三层结构

| 层次 | 名称 | 特点 | 是否持久化 | 用途 |
| --- | --- | --- | --- | --- |
| 高层 | HIR | 保留语言结构，已完全类型化 | 否 | 语义检查、单态化、ARC 插入 |
| 中层 | YIR | SSA 形式、三地址、控制流图 | 否 | 主要优化层、后端唯一输入 |
| 低层 | LIR | 目标相关、显式寄存器与栈槽 | 否 | 寄存器分配、指令选择 |

三层都在编译期内存在，不落盘、不分发。YIR 是后端唯一输入，程序以目标文件形式交付。

## 24.2 HIR

HIR 保留 Class、Interface、泛型、异常、`defer`、`using` 等语言级结构，并完成：

1. 类型推导与类型检查。
2. 泛型单态化，生成具体类型实例。
3. 闭包环境转换为显式记录（record）。
4. 属性访问器转换为 getter / setter 调用。
5. `is` / `as` 转换为类型检查与受检查转换。
6. ARC 语义显式化：每个赋值点标注 retain / release / move。

## 24.3 YIR

YIR 采用 SSA 形式：

1. 函数由基本块组成，块内为三地址指令序列。
2. 控制流汇合点使用 `phi` 指令。
3. 每个虚拟寄存器有确定类型。
4. 内存访问显式建模：`alloca`、`load`、`store`、`gep`。
5. 异常通过 `throw` / `landingpad` / `resume` 表达。
6. ARC 通过 `retain` / `release` / `weak_load` / `weak_store` 表达。

YIR 指令集：

| 类别 | 指令 |
| --- | --- |
| 常量 | `const`、`const_str`、`const_null` |
| 算术 | `add`、`sub`、`mul`、`div`、`rem`、`neg` |
| 位运算 | `and`、`or`、`xor`、`not`、`shl`、`shr`、`ashr` |
| 比较 | `icmp`、`fcmp` |
| 转换 | `trunc`、`zext`、`sext`、`fptrunc`、`fpext`、`fptosi`、`sitofp`、`bitcast` |
| 内存 | `alloca`、`load`、`store`、`gep`、`memcpy`、`memset` |
| 聚合 | `extract`、`insert`、`struct_new` |
| 控制流 | `br`、`condbr`、`switch`、`ret`、`phi`、`call`、`callc` |
| 对象 | `new_object`、`field_get`、`field_set`、`iface_call`、`type_check` |
| ARC | `retain`、`release`、`weak_load`、`weak_store` |
| 异常 | `throw`、`landingpad`、`resume` |
| 异步 | `task_create`、`await`、`suspend`、`resume_task` |
| 其他 | `trap`、`debug_loc` |

`callc` 表示按 C ABI 调用的外部函数，`call` 表示 YI 内部调用。

## 24.4 LIR

LIR 面向目标机器：

1. 指令选择后使用目标指令或目标无关的宏指令。
2. 显式栈帧布局与参数传递位置。
3. 虚拟寄存器经寄存器分配映射到物理寄存器或栈槽。
4. 保留重定位信息与符号引用，交给目标文件生成器。

## 24.5 优化

YIR 层优化：

- 常量折叠、常量传播。
- 死代码删除。
- 公共子表达式消除。
- 函数内联。
- 循环不变量外提、循环展开。
- 逃逸分析与标量替换。
- 泛型单态化后的重复函数合并。
- 边界检查消除。
- ARC 优化：retain/release 配对消除、移动语义、跨块合并、`deinit` 内联。
- 异常处理区收缩。
- 不可达代码与不可达类型裁剪（对 MCU 代码体积关键）。

## 24.6 后端降级路径

YIR 之后只有一条降级路径：

| 阶段 | 路径 | 产物 | 何时发生 |
| --- | --- | --- | --- |
| 优化 | YIR 优化 pass | 内存 YIR | 编译期 |
| 后端 | YIR → LIR → 寄存器分配 → 指令选择 | 机器码 | 编译期 |
| 输出 | 机器码 → 目标文件 | `.yo` | 编译期 |
| 链接 | `.yo` + C 静态库 + ASM 目标文件 → 链接器 | ELF / PE / Mach-O | 编译期 |

没有解释执行路径，也不存在序列化 YIR 的分发格式。

## 24.7 IR 文本格式

编译器提供 `--emit-yir` 输出可读 YIR，用于调试与回归测试：

``` text
define i32 @motor_start(i32 %speed) {
entry:
  %0 = icmp slt i32 %speed, 0
  condbr %0, label %err, label %ok

ok:
  %1 = call @device_start(i32 %speed)
  ret i32 %1

err:
  %2 = new_object @RangeError
  call @error_init(%2, "invalid speed")
  throw %2
}
```

IR 文本格式只需保证可读与可重放，不作为稳定交换格式对外承诺，也不作为编译输入。

# 25. 代码生成

所有目标各自从同一份 YIR 出发，生成标准目标文件，再由系统链接器链接。不提供解释执行与 JIT。

## 25.1 原生后端

| 后端 | 架构 | 位宽 | ABI |
| --- | --- | --- | --- |
| `arm` | ARMv7-A / ARMv7-R / ARMv7-M | 32 | AAPCS / EABI |
| `arm64` | AArch64 | 64 | AAPCS64 |
| `x86` | i686 | 32 | cdecl / stdcall |
| `x64` | x86-64 | 64 | SysV（Linux/macOS）、Win64（Windows） |
| `riscv` | RV32 / RV64 | 32 / 64 | ilp32 / ilp32d / lp64 / lp64d |

同一后端在不同系统上可能使用不同 ABI（例如 `x64`），编译器按目标三元组选择，例如 `x86_64-linux-gnu`、`x86_64-windows-msvc`、`aarch64-macos`、`thumbv7em-noos-eabihf`。

## 25.2 ABI 规则

1. 参数传递、返回值传递、栈对齐遵循目标平台 C ABI。
2. Struct 按目标 C ABI 布局；小 Struct 可按 ABI 用寄存器传递，大 Struct 通过隐藏指针返回。
3. 整数类型宽度固定：`int8/16/32/64`、`uint8/16/32/64` 与平台无关；`int`、`uint` 等于目标平台字长，等价于 `intptr_t` / `uintptr_t`。
4. 浮点遵循 IEEE 754；软浮点平台由运行时提供软件浮点例程。
5. 位域不支持；需要位域时使用显式掩码或按字节数组访问。
6. 对齐要求由类型决定，`Ptr<T>` 的解引用要求目标地址满足 `alignof(T)`。

## 25.3 目标文件

| 系统 | 格式 | 典型扩展名 |
| --- | --- | --- |
| Linux | ELF | `.o`、`.yo`、`.yar` |
| NOOS | ELF / 裸二进制 | `.o`、`.elf`、`.bin` |
| Windows | COFF / PE | `.obj`、`.exe` |
| macOS | Mach-O | `.o`、`.dylib`（暂不产出） |

生成的目标文件是标准格式，可被系统链接器、`objdump`、`readelf`、`gdb`、`lldb`、`dumpbin` 等工具直接识别。

段布局：

``` text
.text        代码
.rodata      常量、类型描述符、接口表、异常表
.data        已初始化全局变量
.bss         零初始化全局变量
.eh_frame    展开信息（Linux / macOS）
.pdata/.xdata 展开信息（Windows）
```

## 25.4 异常与展开信息

1. Linux / macOS：生成 DWARF CFI 与 `.eh_frame`，配合 `libunwind` 或运行时自带展开器。
2. Windows：生成 `UNWIND_INFO` 与 `.pdata/.xdata`，使用 SEH 展开。
3. NOOS / MCU：默认关闭异常，或使用表驱动的最小展开器，只支持向前展开。
4. 不生成 C++ 兼容的异常类型信息与析构表。

## 25.5 链接

1. 编译器输出目标文件，由链接器驱动完成链接，默认使用系统链接器（`ld`、`lld`、`link.exe`）。
2. YI 目标文件、C 静态库、ASM 目标文件混合链接，符号按 C ABI 解析。
3. NOOS 目标使用链接脚本控制入口、段地址与内存布局。
4. 链接配置来源：命令行参数、`package.json` 的 `link` 段、`CMakeLists.txt` 的构建规则。

``` text
ac main.y -o main.yo --target thumbv7em-noos-eabihf
alink main.yo libmotor.a startup.o -o motor.elf -nostdlib --ldflags "-T link.ld"
```

## 25.6 代码生成要求

1. 支持位置无关代码（PIC/PIE）开关；默认 PC 平台生成 PIE，NOOS 生成固定地址代码。
2. 重定位与符号可见性遵循目标平台约定。
3. 不生成 C++ 名称修饰符号、RTTI、虚表、构造函数表。
4. 调试信息使用 DWARF（Linux/macOS/NOOS）或 CodeView（Windows）。
5. 每个后端必须实现同一套运行时 ABI，包括对象头布局、调用约定、ARC 插入位置。

## 25.7 执行后端一致性

1. 建立跨后端语义测试集，同一份用例在全部原生后端执行并比对结果。
2. 测试范围必须覆盖：整数溢出、移位边界、浮点精度、Struct 布局、异常展开、ARC 释放顺序、接口分发、Ptr 访问、外部符号绑定。
3. 任一后端不得单独定义语言行为。

## 25.8 裁剪

MCU 与 NOOS 目标可关闭：

- 异常与展开信息。
- 反射与类型名称。
- 线程与线程池。
- 部分标准库模块。

关闭异常或线程时，必须同步关闭依赖它们的标准库模块。

关闭后必须保持剩余语义与其他后端一致。

# 26. C 语言互操作

## 26.1 互操作范围

| 方向 | 方式 |
| --- | --- |
| YI → C 函数 | `extern function`，链接期解析 |
| YI → C 全局变量 | `extern var`，直接访问符号 |
| C → YI 函数 | `export function` 生成 C 符号，C 侧直接调用 |
| C → YI 回调 | Callback 编译为 C 函数指针 |
| 链接 | C 静态库（`.a` / `.lib`）、ASM 目标文件 |
| 暂不支持 | 动态库、C++ |

## 26.2 运行时头文件

初代实现为 C，运行时以头文件形式提供给需要直接使用运行时能力的宿主：

``` text
yi.h          yi_config.h    yi_types.h     yi_object.h
yi_value.h    yi_string.h    yi_array.h     yi_map.h
yi_arc.h      yi_function.h  yi_class.h     yi_interface.h
yi_struct.h   yi_pointer.h   yi_module.h    yi_native.h
yi_exception.h yi_task.h     yi_event.h     yi_error.h
yi_allocator.h yi_debug.h
```

`export function` 生成的原生符号由编译器输出声明文件，C 侧直接 `#include` 后按普通 C 函数调用，无需运行期查找。

YI 自举后，运行时改由 YI 实现并以 C ABI 导出，头文件保持稳定。

## 26.3 extern 声明与符号解析

``` javascript
extern function floor(v: float64): float64
extern function malloc(size: uint): Ptr<void>
extern var errno: int32
```

1. `extern` 只生成符号引用与调用约定，不生成定义。
2. 符号名与 C 符号名一致，不做修饰；C 库导出的 `floor` 可直接声明使用。
3. 符号未定义时由链接器报错。
4. 支持通过 `as` 指定实际符号名，用于前缀或宏改名场景。
5. `extern` 声明必须带完整类型；不允许隐式推断。
6. `extern` 函数默认使用目标平台 C ABI，编译为 YIR 的 `callc`。

## 26.4 C 类型映射

| C 类型 | YI 类型 | 说明 |
| --- | --- | --- |
| `char` / `signed char` | `int8` | |
| `unsigned char` | `uint8` | |
| `short` | `int16` | |
| `unsigned short` | `uint16` | |
| `int` | `int32` | C 的 `int` 固定 32 位；YI 的 `int` 是平台字长，两者含义不同 |
| `unsigned int` | `uint32` | |
| `long` / `unsigned long` | 平台相关 | 按目标 ABI 显式选择 `int32` 或 `int64` |
| `long long` | `int64` | |
| `intptr_t` / `uintptr_t` | `int` / `uint` | 宽度天然一致 |
| `size_t` | `uint` | 宽度天然一致 |
| `ptrdiff_t` | `int` | 宽度天然一致 |
| `float` | `float32` | |
| `double` | `float64` | |
| `_Bool` | `bool` | C99 1 字节布尔 |
| `char *` | `Ptr<int8>` | 需要 NUL 结尾时由调用方保证 |
| `unsigned char *` | `Ptr<uint8>` | 二进制数据 |
| `void *` | `Ptr<void>` | 无类型指针 |
| `T *` | `Ptr<T>` | T 必须是 C 兼容类型 |
| 函数指针 | Callback | 见 26.7 |
| `struct` | Struct | 按 C ABI 布局，建议指针传递 |
| `union` | 不支持 | 使用字节数组加访问函数替代 |
| 位域 | 不支持 | 使用掩码访问 |
| `long double` | 不支持 | |
| `wchar_t` / `char16_t` | 不支持 | 统一使用 UTF-8 `char *` |
| 变参 `...` | 第一版不支持 | 用 C 包装函数转发 |

映射规则：

1. `int` / `uint` 与 `size_t` / `ptrdiff_t` / `intptr_t` 同宽，C 边界直接传递，不做截断或扩展。
2. C 的 `int` 是不随平台变化的 32 位类型，YI 侧必须写 `int32`；写成 `int` 在 64 位目标上会得到 64 位参数，属于类型错误，编译器应报错。
3. C 的 `long` 在 Windows 上是 32 位、在 Linux/macOS 上是 64 位，禁止用 `int` 直译，必须写 `int32` 或 `int64`。
4. `extern` 签名中出现 `int` / `uint` 时，C 侧对应 `intptr_t` / `uintptr_t`。
5. 仅 YI 内部使用的长度、索引、容量优先使用 `int` / `uint`，与指针宽度一致可避免转换。

## 26.5 Struct 与 Ptr

1. Struct 与 C Struct 共享布局，不进行字段转换。
2. Struct 按值传递仅在目标 ABI 明确时允许，推荐统一使用 `Ptr<Struct>`。
3. `sizeof`、`offsetof` 在编译期求值，可用于与 C 端 `_Static_assert` 对齐校验。
4. Ptr 直接映射为 C 指针，不携带运行期元数据。
5. Ptr 的所有权、有效期、可访问长度、是否可为空由 `extern` 声明所在模块的文档约定，运行时不做保证。

## 26.6 export 到 C

``` javascript
export function motor_start(speed: int32): int32 {
    return 0
}

export const MAX_SPEED: int32 = 3000
export var g_device_count: int32 = 0
```

C 侧使用：

``` c
extern int32_t motor_start(int32_t speed);
extern const int32_t MAX_SPEED;
extern int32_t g_device_count;
```

规则：

1. 导出符号使用 C ABI，无名称修饰。
2. 参数与返回值只能是 C 兼容类型：基础数值、`bool`、Enum、Struct、`Ptr<T>`、`Ptr<void>`、Callback。
3. `string`、`Vector`、`Map`、Class 等托管类型不得出现在导出签名中。
4. 导出函数内部不得让异常跨越 C 边界；未捕获异常必须终止进程并输出诊断信息。
5. 导出函数中创建的 ARC 对象必须在返回前处理完毕，不得把未释放的引用交给 C。
6. `export var` 导出的全局变量必须是 C 兼容类型，且不参与 ARC 管理。
7. C 侧多线程调用导出函数时，运行时必须已完成初始化。
8. `export function` 同时承担模块导出与 C 符号导出，两者是同一份签名；需要导出托管类型的 API 时，使用导出 Class 的静态方法或实例方法。
9. 导出符号默认全局可见；如需隐藏，使用编译器选项生成内部链接符号。

## 26.7 Callback 与 C 函数指针

``` javascript
alias callback function(int32): void

export function register_handler(cb: callback): void {
    device.on_event(cb)
}
```

1. Callback 编译为 `函数指针 + 上下文指针`，对 C 侧表现为标准函数指针加 `void *userdata`。
2. 无捕获 Lambda 与顶层函数可直接转换为 C 函数指针。
3. 有捕获的闭包必须由 YI 侧保存上下文，不得直接交给 C 长期保存。
4. C 侧在异步线程回调 YI 时，运行时负责线程上下文附加。

## 26.8 链接 C 静态库与 ASM

``` text
命令行：
ac main.y -o main.yo --target x86_64-linux-gnu
alink main.yo libmotor.a startup.o -o motor -lc -lm

构建脚本（初代 C）：
make -C build motor
```

1. C 静态库与 ASM 目标文件按标准链接流程处理，符号按 C ABI 解析。
2. ASM 目标文件可用于启动代码、中断向量与寄存器操作，语言层不提供内联汇编。
3. 需要 C 头文件对应声明时，使用 `abind` 从头文件生成 `extern` 声明块。
4. 链接阶段的库顺序、弱符号、`--gc-sections` 等由链接器参数控制。

## 26.9 明确不支持 C++

1. 不解析 C++ 名称修饰（mangled）符号。
2. 不支持 C++ 类、模板、命名空间、运算符重载、引用、RAII 与析构。
3. 不支持 C++ 异常跨越边界，不生成 C++ 异常表与 RTTI。
4. 不与 `std::string`、`std::vector` 等类型互操作。
5. 如必须使用 C++ 库，需在 C++ 侧额外编写 `extern "C"` 包装层，按 C ABI 暴露。

## 26.10 外部符号解析

`extern` 符号由链接器解析：

1. 编译期把 `extern` 符号写入目标文件的未定义符号表，并记录签名元数据。
2. 链接期由链接器在 C 静态库、ASM 目标文件或系统库中解析符号。
3. 签名不匹配无法在链接期发现，由 `abind` 生成的声明保证类型一致。
4. 缺失符号产生链接错误，不存在“运行期才发现缺依赖”的情况。

# 27. 安全与执行限制

## 27.1 资源限制

运行时接受一组限额配置：

| 限额 | 说明 |
| --- | --- |
| `max_heap_size` | 最大堆字节数 |
| `max_string_size` | 单个字符串最大长度 |
| `max_array_size` | 单个数组最大元素数 |
| `max_objects` | 最大对象数量 |
| `max_call_depth` | 最大调用深度 |
| `max_tasks` | 最大任务数 |
| `max_event_queue` | 最大事件队列长度 |


限额在运行时初始化时传入，超出即抛 `RuntimeError` 或拒绝加载。

## 27.2 安全机制

1. 数组访问边界检查（编译期插入，可在 `unsafe` 中关闭）。
2. Map 类型检查。
3. 函数参数数量与类型检查（编译期完成，跨 C 边界由 `extern` 声明保证）。
4. 空指针检查。
5. Struct 布局验证（编译期 `sizeof` / `offsetof` 静态断言）。
6. 整数溢出检查。
7. 递归深度与栈深度限制。
8. 任务数量限制。
9. 异常传播保护。
10. 导出符号的类型约束（26.6）。
11. 链接时符号白名单与库路径校验。
12. 发布产物签名验证（可执行文件与 `.yar` 发行库）。
13. **YIR 校验**：编译器在 YIR 阶段执行结构校验（SSA 合法性、类型一致性、表索引范围），校验失败即终止编译。
14. **外部符号校验**：链接期缺符号或重复定义即报错，不生成可执行文件。
15. **静态栈深度分析**：编译期估算每个函数的栈用量，超过目标阈值报错，避免运行期栈溢出。

说明：外部代码的合法性由链接阶段符号解析与产物签名保证；编译器必须拒绝生成未通过 YIR 校验的产物。

# 28. 工具链与调试

## 28.1 工具清单

| 工具 | 命令 | 功能 |
| --- | --- | --- |
| 编译器 | `ac` | 编译 `.y`，输出目标文件 `.yo` 或直接链接出可执行文件 |
| 链接器驱动 | `alink` | 链接 YI 目标文件、C 静态库、ASM 目标文件 |
| 查看器 | `adump` | 查看 YIR、目标代码与符号表 |
| 调试器 | `adebug` | 原生模式的断点、单步、变量查看 |
| 格式化 | `afmt` | 代码格式化 |
| 检查器 | `alint` | 静态检查、循环引用检查 |
| 测试器 | `atest` | 单元测试 |
| 绑定生成 | `abind` | 由 C 头文件生成 `extern` 声明与绑定注册代码 |
| 打包器 | `apack` | 打包 `.yar` 发行库 |
| 性能分析 | `aprof` | CPU、内存、引用计数分析 |
| 文档工具 | `adoc` | API 文档生成 |

常用命令：

``` text
ac app.y -o app.yo --target x86_64-linux-gnu     # 编译为目标文件
alink app.yo libmotor.a -o app                   # 链接为可执行文件
ac app.y --target x86_64-linux-gnu -o app        # 一步编译并链接
ac app.y --emit=yir                              # 仅输出 YIR 文本，用于调试
```

REPL 暂不提供；需要交互式验证时使用 `atest`。

## 28.2 单元测试

``` javascript
test "addition" {
    let result = add(10, 20)
    assert(result == 30)
}

test "motor speed" {
    var motor = new Motor()
    motor.speed = 1000

    assert(motor.speed == 1000)
}
```

提供 `test`、`beforeEach`、`afterEach`、`assert`、`assertEqual`、`assertNotEqual`、`assertThrows`。

## 28.3 调试能力

源码级断点、单步执行、单步跳过、单步进入、局部变量查看、调用栈查看、Task 状态查看、引用计数与弱引用状态查看、循环引用检测、异常堆栈、C 调用栈混合回溯。

调试信息为标准格式：Linux / macOS / NOOS 使用 DWARF，Windows 使用 CodeView，可直接被 `gdb`、`lldb`、WinDbg 读取。

# 29. 编译器工程结构

``` text
yi/
├── CMakeLists.txt
│
├── include/
│   ├── yi.h
│   ├── yi_config.h
│   ├── yi_types.h
│   ├── yi_object.h
│   ├── yi_value.h
│   ├── yi_string.h
│   ├── yi_array.h
│   ├── yi_map.h
│   ├── yi_arc.h
│   ├── yi_function.h
│   ├── yi_class.h
│   ├── yi_interface.h
│   ├── yi_struct.h
│   ├── yi_pointer.h
│   ├── yi_module.h
│   ├── yi_native.h
│   ├── yi_exception.h
│   ├── yi_task.h
│   ├── yi_event.h
│   ├── yi_error.h
│   ├── yi_allocator.h
│   └── yi_debug.h
│
├── src/
│   ├── common/
│   ├── lexer/
│   ├── parser/
│   ├── ast/
│   ├── semantic/
│   ├── typecheck/
│   ├── hir/
│   ├── ir/
│   │   ├── yir/
│   │   ├── lir/
│   │   ├── builder/
│   │   └── passes/
│   ├── codegen/
│   │   ├── arm/
│   │   ├── arm64/
│   │   ├── x86/
│   │   ├── x64/
│   │   ├── riscv/
│   │   └── common/
│   ├── yir/
│   │   └── verify/
│   ├── asm/
│   ├── obj/
│   │   ├── elf/
│   │   ├── coff/
│   │   └── macho/
│   ├── linker/
│   └── runtime/
│       ├── object/
│       ├── type/
│       ├── boxing/
│       ├── string/
│       ├── collection/
│       ├── memory/
│       ├── arc/
│       ├── exception/
│       ├── startup/
│       ├── task/
│       ├── event/
│       ├── module/
│       └── native/
│
├── libs/
│   ├── core/
│   ├── math/
│   ├── time/
│   ├── os/
│   ├── io/
│   ├── file/
│   ├── net/
│   ├── http/
│   ├── mqtt/
│   ├── crypto/
│   ├── json/
│   ├── log/
│   ├── flag/
│   ├── sync/
│   ├── event/
│   └── device/
│
├── ports/
│   ├── baremetal/
│   ├── freertos/
│   ├── linux/
│   ├── windows/
│   ├── macos/
│   ├── arm/
│   ├── arm64/
│   ├── x86/
│   ├── x64/
│   └── riscv/
│
├── packages/
├── examples/
├── tests/
│   ├── lexer/
│   ├── parser/
│   ├── semantic/
│   ├── ir/
│   ├── yir/
│   ├── codegen/
│   ├── runtime/
│   └── compatibility/
│
├── benchmarks/
├── tools/
│   ├── ac/
│   ├── alink/
│   ├── adump/
│   ├── adebug/
│   ├── afmt/
│   ├── alint/
│   ├── atest/
│   ├── abind/
│   ├── apack/
│   ├── aprof/
│   └── adoc/
│
└── bootstrap/
    ├── c/           # 第一阶段：C 实现，作为引导编译器
    └── selfhost/    # 第二、三阶段：YI 实现的编译器与运行时核心
```

目录说明：

1. 第一阶段全部代码位于 `src/`、`include/` 与 `tools/`，用 C 编写，`CMakeLists.txt` 驱动构建。
2. 第二阶段把前端与编译器迁移到 `bootstrap/selfhost/`，用 YI 编写，C 版作为引导编译器保留在 `bootstrap/c/`。
3. 第三阶段把运行时核心与代码生成后端也迁入 `bootstrap/selfhost/`。
4. 自举完成后，`tools/` 下的工具可以由 YI 编译生成，不再依赖 C 工具链。

# 30. 开发路线

## 30.1 第一阶段：C 实现编译器

| 阶段 | 内容 |
| --- | --- |
| P0 | Lexer、Token、Parser、AST |
| P1 | 基础类型、变量（`var` / `let`）、表达式、运算符 |
| P2 | if、for、while、switch、Range |
| P3 | Function、Alias、Callback、Lambda、闭包 |
| P4 | Vector、Map、Buffer、String |
| P5 | Struct、Enum、Ptr |
| P6 | HIR / YIR 与类型检查 |
| P7 | YIR 校验（类型、SSA 形式、支配关系） |
| P8 | LIR、寄存器分配与指令选择（先 x64） |
| P9 | 目标文件生成、外部符号与导出表 |
| P10 | Class、Object、继承、属性访问器、ARC |
| P11 | Interface、泛型、接口表分发 |
| P12 | 异常、Task、Async、Event |
| P13 | x64 后端联调、ELF 输出、C 静态库链接 |
| P14 | arm64 与 arm 原生后端、COFF / PE 输出 |
| P15 | riscv、x86 原生后端 |
| P16 | 标准库（22 章全部模块）、调试器、优化 pass |

P0 ~ P9 应形成一个能输出 x64 目标文件并链接 C 静态库的最小可用版本；P10 之后补齐对象系统与异常，P14 起扩展其余 CPU 后端。

## 30.2 第二阶段：YI 自举编译

| 阶段 | 内容 |
| --- | --- |
| S0 | 用 YI 重写 Lexer、Parser、AST，与 C 版逐项比对 |
| S1 | 用 YI 重写语义检查与类型推导 |
| S2 | 用 YI 重写 YIR 构建与优化 pass |
| S3 | 用 YI 重写 YIR 校验与 LIR 降级 |
| S4 | 用 YI 重写原生后端（先 x64） |
| S5 | 自举闭环：YI 编译器编译自身源码，产物与 C 版一致 |
| S6 | 用 YI 重写标准库与工具链 |

完成标准：

1. YI 编译器可以编译自身全部源码。
2. 自举产物通过 25.7 一致性测试，与 C 版逐项一致。
3. 使用自举编译器与 C 版编译器生成的产物通过同一套一致性测试。

## 30.3 第三阶段：YI 实现运行时与后端

| 阶段 | 内容 |
| --- | --- |
| T0 | 用 YI 重写运行时核心：对象模型与 ARC |
| T1 | 用 YI 重写异常展开、Task 与事件循环 |
| T2 | 用 YI 重写代码生成后端（先 x64） |
| T3 | 用 YI 重写目标文件生成与链接驱动 |
| T4 | 用 YI 重写标准库与工具链 |
| T5 | C 版运行时退役，仅保留平台底层适配 |

完成标准：

1. `ac` 与运行时全部由 YI 实现，C 代码只负责系统调用、内存与线程。
2. 自举后的编译器可编译自身与标准库，产物语义与 C 版一致。
3. 三阶段之间的 YIR 语义与运行时 ABI 保持不变。


# 31. 语言语义约定

| 项目 | 规则 |
| --- | --- |
| 整数溢出 | 默认检查并抛异常，提供显式 Wrap |
| int / uint | 等于目标平台字长（32 或 64 位），等价 `intptr_t` / `uintptr_t` |
| 固定宽度整数 | `int8/16/32/64` 与 `uint8/16/32/64`，跨平台语义不变 |
| 浮点数 | IEEE 754 |
| 字符串 | UTF-8，不可变 |
| 数组 | 动态 `Vector` 与固定数组 `T[N]` 分离 |
| Struct | 值语义 |
| Class | 引用语义 |
| Object | 所有 Class 的根类，只表示对象体系 |
| 函数重载 | 按参数签名解析 |
| 函数返回 | 必须符合声明类型 |
| nil | 只能赋给引用类型 |
| Interface | 接口表分发 |
| 泛型 | 编译期单态化 |
| Class 继承 | 单继承 |
| Interface 继承 | 多接口聚合 |
| 异常 | 类型匹配 + 向上传播 |
| Task | 协作式并发（PC 上可跨线程） |
| 内存管理 | ARC 引用计数，禁止循环引用 |
| Ptr | 非托管指针 |
| 变量声明 | `var` 与 `let` 等价 |
| 默认执行 | AOT 原生编译，直接生成机器码 |
| 产物 | 标准 ELF / PE / Mach-O 可执行文件或目标文件 |
| 中间表示 | YIR 是唯一中间表示，HIR / YIR / LIR 均仅在编译期存在 |
| YIR 校验 | 编译期校验，未通过不得生成代码 |
| 外部符号 | 链接期解析 |
| 执行后端 | 各原生后端统一语义与统一运行时 ABI |
| 解释器 | 不提供 |
| JIT | 不提供 |

需要特别坚持的五点：

1. `any` 与 `Object` 不混用：`any` 可存任意值，`Object` 只表示 Class 实例。
2. Struct 保持纯数据、固定布局与值语义，不增加 ARC 托管字段、动态成员或继承。
3. Interface 是行为契约，不是对象继承；一个 Class 可满足多个 Interface，但只有一个父类。
4. 各原生后端不能只要求结果一致，还必须保证异常、溢出、浮点、引用计数、指针和任务调度语义一致。
5. YIR 是唯一中间表示：新增语言特性必须同时落地 YIR 表示、LIR 降级与全部原生后端。

# 32. 核心语法综合示例

``` javascript
import device from "device"
import math from "math"
import log from "log"

// 链接期解析的外部 C 符号
extern function floor(v: float64): float64
extern function memset(dst: Ptr<uint8>, value: int32, size: uint): Ptr<uint8>

alias callback function(int): void
alias DeviceId uint32

// 供 C 侧直接调用的导出函数
export function yi_motor_speed(motor_id: int32): int32 {
    return 0
}

interface Reader {
    read(): int
}

interface Writer {
    write(value: int): void
}

interface Closer {
    close(): void
}

interface ReadWriteCloser {
    Reader
    Writer
    Closer
}

enum DeviceStatus: uint8 {
    STOPPED = 0
    RUNNING = 1
    ERROR = 2
}

struct MotorConfig {
    speed: int32 = 0
    acceleration: int32 = 0
    mode: uint8 = 0
}

class Device {
    public var id: DeviceId = 0
    protected var status: int = 0

    init(id: DeviceId = 0) {
        this.id = id
    }

    start(): void {
        print("device start")
    }

    dispose(): void {
    }
}

class Motor extends Device {
    private var _speed: int = 0

    weak var parent: Device = nil

    get speed(): int {
        return this._speed
    }

    set speed(value: int) {
        if value < 0 || value > 5000 {
            throw new RangeError("invalid speed")
        }

        this._speed = value
    }

    init(id: DeviceId = 0, speed: int = 0) {
        super.init(id)
        this._speed = speed
    }

    override start(): void {
        print("motor start")
    }

    read(): int {
        return this._speed
    }

    write(value: int): void {
        this.speed = value
    }

    close(): void {
        this._speed = 0
    }

    deinit {
        this.dispose()
    }
}

function control<T: Reader + Writer>(target: T): void {
    var value = target.read()
    target.write(value)
}

async function drive(motor: Motor): int {
    motor.start()

    await Timer.sleep(100)

    var index = 0

    for i in 0..=3 {
        index = i
    }

    return index
}

function describe(status: DeviceStatus): string {
    var text = "unknown"

    switch status {
        case DeviceStatus.STOPPED:
            text = "stopped"
            break

        case DeviceStatus.RUNNING:
            text = "running"
            break

        default:
            break
    }

    return text
}

function handleCommand(command: string): bool {
    switch command {
        case "start", "run":
            log.info("start")
            return true

        case "stop":
            log.info("stop")
            return true

        default:
            log.warn("unknown command: " + command)
            return false
    }
}

async function main(): void {
    var motor = new Motor(1, 1000)

    motor.speed = 1200
    motor.start()

    let values: Vector<int> = [1, 2, 3]
    let users: Map<string, int> = {"tom": 18}
    var ids: Set<int> = Set.from([1, 2, 3])
    var buffer: Buffer = new Buffer()

    buffer.writeUint8(0x12)

    for key, value in users {
        print(key, value)
    }

    var total = values.reduce((sum: int, x: int): int => sum + x, 0)

    let config: MotorConfig

    config.speed = 1000

    let ptr: Ptr<MotorConfig> = &config

    ptr->acceleration = 500

    unsafe {
        *(&config.speed) = 2000
    }

    // 调用外部 C 库函数
    let base = floor((float64)total)
    let ok: Ptr<uint8> = memset(&config.mode, 0, (uint)1)

    var cb: callback = function(value: int): void {
        print(value)
    }

    cb((int)base)

    if motor is Device {
        print("device")
    }

    using file = File.open("config.json") {
        print(file.readAll())
    }

    var task: Task<int> = run drive(motor)

    var status = DeviceStatus.RUNNING

    print(describe(status))

    try {
        var result = await task
        print(result)
    } catch (e: TimeoutError) {
        print("timeout")
    } finally {
        motor.dispose()
    }
}
```

要点：

- Interface 与 Class 的成员声明都不写 `function`。
- Class 使用 `init` 构造，使用 `dispose` 与 `using` 做确定性释放。
- Interface 通过聚合组合能力，Class 只保留单继承。
- 泛型约束使用 Interface 的 `+` 组合。
- Struct 提供固定布局，Ptr 访问底层内存，`unsafe` 标记危险操作。
- `var` 与 `let` 等价，可混用。
- `extern` 声明的 C 函数在链接期解析符号。
- `export` 的函数生成标准 C 符号，可被 C 代码直接调用。
- 编译产物为 ELF / PE 可执行文件，或 `.yo` 目标文件与 `.yar` 发行库。
- Task、`await`、`switch`（含字符串分支）、Range、集合方法为日常写法。
- 入口 `main` 允许声明为 `async`，运行时以任务形式启动并驱动事件循环。
- 反向引用使用 `weak`，对象在引用计数归零时由 `deinit` 释放，禁止出现强引用环。

# 33. 设计原则总结

1. 变量声明支持 `var` 与 `let`，两者等价；常量使用 `const`。
2. 数值转换使用 `(type)value`，引用转换使用 `as`，类型判断使用 `is`。
3. 指针类型统一使用 `Ptr<T>`，指针为非托管内存访问机制。
4. 函数类型通过 `alias` 定义命名 Callback。
5. Interface 成员与 Class 成员声明都不写 `function`。
6. Class 只支持单继承，所有 Class 默认继承 `Object`，构造方法为 `init`。
7. Interface 支持多接口聚合，采用隐式实现，不含默认方法与实例字段。
8. 泛型约束统一使用 Interface，采用编译期单态化。
9. Struct 使用 `字段名: 类型` 声明，只允许固定宽度数值、固定数组和嵌套 Struct，保持值语义。
10. 动态集合统一使用 `Vector`、`Map`、`List`、`Set`、`Buffer`。
11. Error 是异常体系基类，支持错误码、消息与 `cause` 链。
12. Event 是事件数据基类，事件总线独立实现。
13. Number、Math、Date、JSON 为静态工具类。
14. nil 只能赋给引用类型，空值安全通过 `?.` 与 `??` 完成。
15. 内存管理采用与 Swift 一致的 ARC 引用计数，引用归零立即析构，不使用 GC。
16. 禁止循环引用：双向关系必须有一侧使用 `weak`，事件订阅必须显式取消。
17. YIR 是唯一中间表示，不提供字节码，也不分发任何中间表示格式。
18. 执行方式是唯一的：AOT 原生编译，不存在解释执行分支。
19. 所有后端都从同一份 YIR 降级到 LIR 与机器码，禁止后端各自补语义。
20. YIR 校验在编译期完成，`unsafe` 不能绕过编译期类型检查与运行时内存保护。
21. 外部能力通过标准库、C 静态库与 ASM 目标文件提供，AI 能力不属于语言核心。
22. 明确不支持 C++，C++ 库必须通过 `extern "C"` 包装层接入。
23. 初代用 C 实现：第一步用 C 落地编译器与运行时，第二步用 YI 自举编译，第三步用 YI 实现运行时核心与代码生成后端。
24. 自举过程不得改变 YIR 格式与运行时 ABI，否则新旧产物无法互操作。

分层边界：

- Language Core：语法、类型系统、函数、泛型、Struct、Class、Interface、Ptr、Enum、异常、模块、`extern` / `export`。
- 编译器：前端、HIR / YIR / LIR、优化、YIR 校验、五个原生代码生成后端、目标文件生成、链接驱动。
- 运行时库：对象模型、ARC、Allocator、异常展开、符号绑定、Task、Event、启动桩。
- Standard Library：core、math、time、os、io、file、net、http、mqtt、crypto、json、log、flag、sync、event、device。
- 实现阶段：C（初代）→ YI（自举编译）→ YI（自举运行时与后端）。

Class 继承、Interface 聚合与泛型约束职责分离：

- Class 继承负责对象状态与代码复用。
- Interface 负责行为契约与组合。
- 泛型通过 Interface 描述类型能力。

这样既能获得接口组合能力，又能避免多重 Class 继承带来的对象布局、构造顺序与方法冲突问题。
