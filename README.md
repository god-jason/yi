# YI Language 编译器（自举工程）

本仓库是 YI 语言的自举编译器工程：

| 目录 | 内容 | 产物 |
| --- | --- | --- |
| `bootstrap/` | 初代编译器（C 实现，stage-0） | `bootstrap/bs-yi.exe`（自带 C 运行时 `libyirt.a`） |
| `compiler/` | **正式编译器（YI 语言实现，自带 x86-64 后端）** | `build/yi.exe`，可自举 |
| `modules/runtime/` | **内置类型运行时（YI 实现）**：Array/Map/List/Set/Buffer/Bytes/Event/Error 等 | 随用户程序一起编译，不单独链接 |
| `modules/` | YI 标准库（YI 实现，Windows 优先） | `.yo` 目标文件 |
| `examples/` | 示例与测试程序（YI 实现） | 可执行文件 |

设计依据：[docs/YI语言设计文档v1.0.md](docs/YI语言设计文档v1.0.md)。

## 一、自举链（bootstrap chain）

`yi` 完全用 YI 语言写，**不依赖初代编译器的 C 运行时，也不依赖外部汇编器/链接器**：
它自己做词法、语法、语义分析、x86-64 机器码编码（COFF 目标文件）与 PE 映像链接；
内置类型（Array/Map/List/Set/Buffer/Bytes/Event/Error、字符串、打印、测试运行器）
由 `modules/runtime/*.y` 以 YI 代码实现，与用户程序编进同一个目标文件 —— 不再链接
`bootstrap/libyirt.a`。初代编译器只在**构建** `yi` 时用作 stage-0。

```bash
# stage-0：构建初代编译器（C 实现）
xmake -P bootstrap

# stage-1：用初代编译器编译 YI 写的正式编译器
./bootstrap/bs-yi.exe compiler/yi.y compiler/source.y compiler/diag.y \
    compiler/target.y compiler/token.y compiler/lexer.y compiler/parser.y \
    compiler/sema.y compiler/codegen.y compiler/platform.y compiler/backend.y \
    compiler/coff.y compiler/x64asm.y compiler/pe.y \
    -o build/yi.exe

# stage-2：正式编译器编译自身（自举验证）
./build/yi.exe compiler/yi.y ... compiler/coff.y compiler/x64asm.y compiler/pe.y \
    -o build/yi-self.exe

# stage-3：自举产物再次编译自身，产物与 stage-2 字节一致（不动点）
./build/yi-self.exe compiler/yi.y ... -o build/yi-self2.exe
```

实测：stage-2 与 stage-3 产物均为 798,208 字节，自举已收敛；全过程只调用 `yi` 自己。
（`yi` 编译任何程序时都会自动并入 `modules/runtime/` 下的运行时源码，见第二节。）

## 二、正式编译器 `yi` 的管线

```
源文件收集（平台后缀 + 运行时源码）→ 词法 → 语法（完整 AST）→ 语义（类型/布局/虚表/接口表）
→ 机器码编码（自带汇编器，直接写 COFF 目标文件）
→ 自带链接器（合并节 + 导入表 → PE32+ 可执行文件）
```

Windows x86-64 目标**不再调用 `gcc`**：汇编与链接都由 YI 代码完成。

