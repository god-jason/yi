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
它自己做词法、语法、语义分析、五种架构的机器码编码（各架构自带汇编器）、
COFF 目标文件写出与映像链接（Windows 出 PE32+，Linux x86-64 出 ELF64）；
运行时类型（`Array<T>` / `Map<K,V>` / `List<T>` / `Set<T>` 为泛型类，另有 `Buffer`、
`Bytes`、`Event`、`Error`、字符串、打印与测试运行器）由 `modules/runtime/*.y`
以 YI 代码实现，与用户程序编进同一个目标文件 —— 不再链接
`bootstrap/libyirt.a`。初代编译器只在**构建** `yi` 时用作 stage-0。

```bash
# stage-0：构建初代编译器（C 实现）
xmake -P bootstrap

# stage-1：用初代编译器编译 YI 写的正式编译器
./bootstrap/bs-yi.exe compiler/yi.y compiler/diag.y compiler/target.y \
    compiler/lexer.y compiler/parser.y compiler/sema.y compiler/codegen.y \
    compiler/platform.y compiler/backend.y \
    compiler/backend_x64.y compiler/backend_x86.y compiler/backend_arm64.y \
    compiler/backend_arm.y compiler/backend_riscv.y \
    compiler/coff.y compiler/asm_x64.y compiler/asm_x86.y compiler/asm_arm64.y \
    compiler/asm_arm.y compiler/asm_riscv.y compiler/pe.y compiler/elf.y \
    -o build/yi.exe

# stage-2：正式编译器编译自身（自举验证）
./build/yi.exe compiler/yi.y ... compiler/pe.y compiler/elf.y -o build/yi-self.exe

# stage-3：自举产物再次编译自身，产物与 stage-2 字节一致（不动点）
./build/yi-self.exe compiler/yi.y ... -o build/yi-self2.exe
```

实测：stage-2 与 stage-3 产物均为 1,181,696 字节，自举已收敛；全过程只调用 `yi` 自己。
（`yi` 编译任何程序时都会自动并入 `modules/runtime/` 下的运行时源码，见第二节。）

## 二、正式编译器 `yi` 的管线

```
源文件收集（平台后缀 + 运行时源码）→ 词法 → 语法（完整 AST）→ 语义（类型/布局/虚表/接口表）
→ 机器码编码（按目标架构的自带汇编器，直接写 COFF 目标文件）
→ 自带链接器（合并节 + 导入表 → PE32+；或合并节 → ELF64 静态可执行文件）
```

x86-64 的 Windows 与 Linux 目标**不再调用 `gcc`**：汇编与链接都由 YI 代码完成。