| 文件 | 职责 |
| --- | --- |
| [compiler/yi.y](compiler/yi.y) | 命令行、源文件收集、管线编排、汇编/链接驱动 |
| [compiler/lexer.y](compiler/lexer.y) | 词法器（注释/转义/0x/浮点/区间/运算符） |
| [compiler/parser.y](compiler/parser.y) | AST + 递归下降解析（表达式优先级、语句、类/接口/枚举成员） |
| [compiler/sema.y](compiler/sema.y) | 类型系统、符号表、类布局（字段偏移/虚表槽/接口表）、内置函数 |
| [compiler/codegen.y](compiler/codegen.y) | 指令无关的代码生成（Win64 ABI、装箱、虚调用、接口派发、数据段） |
| [compiler/backend.y](compiler/backend.y) | `AsmBackend` 接口 + x86-64 / x86-32 / arm64 / armv7 / riscv64 五个指令后端 |
| [compiler/platform.y](compiler/platform.y) | `Platform` 接口 + Windows / Linux / Darwin 三个平台实现 |
| [compiler/x64asm.y](compiler/x64asm.y) | **自带汇编器**：把汇编文本编码成 x86-64 机器码（两遍式，标签/重定位） |
| [compiler/coff.y](compiler/coff.y) | **COFF 读写**：目标文件写出（节/符号/重定位/字符串表）与读入 |
| [compiler/pe.y](compiler/pe.y) | **自带链接器**：符号解析、重定位、导入表、PE32+ 输出 |
| [modules/runtime/rt_core.y](modules/runtime/rt_core.y) | 运行时核心（YI）：分配、输出、字符串、装箱、对象模型、打印、panic/assert、测试运行器、启动 |
| [modules/runtime/rt_coll.y](modules/runtime/rt_coll.y) | 集合与对象类型（YI）：Array / Map / Set / Buffer / Bytes / Error / Event |
| [modules/runtime/rt_sys.y](modules/runtime/rt_sys.y) | 系统与数学（YI）：File / os / time / math / number（经 `extern function` 绑定 msvcrt、kernel32） |
| [compiler/target.y](compiler/target.y) | 目标矩阵与 ABI 描述（架构 × 系统） |
| [compiler/diag.y](compiler/diag.y) / [token.y](compiler/token.y) / [source.y](compiler/source.y) | 诊断、词法单元、源文件 |

### 自带汇编器与链接器

```
汇编文本（受限 GAS 子集） --x64asm.y--> 机器码字节 + 待定符号
        --coff.y--> COFF 目标文件（.text/.rdata/.data + 符号表 + 重定位）
        --pe.y--> 读 COFF（用户代码 + 运行时 YI 代码已在同一目标文件内）
                   / 应用 REL32·ADDR64·ADDR32NB 重定位（保留字节内加数）
                   / 合并节并分配 RVA / 生成导入目录（ILT+IAT+hint/name）
                   / 入口桩：先调 .ctors、再调 main、最后 ExitProcess
                   / 写 DOS 头 + PE 头 + 节表 + 节数据 --> .exe
```

- 符号导入按 `__imp_X`（IAT 槽地址）与 `X`（`jmp [IAT]` 形参）两种形态自动生成，
  DLL 按名字归类（`kernel32.dll` / `msvcrt.dll`），不需要解析导入库对象；
  导入顺序按目标文件重定位扫描顺序固定，因此构建结果可复现（自举不动点）。
- 运行时只依赖 msvcrt/kernel32 的真实导出（`malloc/free/memcpy/fopen/fread/...`、
  `WriteFile/GetStdHandle/Sleep/...`）；整数与浮点格式化、`%g` 风格输出、
  参数解析（`GetCommandLineA`）都由 YI 运行时自行实现。
- 入口桩从 `GetCommandLineA` 解析命令行（`rt_args`），因此 `os.argc/os.argv` 可用。
- 目标文件/PE 可用 `objdump` 校验（`objdump -h/-d/-r` 均能正确解析）。

### 接口抽象设计

代码生成器只面向"栈槽 + 抽象操作"，机器相关差异全部收敛到两个接口：

```
interface AsmBackend {            // 指令集 / 寄存器 / 调用约定 / 数据段指令
    prologue/epilogue             //   帧建立与恢复
    spillArg/loadStackArg         //   形参落槽（寄存器或栈实参）
    arithW/arithD/divW/negW/...   //   算术
    setCmpW/setCmpD/brCmpW/...    //   比较与条件跳转
    placeArgs/endArgs/call/...    //   调用编排（Win64/SysV/AAPCS/LP64/cdecl）
    vcallSlot/callSlotOfTab       //   虚表与接口表间接调用
    loadFld/storeFld/addrOf/...   //   对象字段与取址
    sText/sRo/sData/emitWord/...  //   数据段
}
interface Platform {              // 目标文件格式与工具链
    sym/osName/exeSuffix          //   符号装饰（Mach-O 前导下划线）、可执行后缀
    sectionText/sectionRo/...     //   段名
    assembleCmd/linkCmd           //   交叉工具链命令
    runtimeLibs/localToolchain    //   运行时库候选与可用性
}
```

`Cg`（codegen.y）通过接口完成"AST → 抽象操作"的一次翻译，因此 5 个架构 × 3 个系统
共用同一套语义与流程；新增架构只需实现 `AsmBackend`，新增系统只需实现 `Platform`。

代码生成策略：