| 文件 | 职责 |
| --- | --- |
| [compiler/yi.y](compiler/yi.y) | 命令行、源文件收集、管线编排、汇编/链接驱动 |
| [compiler/lexer.y](compiler/lexer.y) | 源文件读取（`SourceText`）+ 词法单元模型（`TokenKind`/`Token`）+ 词法器（注释/转义/0x/浮点/区间/运算符） |
| [compiler/parser.y](compiler/parser.y) | AST + 递归下降解析（表达式优先级、语句、类/接口/枚举成员） |
| [compiler/sema.y](compiler/sema.y) | 类型系统、符号表、类布局（字段偏移/虚表槽/接口表）、内置函数 |
| [compiler/codegen.y](compiler/codegen.y) | 指令无关的代码生成（ABI 抽象、装箱、虚调用、接口派发、数据段） |
| [compiler/backend.y](compiler/backend.y) | `AsmBackend` 接口 + 后端工厂（每个架构一个文件） |
| [compiler/backend_x64.y](compiler/backend_x64.y) | x86-64（Win64 / SysV）：整数 rcx.. 或 rdi..，浮点 xmm0-7 |
| [compiler/backend_x86.y](compiler/backend_x86.y) | x86-32（i386 cdecl） |
| [compiler/backend_arm64.y](compiler/backend_arm64.y) | arm64（AArch64 / AAPCS64） |
| [compiler/backend_arm.y](compiler/backend_arm.y) | armv7（AAPCS + VFP） |
| [compiler/backend_riscv.y](compiler/backend_riscv.y) | riscv64（LP64） |
| [compiler/platform.y](compiler/platform.y) | `Platform` 接口 + Windows / Linux / Darwin 三个平台实现 |
| [compiler/asm_x64.y](compiler/asm_x64.y) | **x86-64 汇编器**（两遍式：标签/重定位，含 SIB 寻址、SSE、syscall） |
| [compiler/asm_x86.y](compiler/asm_x86.y) | **x86-32 汇编器**（ModRM/SIB、SSE、`int $0x80`；与 GNU as 逐字节核对过） |
| [compiler/asm_arm64.y](compiler/asm_arm64.y) | **arm64 汇编器**（定长 4 字节：立即数展开、adrp/add、ldp/stp、分支、VFP 标量） |
| [compiler/asm_arm.y](compiler/asm_arm.y) | **armv7 汇编器**（A32 + VFPv3，条件后缀、`ldr =sym` 展开为 movw/movt） |
| [compiler/asm_riscv.y](compiler/asm_riscv.y) | **riscv64 汇编器**（R/I/S/B/J 型编码、la、浮点 D 扩展、ecall） |
| [compiler/coff.y](compiler/coff.y) | **COFF 读写**：目标文件写出（节/符号/重定位/字符串表）与读入（x64/x86/ARM64/ARM/RV64） |
| [compiler/pe.y](compiler/pe.y) | **PE 链接器**：符号解析、重定位、导入表、PE32+ 输出 |
| [compiler/elf.y](compiler/elf.y) | **ELF 链接器**：两个 PT_LOAD 段、REL32/ADDR64 重定位、`_start` 桩（argc/argv → exit_group） |
| [modules/runtime/rt_core.y](modules/runtime/rt_core.y) | 运行时核心（YI）：分配、输出、字符串、装箱、对象模型、打印、panic/assert、测试运行器、启动 |
| [modules/runtime/rt_coll.y](modules/runtime/rt_coll.y) | 集合与对象类型（YI）：Array / Map / Set / Buffer / Bytes / Error / Event |
| [modules/runtime/rt_sys.y](modules/runtime/rt_sys.y) | 系统公共部分（YI）：数字格式化、时间格式化、数学与数字包装 |
| [modules/runtime/rt_plat_windows.y](modules/runtime/rt_plat_windows.y) | 平台层（Windows）：malloc/free/WriteFile/ExitProcess/命令行解析 + libc 内存原语 |
| [modules/runtime/rt_sys_windows.y](modules/runtime/rt_sys_windows.y) | 系统实现（Windows）：fopen 文件、time、rand、数学（msvcrt/kernel32 导入） |
| [modules/runtime/rt_plat_linux.y](modules/runtime/rt_plat_linux.y) | 平台层（Linux）：mmap 分配器、write、exit_group、nanosleep、getpid、YI 版 memcpy/memset |
| [modules/runtime/rt_sys_linux.y](modules/runtime/rt_sys_linux.y) | 系统实现（Linux）：open/read/lseek 文件、clock_gettime、LCG 随机数、YI 自实现数学函数 |
| [compiler/target.y](compiler/target.y) | 目标矩阵与 ABI 描述（架构 × 系统） |
| [compiler/diag.y](compiler/diag.y) | 诊断收集与打印（错误码、行列、摘要） |

### 自带汇编器与链接器

```
汇编文本（受限 GAS 子集）
   --asm_x64.y / asm_x86.y / asm_arm64.y / asm_arm.y / asm_riscv.y--> 机器码字节 + 待定符号
   --coff.y--> COFF 目标文件（.text/.rdata/.data + 符号表 + 重定位；Machine 按架构填写）
   --pe.y-->   [windows x64] 应用 REL32·ADDR64·ADDR32NB 重定位 / 合并节并分配 RVA /
                 生成导入目录（ILT+IAT+hint/name）/ 入口桩（.ctors → main → ExitProcess）
   --elf.y-->  [linux x64]   应用 REL32·ADDR64 / 合并 .text·.rodata·.data /
                 2 个 PT_LOAD（RX + RW）/ _start 桩（argc/argv → main → exit_group）
```

- 符号导入按 `__imp_X`（IAT 槽地址）与 `X`（`jmp [IAT]` 形参）两种形态自动生成，
  DLL 按名字归类（`kernel32.dll` / `msvcrt.dll`），不需要解析导入库对象；
  导入顺序按目标文件重定位扫描顺序固定，因此构建结果可复现（自举不动点）。