- 所有值占 8 字节栈槽（int / 指针 / 双精度位模式），表达式结果写入临时槽；
- 调用遵循 Win64：整数 `rcx/rdx/r8/r9`，浮点 `xmm0-3`，第 5 个起入栈；
- 对象 = 24 字节头（type/rc/flags）+ 字段；类型描述符、vtable、接口表在 `.data` 生成；
- 虚调用查 vtable，接口调用查 `yi_itab`，`new` 先写字段默认值再调用 `init`；
- 暂不插入 `retain/release`（对象生命周期交给运行时，暂不回收）。

## 三、用法

```bash
./build/yi.exe examples/hello.y -o build/hello.exe    # 自带汇编 + 自带链接
./build/yi.exe --list-targets
./build/yi.exe --emit=tokens examples/hello.y
./build/yi.exe --emit=ast    examples/collections.y
./build/yi.exe --emit=asm    examples/hello.y -o build/hello   # 输出 .s
./build/yi.exe --emit=obj    examples/hello.y -o build/hello   # 输出 COFF .o
./build/yi.exe --emit=check  --target=x64-linux examples/unixdemo.y
./build/yi.exe --lib modules/log/log.y -o build/log.yo
./build/yi.exe --test examples/platform.y -o build/platform_test.exe
./build/yi.exe -v --keep examples/calc.y -o build/calc.exe
```

## 四、目标矩阵与验证程度

| 架构 | 后端实现 | windows | linux | darwin |
| --- | --- | --- | --- | --- |
| x64 | `X64Backend`（Win64 / SysV） | **自带汇编 + 自带链接，实测运行** | 生成汇编 | 生成汇编 |
| x86 | `X86Backend`（i386 cdecl，32 位字长） | 生成汇编 + `gcc -m32` 汇编通过 | 生成汇编 | 不适用（无 i386 macOS） |
| arm64 | `Arm64Backend`（AAPCS64 / Win-ARM64） | 生成汇编 | 生成汇编 | 生成汇编 |
| arm | `ArmBackend`（AAPCS + VFP） | 生成汇编 | 生成汇编 | 生成汇编 |
| riscv | `RiscvBackend`（RV64GC / LP64） | 生成汇编 | 生成汇编 | 生成汇编 |

- **实测可运行**：`x86_64-windows-gnu`（完全不调用 gcc：自带汇编器出 COFF、自带链接器出 PE，
  运行全部示例、`--test` 与自举不动点）。
- **汇编已校验**：`x86-windows`（`gcc -m32 -c` 通过，缺 32 位运行时故不链接）。
- **已实现但本机无法校验**：arm64 / arm / riscv 与 linux / darwin —— 本机没有对应
  交叉工具链与目标版运行时；`yi` 会生成 `.s` 并明确提示缺什么，不会假装成功。
- 32 位目标约定：`int` / 指针按 4 字节处理，对象头 20 字节（`Sema` 按目标字长计算布局）。

## 五、Go 风格平台后缀

| 文件 | 参与条件 |
| --- | --- |
| `xxx.y` | 始终参与 |
| `xxx_windows.y` | 目标 OS = windows |
| `xxx_linux.y` | 目标 OS = linux |
| `xxx_darwin.y` | 目标 OS = darwin |
| `xxx_unix.y` | 目标 OS = linux 或 darwin |
| `xxx_test.y` | 仅 `--test` |

规则对入口文件与每个显式列出的源文件都生效，所以 `modules/fs/path.y` 会自动带上
`path_windows.y`。`test "名字" { ... }` 块由测试运行器依次执行。

## 六、标准库 `modules/`（Windows 优先）

| 文件 | 内容 |
| --- | --- |
| `core/string_ext.y` | `str_repeat/padLeft/padRight/isDigit/isAlpha/trimLeft/trimRight/count/splitTo/join/reverse/hex` |
| `core/array_ext.y` | `arr_sum/max/min/average/joinInts/containsStr/indexOfStr/reversedInts/sortedInts/countInRange` |
| `math/math_ext.y` | `math_isEven/isOdd/absInt/gcd/lcm/ipow/clampInt/scale/roundTo/isPrime` |
| `time/time_ext.y` | `time_nowMs/elapsedMs/formatNow/formatMs/sleepMs/durationText` |
| `log/log.y` | `LogLevel` + `Logger`（分级输出、历史、级别过滤） |
| `fs/path.y` | 路径工具；平台实现 `path_windows.y / path_linux.y / path_darwin.y` |
| `fs/file_ext.y` | `file_readOr/lineCount/readLines/writeLines/copy/ensureDir` |
| `os/os_info.y` | 系统信息；平台实现 `os_info_windows.y / os_info_linux.y / os_info_darwin.y` |
| `testing/testing.y` | `TestRun`：`expectTrue/expectFalse/expectInt/expectStr/expectContains/report` |
| `runtime/rt_core.y` | 运行时核心：`rt_alloc`、输出（`WriteFile`）、字符串全套、装箱、对象模型、`print`、`panic/assert`、测试运行器、启动与 `rt_args` |
| `runtime/rt_coll.y` | 内置类型：Array(2) / Map(3) / Set(4) / Buffer(5) / Bytes(6) / Error(8) / Event(9)（List 复用 Array） |
| `runtime/rt_sys.y` | `File` / `os` / `time` / `math` / `number` 的运行时实现（`extern function` 绑定 msvcrt、kernel32） |

### 内置类型运行时（`modules/runtime/`）

正式编译器不再链接 `bootstrap/libyirt.a`：`yi` 在收集源文件时自动追加
`modules/runtime/rt_core.y`、`rt_coll.y`、`rt_sys.y`（输入里已包含 `modules/runtime/`
则跳过），于是内置类型的实现与用户程序编进同一个 COFF 目标文件。

- 统一对象布局：`kind`(24) / `len`(32) / `cap`(40) / `data`(48) / `aux`(56) / `aux2`(64)，
  头 24 字节为 `type/rc/flags`；装箱值 `{tag, payload}` 16 字节
  （tag：0 nil、1 bool、2 int、3 uint、4 float、5 obj）。
- 种类表：1 字符串、2 Array、3 Map、4 Set、5 Buffer、6 Bytes、7 File、8 Error、9 Event。
- 词法/语法层的集合语义不变（`new Array<T>()`、`m[k]`、`for in` 等），
  生成的符号从 `yi_xxx` 映射到 `_YI_F_rt_xxx`（`Cg.rt()`）。
- 运行时函数名以 `rt_` 开头的直接对应 YI 函数；其余 `yi_xxx` 映射为 `_YI_F_rt_xxx`。
- 运行时侧的 `extern function` 声明（如 `WriteFile`、`malloc`、`fopen`、`_localtime64`）
  由链接器按 DLL 导入解析；`Memory.load/store/load8/store8/f64Bits/bitsF64` 是
  codegen 直接编码的裸内存原语。

## 七、示例 `examples/`

| 文件 | 说明 |
| --- | --- |
| `hello.y` | 最小示例 |
| `calc.y` | 递归下降表达式求值器（词法 + 语法 + 求值，OOP） |
| `collections.y` | 接口数组分发、继承与 override、Map/Set、ARC |
| `platform.y` + `platform_{windows,linux,darwin,test}.y` | 平台后缀与 `--test` |
| `unixdemo.y` + `unixdemo_unix.y` | `_unix` 后缀 |
| `stdlib_demo.y` | 标准库综合示例（日志/字符串/数组/数学/路径/文件/时间/测试） |

## 八、`yi` 支持的语言子集

已支持：`var/let/const`、`function`、`class`（字段、`init`、方法、`override`、
`super.init`、静态方法、`get/set` 解析）、`interface`（隐式实现、接口表派发）、
`enum`（显式与自增值）、完整表达式（算术/比较/逻辑/位运算含 `<<` `>>`/三元/强转/成员/
下标/调用/`new`/数组与映射字面量）、`if/else`、`while`、C 风格 `for`、`for in`（Range/
Array/Set/Map/string）、`break/continue/return`、`test "..."`、`print/assert/panic`、
`Math/Number/Date/Timer/os/File/Array.from/Set.from` 命名空间与集合/字符串方法、
`Buffer`（字节缓冲：`writeUint8/16/32/64`、`get*`、`set*`、`appendBytes`、`textAt`、
`length`、`resize`、`clear`）与 `File.readBytes/writeBytes/appendBytes`、
`extern function`（C ABI 外部函数声明）、`Memory.load/store/load8/store8/f64Bits/bitsF64`
（裸内存原语，运行时自举实现用）、顶层 `var` 全局变量、`List<T>`（等同 `Array<T>`）。