- Windows 运行时只依赖 msvcrt/kernel32 的真实导出（`malloc/free/memcpy/fopen/...`、
  `WriteFile/GetStdHandle/Sleep/...`）；整数与浮点格式化、`%g` 风格输出、
  参数解析（`GetCommandLineA`）都由 YI 运行时自行实现。
- **Linux 运行时不依赖 libc**：`rt_plat_linux.y` / `rt_sys_linux.y` 全部走 `Sys.call`
  （codegen 直接编码 `syscall`），并使用按块 `mmap` 的分配器与 YI 自实现的
  `memcpy/memset/memcmp/strlen`、`sqrt/exp/log/pow/sin/cos/tan`，因此产物是
  无解释器、无动态依赖的静态 ELF64。
- 入口桩：Windows 解析 `GetCommandLineA`（`rt_args`），Linux 从内核栈取 `argc/argv`；
  两种方式都能让 `os.argc/os.argv` 可用。
- 目标文件/PE 可用 `objdump` 校验；ELF 可用 `readelf -h/-l` 校验。
- 各架构汇编器的机器码用 capstone/objdump 反汇编回读核对（x86-32 另与 GNU as 逐字节比对）。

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
./build/yi.exe examples/hello.y --target=x64-linux -o build/hello    # 静态 ELF64
./build/yi.exe examples/hello.y --target=x86-windows --emit=obj -o build/hello.o
./build/yi.exe examples/hello.y --target=arm64-linux --emit=obj -o build/hello.o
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

| 架构 | 后端 + 汇编器 | windows | linux | darwin |
| --- | --- | --- | --- | --- |
| x64 | `X64Backend`（Win64 / SysV）+ `asm_x64.y` | **汇编 + PE 链接，实测运行** | **汇编 + ELF64 链接，产物结构校验** | 仅汇编文本 |
| x86 | `X86Backend`（i386 cdecl）+ `asm_x86.y` | **汇编出 COFF i386**（缺 32 位运行时不链接） | 汇编文本 | 不适用（无 i386 macOS） |
| arm64 | `Arm64Backend`（AAPCS64）+ `asm_arm64.y` | 汇编出 COFF ARM64 | 汇编出 COFF ARM64 | 汇编文本 |
| arm | `ArmBackend`（AAPCS + VFP）+ `asm_arm.y` | 汇编出 COFF ARM | 汇编出 COFF ARM | 汇编文本 |
| riscv | `RiscvBackend`（RV64GC / LP64）+ `asm_riscv.y` | 汇编出 COFF RV64 | 汇编出 COFF RV64 | 汇编文本 |


- **本机实测可运行**：`x86_64-windows-gnu`（完全不调用 gcc：自带汇编器出 COFF、自带链接器出 PE，
  运行全部示例、`--test` 与自举不动点）；`x86_64-linux-gnu` 能产出静态 ELF64
  （本机没有 Linux 环境，仅做 `readelf` 结构校验与反汇编核对，未实机运行）。
- **汇编已校验**：`x86-windows` 的机器码与 GNU as（`as --32`）逐字节比对通过；
  arm64 / arm / riscv 的机器码用 capstone 反汇编回读核对。
- **仅汇编、未链接**：x86-32 / arm64 / arm / riscv 目前产出 `.o`（COFF，Machine 按架构填写），
  它们的链接器（PE-i386/ARM64/ARM 与 ELF-ARM64/ARM/RV64 的入口桩）尚未实现。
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
| `runtime/rt_core.y` | 运行时核心：`rt_alloc`、输出、字符串全套、装箱、对象模型、`print`、`panic/assert`、测试运行器 |
| `runtime/rt_coll.y` | 内置类型：Array(2) / Map(3) / Set(4) / Buffer(5) / Bytes(6) / Error(8) / Event(9)（List 复用 Array） |
| `runtime/rt_sys.y` | 系统公共部分：数字格式化、时间（`rt_localtime`/`rt_time_format`）、数学与数字包装 |
| `runtime/rt_plat_windows.y` | Windows 平台层：malloc/free/WriteFile/ExitProcess/Sleep/命令行解析 + libc 内存原语 |
| `runtime/rt_sys_windows.y` | Windows 系统实现：fopen 文件、time、rand、数学（msvcrt / kernel32 导入） |
| `runtime/rt_plat_linux.y` | Linux 平台层：mmap 分配器、write/exit_group/nanosleep/getpid 系统调用 + YI 版 memcpy/memset |
| `runtime/rt_sys_linux.y` | Linux 系统实现：open/read/lseek 文件、clock_gettime、LCG 随机数、YI 自实现数学 |