> `any` 在代码生成中是 8 字节原值（无静态标签）；装箱输出时由运行时
> `yi_box_auto` 按堆地址范围区分"对象指针 / 整数"，因此 `print(anyValue)` 不会崩。

尚未实现（给出明确诊断，不静默失败）：泛型实例化、`struct`、`try/catch/finally`、
`throw`、`defer`、`using`、`switch`、Lambda/捕获闭包、属性取值语法
（`obj.prop` 读取/写入 setter）、`is/as`、跨编译单元的 `import`。

## 九、初代编译器 `bs-yi`（bootstrap/，stage-0）

管线：源文件组装（平台后缀 + 多文件合并）→ 词法 → 语法 → 语义 → YIR → 校验 →
x64 汇编 → `gcc -c` → `gcc` 链接。构建：`xmake -P bootstrap`。

`bs-yi` 支持的语言子集比 `yi` 更宽（含泛型、struct、try/defer/using、switch、Lambda 等），
也用于回归测试 `bootstrap/tests/e2e/`（4 个用例）与 `bootstrap/tests/unit/`（43 项断言）。

## 十、测试

```bash
xmake -P bootstrap                             # 构建初代编译器
./bootstrap/build/bin/unit_tests.exe           # 单元测试：43 项
bash bootstrap/tests/e2e/run_tests.sh          # 端到端（bs-yi）：4 个用例
```

`yi` 的回归：`examples/hello|calc|collections|platform|stdlib_demo` 全部编译运行通过，
`--test` 用例通过，自举 stage-2/stage-3 字节一致；`bootstrap/tests/e2e/t01_basic` 与
`t02_string_collections` 用 `yi` 编译后输出与 `.expect` 完全一致（`t03/t04` 用到
泛型、struct、接口组合等 `yi` 尚未实现的语法，由 `bs-yi` 覆盖）。

内置类型运行时（`modules/runtime/`）随每个程序一起编译：产物的导入表只含
`msvcrt.dll` / `kernel32.dll`，不含任何 `yirt` 符号（`objdump -p` 可核对）。

```bash
# 正式编译器验证（无需初代编译器参与，除 stage-1 构建外）
./build/yi.exe examples/hello.y -o build/hello.exe && ./build/hello.exe
./build/yi.exe examples/calc.y -o build/calc.exe && ./build/calc.exe
./build/yi.exe examples/collections.y -o build/coll.exe && ./build/coll.exe
./build/yi.exe examples/stdlib_demo.y modules/log/log.y modules/testing/testing.y \
    modules/core/string_ext.y modules/core/array_ext.y modules/math/math_ext.y \
    modules/fs/path.y modules/fs/file_ext.y modules/os/os_info.y modules/time/time_ext.y \
    -o build/stdlib_demo.exe && ./build/stdlib_demo.exe
```

## 十一、当前限制

1. 五个架构后端均已实现，但只有 `x86_64-windows-gnu` 在本机完成"自带汇编 + 自带链接 +
   运行"验证；x86-32 仅汇编校验；arm64 / arm / riscv 与 linux / darwin 需要交叉工具链
   才能产出可执行文件（自研 ELF/Mach-O 写入器未实现；`modules/runtime` 目前只绑定
   msvcrt/kernel32，其它平台需补对应 `extern` 声明）。
2. 自研链接器按需合并 COFF 节，暂不生成 `.reloc`（不支持 ASLR，固定基址 0x140000000）；
   `.pdata/.xdata` 已保留，但未构造 SEH 的异常处理链表之外的高级展开信息。
3. 不做 ARC 回收（生成代码不插入 retain/release），长生命周期程序会持续增长内存。
4. 无优化 pass：每个表达式都落栈槽，未做寄存器分配。
5. `.yar` 打包与 `alink/adump/afmt/alint/atest/abind` 等工具未实现。
6. `bs-yi` 的异常展开用 Win64 汇编恢复上下文（无 DWARF `.eh_frame`）。
7. 模块系统是"多文件合并为一个编译单元"，尚无独立编译 + 链接的模块边界。
8. `Bytes` / `Event` 已在 `rt_coll.y` 实现（kind 6 / 9，供运行时内部使用），
   但尚未在 `sema` 中以类型名暴露给用户代码；`Error` 目前由 `bootstrap` 侧作为类提供。