### 内置类型运行时（`modules/runtime/`）

正式编译器不再链接 `bootstrap/libyirt.a`：`yi` 在收集源文件时自动追加
`modules/runtime/rt_core.y`、`rt_coll.y`、`rt_sys.y` 以及按目标系统选择的
`rt_plat_<os>.y`、`rt_sys_<os>.y`（输入里已包含 `modules/runtime/` 则跳过），
于是内置类型的实现与用户程序编进同一个目标文件。

- 统一对象布局：`kind`(24) / `len`(32) / `cap`(40) / `data`(48) / `aux`(56) / `aux2`(64)，
  头 24 字节为 `type/rc/flags`；装箱值 `{tag, payload}` 16 字节
  （tag：0 nil、1 bool、2 int、3 uint、4 float、5 obj）。
- 种类表：1 字符串、2 Array、3 Map、4 Set、5 Buffer、6 Bytes、7 File、8 Error、9 Event。
- 词法/语法层的集合语义不变（`new Array<T>()`、`m[k]`、`for in` 等），
  生成的符号从 `yi_xxx` 映射到 `_YI_F_rt_xxx`（`Cg.rt()`）。
- 运行时函数名以 `rt_` 开头的直接对应 YI 函数；其余 `yi_xxx` 映射为 `_YI_F_rt_xxx`。
- 运行时侧的 `extern function` 声明（如 `WriteFile`、`malloc`、`fopen`、`_localtime64`）
  由 Windows 链接器按 DLL 导入解析；Linux 侧改用 `Sys.call(号, a1..a6)` 系统调用原语
  （codegen 直接编码 `syscall`，不产生任何符号引用）。
- `Memory.load/store/load8/store8/f64Bits/bitsF64` 是 codegen 直接编码的裸内存原语。
- 平台层契约：`rt_plat_alloc/free/write/exit/sleep/getpid/args` + `rt_mem{cpy,set,cmp}`、
  `rt_strlen`；Windows 转发 libc/kernel32，Linux 用 mmap 与系统调用自实现。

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
（裸内存原语，运行时自举实现用）、顶层 `var` 全局变量、`class X<T>` 泛型类（类型参数
按**擦除**处理：`T` 的运行时表示是指向 16 字节装箱值的指针）、`List<T>`（等同 `Array<T>`）。

> `Array/Map/Set/List/Buffer/Bytes/Error/Event` 不是编译器内建类型，而是
> `modules/runtime/rt_coll.y` 里用 YI 写的类（前四者是泛型类，类型参数按擦除处理）。
> 该文件**只有类、没有任何 `rt_*` 自由函数**：下标、`for in`、数组/映射字面量等语法糖
> 由代码生成直接调用 `get/set/add/length/keys/values` 等方法（类内部只依赖
> `rt_alloc`/`rt_memcpy`/`rt_box_copy`/`rt_string_eq` 等 `rt_core.y` 原语）。

> `any` 在代码生成中是 8 字节原值（无静态标签）；装箱输出时由运行时
> `yi_box_auto` 按堆地址范围区分"对象指针 / 整数"，因此 `print(anyValue)` 不会崩。

尚未实现（对照 `docs/YI语言设计文档v1.0.md`；标注"诊断"的会给出明确报错）：

- 语句：`switch`（诊断）、`try/catch/finally`（诊断）、`throw`（诊断）、`defer`（诊断）、
  `using`（诊断）、解构声明（诊断）
- 函数：泛型函数与泛型约束 `where T: I`（诊断）、Lambda/捕获闭包（诊断）、`Callback`
  类型、函数重载（同名后者覆盖）、命名参数（按位置传参）、可变参数 `...`、
  默认参数（解析但调用点不补齐）、`alias` 类型别名（诊断）
- 类型：`struct`（诊断）、`Ptr<T>`/`&`/`*`/`unsafe`、固定长度数组 `T[N]`、
  `is/as` 受检查转换、`Object` 根类型（现按 `any` 处理）、
  `int8/16/32`、`float32` 的独立宽度（现统一为 64 位存储）
- 类与接口：属性访问器接线（`get/set` 只生成 `get_x/set_x` 方法，`obj.prop` 仍按字段/
  无参方法解析）、泛型 Interface、接口聚合（接口嵌入其它接口）、可见性与 `weak`
  检查、`override` 校验、`deinit/dispose` 与 ARC（现为无操作）
- 并发与事件：`async/await/run`、`Task`、并发同步原语、事件总线
  （`Event` 类只有 `set/reset/isSet/wait`）
- 模块与互操作：真正的 `import/export/包管理`（现多文件合并、`export` 仅记标志）、
  导出为 C ABI、Struct/Ptr 的 C 映射、Callback→C 函数指针、链接外部静态库
- 集合：函数式方法 `map/filter/reduce`、固定长度数组与文档中的其余集合接口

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

内置类型运行时（`modules/runtime/`）随每个程序一起编译：Windows 产物的导入表只含
`msvcrt.dll` / `kernel32.dll`，不含任何 `yirt` 符号（`objdump -p` 可核对）；
Linux x64 产物是静态 ELF64（两个 PT_LOAD、无 `.interp`、无动态依赖），可用
`readelf -h -l` 校验。

```bash
# Linux x64（静态 ELF，本机只做结构校验）
./build/yi.exe examples/hello.y --target=x64-linux -o build/hello && readelf -h -l build/hello

# 其它架构（只出目标文件，链接器尚未实现）
./build/yi.exe examples/hello.y --target=x86-windows   --emit=obj -o build/hello32.o
./build/yi.exe examples/hello.y --target=arm64-linux   --emit=obj -o build/hello64.o
./build/yi.exe examples/hello.y --target=armv7-linux-gnueabihf --emit=obj -o build/helloarm.o
./build/yi.exe examples/hello.y --target=riscv-linux   --emit=obj -o build/hellorv.o
```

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

1. 五个架构的后端与汇编器都已实现，机器码用反汇编回读核对；但只有
   `x86_64-windows-gnu` 在本机完成"汇编 + 链接 + 运行"全链路验证。
   `x86_64-linux-gnu` 已能产出静态 ELF64 可执行文件（结构校验通过），
   本机无 Linux 环境，未实机运行。
2. x86-32 / arm64 / arm / riscv 目标目前只产出 `.o`：它们的 PE/ELF 链接器
   （入口桩、导入解析、架构相关重定位 8/9/10/11/13/14/15）尚未实现；
   `arm64` 的 `adrp + add :lo12:` 与 `riscv` 的 `la` 已在目标文件里留下重定位项，
   等对应链接器补上即可。
3. `modules/runtime` 的 Linux 版只在 x86-64 上接通（`Sys.call` 的实参寄存器与
   `syscall` 指令都是 x86-64 约定）；其它架构的运行时需要各自的语言层适配。
4. 自研 PE 链接器暂不生成 `.reloc`（不支持 ASLR，固定基址 0x140000000）；
   ELF 链接器固定基址 0x400000、两个 PT_LOAD、不带节表（`.shstrtab` 未输出）。
5. 不做 ARC 回收（生成代码不插入 retain/release），长生命周期程序会持续增长内存。
6. 无优化 pass：每个表达式都落栈槽，未做寄存器分配。
7. `.yar` 打包与 `alink/adump/afmt/alint/atest/abind` 等工具未实现。
8. `bs-yi` 的异常展开用 Win64 汇编恢复上下文（无 DWARF `.eh_frame`）。
9. 模块系统是"多文件合并为一个编译单元"，尚无独立编译 + 链接的模块边界。
10. `Bytes` / `Error` / `Event` 已在 `rt_coll.y` 实现为类（kind 6 / 8 / 9，布局与打印约定一致），
    但语言层尚无异常（`try/throw`）与事件总线语义。

## 十二、性能基准

`benchmarks/` 用同一套算法分别实现 C / Go / YI 六个典型基准（整数循环、递归、
动态数组、哈希表、字符串、快排），一键编译、运行并生成对比报告：

```bash
bash benchmarks/run.sh                 # 默认规模，3 次取最小值
REPS=5 SCALE=2 bash benchmarks/run.sh  # 调整重复次数与规模
```

输出 `benchmarks/RESULTS.md`：相对 C 的运行耗时倍率、构建耗时、校验值一致性。
当前机器（gcc 10.3 -O2 / go 1.27 / 自举 yi 无优化器）实测：整数循环与递归约为 C 的
1.7–2.0 倍，哈希表 2.2 倍，动态数组 5.3 倍，字符串构造 6.6 倍，快排 3.2 倍。
