# YI Language 编译器（自举工程）

本仓库是 YI 语言的自举编译器工程：

| 目录 | 内容 | 产物 |
| --- | --- | --- |
| `bootstrap/` | 初代编译器（C 实现，stage-0） | `bootstrap/bs-yi.exe`（自带 C 运行时 `libyirt.a`） |
| `compiler/` | **正式编译器（YI 语言实现，自带 x86-64 后端）** | `build/yi.exe`，可自举 |
| `runtime/` | **内置类型运行时（YI 实现，位于仓库根目录）**：Array/Map/List/Set/Buffer/Bytes/Event/Error 等 | 随用户程序一起编译，不单独链接 |
| `modules/` | YI 标准库（YI 实现，Windows 优先） | `.yo` 目标文件 |
| `examples/` | 示例与测试程序（YI 实现） | 可执行文件 |

设计依据：[docs/YI语言设计文档v1.0.md](docs/YI语言设计文档v1.0.md)。

## 一、自举链（bootstrap chain）

`yi` 完全用 YI 语言写，**不依赖初代编译器的 C 运行时，也不依赖外部汇编器/链接器**：
它自己做词法、语法、语义分析、五种架构的机器码编码（各架构自带汇编器）、
COFF 目标文件写出与映像链接（Windows 出 PE32+，Linux x86-64 出 ELF64）；
运行时类型（`Array<T>` / `Map<K,V>` / `List<T>` / `Set<T>` 为泛型类，另有 `Buffer`、
`Bytes`、`Event`、`Error`、字符串、打印与测试运行器）由 `runtime/*.y`
以 YI 代码实现，与用户程序编进同一个目标文件 —— 不再链接
`bootstrap/libyirt.a`。初代编译器只在**构建** `yi` 时用作 stage-0。

```bash
# stage-0：构建初代编译器（C 实现）
xmake -P bootstrap

# stage-1：用初代编译器编译 YI 写的正式编译器
./bootstrap/bs-yi.exe compiler/yi.y compiler/diag.y compiler/target.y compiler/mod.y \
    compiler/cache.y \
    compiler/lexer.y compiler/parser.y compiler/sema.y compiler/opt.y compiler/codegen.y \
    compiler/platform.y compiler/backend.y \
    compiler/backend_x64.y compiler/backend_x86.y compiler/backend_arm64.y \
    compiler/backend_arm.y compiler/backend_riscv.y \
    compiler/coff.y compiler/asm_x64.y compiler/asm_x86.y compiler/asm_arm64.y \
    compiler/asm_arm.y compiler/asm_riscv.y compiler/pe.y compiler/elf.y \
    -o build/yi0.exe

# stage-2：正式编译器编译自身（自举验证）
./build/yi0.exe <同样的源文件列表> -o build/yi.exe

# stage-3：自举产物再次编译自身，产物与 stage-2 字节一致（不动点）
./build/yi.exe <同样的源文件列表> -o build/yi-self.exe
./build/yi-self.exe <同样的源文件列表> -o build/yi-self2.exe
cmp build/yi.exe build/yi-self2.exe
```

也可以直接依赖 `yi.mod`（见第三节的 `yi.mod` 小节）：在仓库根目录执行 `./build/yi.exe`
（不带参数即用 `yi.mod` 的 entry + sources），或在 `compiler/` 下执行 `../build/yi.exe`。

实测：stage-2 与 stage-3 产物字节一致，自举已收敛；全过程只调用 `yi` 自己。
（`yi` 编译任何程序时都会自动并入根目录 `runtime/` 下的运行时源码，见第二节。）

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
| [runtime/core.y](runtime/core.y) | 运行时核心（YI）：分配、输出、字符串、装箱、对象模型、打印、panic/assert、测试运行器、启动、`rt_init` |
| [runtime/array.y](runtime/array.y) | `Array<T>` 泛型动态数组（YI 类实现） |
| [runtime/list.y](runtime/list.y) | `List<T>` 序列（YI 类实现） |
| [runtime/map.y](runtime/map.y) | `Map<K,V>` 哈希映射（YI 类实现） |
| [runtime/set.y](runtime/set.y) | `Set<T>` 哈希集合（YI 类实现） |
| [runtime/buffer.y](runtime/buffer.y) | `Buffer` 可增长字节缓冲 |
| [runtime/bytes.y](runtime/bytes.y) | `Bytes` 定长字节块 |
| [runtime/error.y](runtime/error.y) | `Error` 错误对象 |
| [runtime/event.y](runtime/event.y) | `Event` 事件/信号 |
| [runtime/sys.y](runtime/sys.y) | 系统公共部分（YI）：数字格式化、时间格式化、数学与数字包装 |
| [runtime/plat_windows.y](runtime/plat_windows.y) | 平台层（Windows）：malloc/free/WriteFile/ExitProcess/命令行解析 + 控制台 UTF-8 代码页 |
| [runtime/sys_windows.y](runtime/sys_windows.y) | 系统实现（Windows）：fopen 文件、time、rand、数学（msvcrt/kernel32 导入） |
| [runtime/plat_linux.y](runtime/plat_linux.y) | 平台层（Linux）：mmap 分配器、write、exit_group、nanosleep、getpid、YI 版 memcpy/memset |
| [runtime/sys_linux.y](runtime/sys_linux.y) | 系统实现（Linux）：open/read/lseek 文件、clock_gettime、LCG 随机数、YI 自实现数学函数 |
| [runtime/plat_none.y](runtime/plat_none.y) | 平台层（无操作系统）：静态区间 bump 堆、内存输出缓冲、停机循环、纯 YI 内存原语 |
| [runtime/sys_none.y](runtime/sys_none.y) | 系统实现（无操作系统）：文件/目录/环境/时间返回不支持或 0，随机数与数学函数为纯 YI 实现 |
| [compiler/target.y](compiler/target.y) | 目标矩阵与 ABI 描述（架构 × 系统），`--arch` / `--platform` 的名字规范化 |
| [compiler/mod.y](compiler/mod.y) | `yi.mod`（YAML 子集）解析：工程名/版本/默认目标/入口/源文件/模块 |
| [compiler/cache.y](compiler/cache.y) | 库编译缓存 `.yar`：源文件指纹、COFF 对象读写（runtime 与 modules 免重编译） |
| [compiler/opt.y](compiler/opt.y) | AST 级优化器：常量折叠、代数化简、常量分支消除、字面量拼接（`--no-opt` 关闭） |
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
- **Linux 运行时不依赖 libc**：`plat_linux.y` / `sys_linux.y` 全部走 `Sys.call`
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
./build/yi.exe examples/hello.y -o build/hello.exe      # 自带汇编 + 自带链接
./build/yi.exe examples/hello.y --arch x64 --platform linux -o build/hello   # 静态 ELF64
./build/yi.exe examples/hello.y --platform windows -o build/hello.exe        # PE32+
./build/yi.exe examples/hello.y --arch x86 --platform windows --emit=obj -o build/hello.o
./build/yi.exe examples/hello.y --arch arm64 --platform linux --emit=obj -o build/hello.o
./build/yi.exe examples/hello.y --target=x64-linux -o build/hello            # 兼容写法
./build/yi.exe --list-targets
./build/yi.exe --info                                  # 打印 yi.mod 工程信息
./build/yi.exe                                         # 用 yi.mod 的入口与源码构建
./build/yi.exe --emit=tokens examples/hello.y
./build/yi.exe --emit=ast    examples/collections.y
./build/yi.exe --emit=asm    examples/hello.y -o build/hello   # 输出 .s
./build/yi.exe --emit=obj    examples/hello.y -o build/hello   # 输出 COFF .o
./build/yi.exe --emit=check  --platform linux examples/unixdemo.y
./build/yi.exe --lib modules/log/log.y -o build/log.yo
./build/yi.exe --test examples/platform.y -o build/platform_test.exe
./build/yi.exe -v --keep examples/calc.y -o build/calc.exe
./build/yi.exe --no-cache examples/calc.y -o build/calc.exe          # 关闭库缓存
./build/yi.exe --no-opt  examples/calc.y -o build/calc.exe          # 关闭优化器
./build/yi.exe -O2 examples/calc.y -o build/calc.exe                # -O0/-O1/-O2/-O3/-Os
./build/yi.exe --noabi examples/hello.y -o build/hello.elf          # 裸机 ELF（无 CRT/系统调用）
./build/yi.exe --cache-dir=build/mycache examples/calc.y -o build/calc.exe

# 示例全量测试（编译 + 运行 + 与期望输出比对）
bash examples/run_all.sh            # 校验
bash examples/run_all.sh --update   # 重新生成 examples/expect/*.expect
```

### 编译缓存（`.yar`）

从 `runtime/` 与 `modules/<包>/` 编译出来的目标文件会被缓存，下次编译直接复用：

| 项 | 说明 |
| --- | --- |
| 编译单元 | 用户文件 = 一个单元；`runtime/` = 一个单元；`modules/<包>/` 每个包 = 一个单元 |
| 缓存文件 | `build/cache/<包>.<目标三元组>.yar`（`runtime.x86_64-windows-gnu.yar` 等） |
| 缓存内容 | `YIAR` 头 + 版本 + 编译器指纹 + 目标三元组 + 每个源文件的内容哈希（FNV-1a） + COFF 目标文件 |
| 命中条件 | 编译器指纹（自身大小）+ 目标三元组 + 该包全部源文件内容哈希都一致 |
| 命中效果 | 跳过该包的代码生成与汇编，直接把缓存的 COFF 与用户目标文件一起链接 |
| 失效 | 改任一源文件、换目标（`--arch`/`--platform`）、换编译器后自动重新编译 |
| 关闭 | `--no-cache`；目录可用 `--cache-dir=<目录>` 指定 |

```bash
# 实测（stdlib_demo + 13 个模块源文件）
#   冷启动 0.54s → 热启动 0.19s（约 2.8 倍），且两次产物字节完全一致
```

实现要点：

- 链接器（`pe.y` / `elf.y`）本来就按"多个 COFF 映像"工作（`images` 数组），
  这次只需把"用户单元 + 各库单元"的目标文件逐个读入；
- 跨单元可见的符号都加了 `.globl`：函数/方法、`_YI_T_*` 类型描述符、
  `_YI_T_*Error` 错误描述符、`_YI_G_*` 全局变量；字符串池、类名字符串、
  错误名等 `.L*` 标签仍是各单元的内部符号；
- `Cg.unitPkg` 控制"只生成某个包的声明"（`"*"` 为单单元模式），
  接口 id、虚表槽位、类布局都由同一遍语义分析给出，因此跨单元一致；
- `--emit=asm/obj`、`--lib` 仍走单单元路径（便于查看完整汇编/目标文件），不参与缓存。

### 优化器（AST 级多 pass 管线，`compiler/opt.y`）

位置在"语义分析之后、代码生成之前"：此时类型、符号、栈槽都已确定，只做保语义的局部变换。
`optimize()` 按 pass 顺序执行，每个 pass 只做一类变换，可被优化等级单独开关：

| pass | 内容 | -O1 | -O2 | -O3 | -Os |
| --- | --- | :--: | :--: | :--: | :--: |
| 折叠 `visitAll` | 常量折叠、代数化简、字面量拼接、常量分支折叠 | ✓ | ✓ | ✓ | ✓ |
| 传播 `passProp` | 局部常量传播（只传播"本函数内只写一次 + 初值是整型/布尔字面量"的局部变量） | | ✓ | ✓ | ✓ |
| 死代码 `passDead` | 未被读取的局部变量声明、纯表达式语句、两分支皆空的 `if` | ✓ | ✓ | ✓ | ✓ |
| 强度削弱 | `x*2^k`→`x<<k`；`x/2^k`、`x%2^k`→移位+符号修正（免 `idiv`） | | ✓ | ✓ | |
| 内联 | `inline function` 调用点展开（展开后继续折叠） | | ✓ | ✓(深 12) | ✓(深 1) |

具体规则：

| 类别 | 规则 |
| --- | --- |
| 常量折叠 | 整型 `+ - * / % & \| ^ << >>`、六种比较、布尔 `&& \|\| == !=`、一元 `- ! ~` |
| 字面量拼接 | `"a" + "b"` → `"ab"`（省一次运行期分配） |
| 代数化简 | `x+0`、`x-0`、`x*1`、`x/1`、`x&0`、`x\|0`、`x^0`、`x<<0`、`!(!x)`、`-(-x)`；`x*0` 仅在 `x` 无副作用时化简 |
| 常量分支 | `if` 常量条件只保留被选分支；`while false` 整段删除；三元常量条件只保留被选表达式 |
| 常量传播 | 变量在函数内"只声明不重写"且初值是常量时，后续读取直接替换成该常量（循环内声明也安全：每次迭代重新初始化） |
| 死代码 | 未读取且初值无副作用的局部变量、纯表达式语句、空分支 `if` |
| 强度削弱 | 2 的幂乘法/除法/取模：`q = (x + ((x >> 63) & (d-1))) >> k`，`r = x - (q << k)`，负数仍为截断语义 |
| 内联 | 见下方条件表 |

安全边界（宁可不优化，也不改变语义）：

- 除数为 `0` / `-1`、移位量不在 `[0,64)`、以及可能越过 64 位范围的加减乘，一律不折叠；
- 只删除"无副作用"的子表达式（`pure`）：字面量、变量、`this`、成员读取、纯算术；
  函数调用、赋值、下标写入、`new` 都不会被删；
- 常量传播只认"写次数 = 0（声明即初始化）"的局部变量，`x = 5` 之后再读 `x` 不会被替换成旧初值；
- 除法/取模的强度削弱要求被除数"可重复求值"（变量/字面量/`this`）；
- 浮点不参与折叠（十进制文本会损失精度，交给运行期 `rt_string_from_f64` 处理）。

`inline` 的展开条件（不满足就退回普通调用，语义不变）：

| 条件 | 说明 |
| --- | --- |
| 顶层函数 + `inline` 标记 | 方法上的 `inline` 暂不展开（`this` 语义需要额外处理） |
| 函数体只有一条 `return <表达式>` | 没有语句级结构，因此不需要新栈槽、也不用改写 `return` |
| 实参与形参静态类型同类 | 避免隐式转换（如 `float → int`）在替换后语义变化 |
| 形参重复出现时实参须简单 | 重复引用的实参只能是字面量/变量/`this`，否则可能被求值多次，放弃内联 |
| 体内不含 `this`/`super` | 顶层函数本来就没有；含则放弃 |
| 嵌套深度 ≤ 6（`-O3` 12，`-Os` 1） | 递归/互相调用的 `inline` 不会无限展开 |

```bash
./build/yi.exe -v examples/hello.y -o build/hello.exe   # 打印各 pass 的命中次数
./build/yi.exe -O0 examples/hello.y -o build/hello.exe  # 关闭优化（等价 --no-opt）
./build/yi.exe -O1/-O2/-O3/-Os examples/hello.y -o build/hello.exe
```

`-v` 输出示例：`[优化] -O2：折叠 91 处，化简 0 处，常量分支 1 处，字面量拼接 0 处，常量传播 19 处，死代码 8 处，强度削弱 94 处，内联 0 处`。

> 关于 IR/SSA：当前编译器的后端是"AST → 五套汇编后端（x64/x86/arm64/arm/riscv）→ 自研汇编器/COFF/PE/ELF 链接器"，
> 没有中间表示。上表这些优化都是 AST 上可判定安全的局部变换。
> 若要做 SSA 级优化（GVN/CSE、完整 DCE、LICM、循环展开、寄存器分配），需要在 `Cg` 之前插入
> 一个与目标无关的 IR 层，并重写五个后端的指令选择；这是一次结构性改造，暂未进行。

### 中文输出与代码页

程序内部字符串一律 UTF-8。Windows 控制台默认是 GBK（代码页 936），直接写 UTF-8 会乱码，
因此入口桩会先调用 `rt_init()` → 平台层 `rt_plat_init()`：
Windows 执行 `SetConsoleOutputCP(65001)` / `SetConsoleCP(65001)`，Linux 为空操作。
这样 `yi` 自身与它编译出的每个程序在 `cmd` / Windows Terminal 里都能正确显示中文。

### 目标选择优先级

`--target`（完整三元组或 `arch-os` 简写）> `--arch` + `--platform` > `yi.mod` 的
`arch:` / `platform:` > 本机默认（Windows 上默认 `x64/windows`）。
`--arch` 接受 `x64 / x86 / arm64 / arm / riscv`（也接受 `x86_64 / amd64 / i686 / aarch64 / armv7 / riscv64`），
`--platform` 接受 `windows / linux / darwin / none`（也接受 `win / win32 / macos / mac / osx / bare / noos / freestanding`）。
`--noabi` 等价于 `--platform none`（裸机：无 CRT、无系统调用、无导入表）。

### `yi.mod`（工程模块说明，YAML 子集）

仓库根目录与 `compiler/` 下各有一份 `yi.mod`：

```yaml
name: yi
version: 1.0.0
description: YI 语言：自举编译器、YI 运行时与标准模块
arch: x64
platform: windows
entry: compiler/yi.y
output: build/yi.exe
modules:
  - runtime
  - modules/core
deps:
  - bootstrap
sources:
  - compiler/yi.y
  - compiler/diag.y
```

- `yi --info` 打印当前工程说明（向上最多找三级 `yi.mod`）；
- 不带源文件参数时，`yi` 用 `entry` + `sources` 作为编译单元，`output` 作为默认输出；
- 目标解析优先级见上，`yi.mod` 里的 `arch` / `platform` 只是默认值；
- 解析器只支持本子集：`key: value`、`- item` 列表、`#` 注释、引号值、空行。

## 四、目标矩阵与验证程度

| 架构 | 后端 + 汇编器 | windows | linux | darwin | none（裸机） |
| --- | --- | --- | --- | --- | --- |
| x64 | `X64Backend`（Win64 / SysV）+ `asm_x64.y` | **汇编 + PE 链接，实测运行** | **汇编 + ELF64 链接，产物结构校验** | 仅汇编文本 | **汇编 + ELF64 链接（裸机入口桩）** |
| x86 | `X86Backend`（i386 cdecl）+ `asm_x86.y` | **汇编出 COFF i386**（缺 32 位运行时不链接） | 汇编文本 | 不适用（无 i386 macOS） | 汇编出 COFF i386 |
| arm64 | `Arm64Backend`（AAPCS64）+ `asm_arm64.y` | 汇编出 COFF ARM64 | 汇编出 COFF ARM64 | 汇编文本 | 汇编出 COFF ARM64 |
| arm | `ArmBackend`（AAPCS + VFP）+ `asm_arm.y` | 汇编出 COFF ARM | 汇编出 COFF ARM | 汇编文本 | 汇编出 COFF ARM |
| riscv | `RiscvBackend`（RV64GC / LP64）+ `asm_riscv.y` | 汇编出 COFF RV64 | 汇编出 COFF RV64 | 汇编文本 | 汇编出 COFF RV64 |

### 裸机 / `--noabi`（noos）

`--noabi` 等价于 `--platform none`（别名 `bare` / `noos` / `freestanding`），产出**不依赖任何 ABI、CRT 与操作系统**的程序：

| 项 | 行为 |
| --- | --- |
| 入口 | 链接器生成 `_start`：`xor edi,edi; xor esi,esi`（无 argc/argv）→ `call main` → `cli; hlt; jmp $`（停机自旋） |
| 系统调用 | 一条都没有（反汇编里 `syscall` 计数为 0），也不生成导入表 / `.interp` |
| 运行时 | `runtime/plat_none.y`（堆 = 静态区间 bump 分配，输出 = 内存缓冲）+ `runtime/sys_none.y`（文件/目录/环境/时间返回"不支持"或 0，数学函数仍是纯 YI 实现） |
| 堆 | 默认 `[8 MiB, 64 MiB)`，可在 `main` 最早处 `rt_none_set_heap(start, end)` 覆盖 |
| 输出 | `print` 写入内存缓冲；`rt_none_out_addr()` / `rt_none_out_size()` 取地址与长度（调试器或引导程序可直接读） |
| 退出 | `os.exit` / 运行时错误 → 记录 `rt_none_exit_code()` 后进入停机循环 |

```bash
./build/yi.exe --noabi examples/hello.y -o build/hello.elf      # 裸机 ELF64（入口 0x4000b0）
./build/yi.exe --platform none --arch x86 --emit=obj examples/hello.y -o build/hello32.o
readelf -h -l build/hello.elf   # 2 个 PT_LOAD、无 INTERP、Entry = 0x4000b0
```

> 镜像基址固定 `0x400000`（非 PIE）；把 ELF 交给支持 ELF 的引导器（Limine/GRUB/multiboot2 等）
> 或 `objcopy -O binary` 成 flat image 后自行加载均可。裸机下没有 RTC/串口驱动，
> 需要输出的项目请自备驱动并改写 `rt_plat_write`。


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
| `xxx_none.y` | 目标 OS = none（裸机 / `--noabi`） |
| `xxx_test.y` | 仅 `--test` |

规则对入口文件与每个显式列出的源文件都生效，所以 `modules/fs/path.y` 会自动带上
`path_windows.y`。`test "名字" { ... }` 块由测试运行器依次执行。

## 六、标准库 `modules/`（包名 = 目录名）

`modules/` 下除 `runtime/` 外，每个一级目录就是一个**包**，编译时生成的符号带包名前缀：

| 符号 | 形式 | 例子 |
| --- | --- | --- |
| 函数 | `_YI_F_<包名>_<函数名>` | `_YI_F_core_hex` |
| 方法 | `_YI_M_<包名>_<类>_<方法>` | `_YI_M_loging_Logger_info` |
| 类型 | `_YI_T_<包名>_<类>` | `_YI_T_json_Config` |
| 全局 | `_YI_G_<包名>_<名字>` | `_YI_G_fs_tmpbuf` |

`runtime/` 与工程自身代码（含 `compiler/`）的包名为空，符号保持无前缀形式
（`_YI_F_rt_alloc`、`_YI_F_main`），因此自举产物可复现。同名符号跨包不会冲突；
裸名字在未被其它包占用时仍可直接调用（工程自身代码优先）。

| 文件 | 内容 |
| --- | --- |
| `core/string_ext.y` | `str_repeat/padLeft/padRight/padCenter/capitalize/upper/lower/isDigit/isAlpha/isUpper/isLower/trimLeft/trimRight/count/countWords/splitTo/join/reverse/slice/charAt/hex/hexToInt/indexOf/contains/startsWith/endsWith/replace/toInt/toFloat/equalsIgnoreCase/stripLeadingZeros` |
| `core/array_ext.y` | `arr_sum/max/min/average/joinInts/containsStr/indexOfStr/reversedInts/sortedInts/sortedStr/countInRange/fill/slice/uniqueInts/findInt/concatInts/binarySearchInt/sumFloat/maxFloat/minFloat/rotateInts/copyInts` |
| `math/math_ext.y` | `math_isEven/isOdd/absInt/gcd/lcm/ipow/clampInt/scale/roundTo/isPrime/factorial/fib/sqrtInt/isPerfectSquare/hypot/digitSum/digitCount/reverseInt/near` |
| `time/time_ext.y` | `time_nowMs/elapsedMs/formatNow/formatMs/formatDate/formatClock/formatFull/sleepMs/durationText/toSeconds/clockText/isLeapYear/daysInMonth/bench` |
| `log/log.y` | `LogLevel` + `Logger`（分级输出、历史、级别过滤） |
| `fs/path.y` | 路径工具 `path_join/joinAll/dir/base/ext/extName/stem/withExt/removeExt/parent/split/lastSep`；平台实现 `path_windows.y / path_linux.y / path_darwin.y` |
| `fs/file_ext.y` | `file_readText/writeText/readOr/lineCount/readLines/writeLines/appendLine/copy/move/ensureDir/size/head/countIn` |
| `os/os_info.y` | 系统信息 `os_info_platform/cwd/pid/env/summary/args/argCount/argAt/setEnv/mkdir/run/exit`；平台实现 `os_info_windows.y / os_info_linux.y / os_info_darwin.y` |
| `json/json.y` | `json_escape/quote/number/numberF/bool/object/array/get/getInt/getFloat/getBool/has/keys`（扁平对象解析） |
| `encoding/base64.y` | `base64_encode/decode`、`hex_encode/decode` |
| `testing/testing.y` | `TestRun`：`expectTrue/False/Int/Str/Float/ArrayInt/Contains/section/report` |
| `thread/thread.y` | `Thread`：`start(body)/join(h)/sleep(ms)/currentId()/exit(code)`；平台实现 `thread_windows.y / thread_linux.y / thread_none.y` |
| `sync/sync.y` | `Mutex`（`lock/unlock/dispose`）、`Semaphore`（`wait/post(n)`）、`SyncEvent`（`set/reset/wait(ms)`）；平台实现 `sync_windows.y / sync_linux.y / sync_none.y` |
| `net/net.y` | `Net`：`startup/connect/listen/accept/send/recv/close`（阻塞式 TCP）；平台实现 `net_windows.y / net_linux.y / net_none.y` |
| `runtime/core.y` | 运行时核心：`rt_alloc`、输出、字符串全套、装箱、对象模型、`print`、`panic/assert`、测试运行器、`rt_init` |
| `runtime/array.y` `list.y` `map.y` `set.y` | 泛型容器类：`Array<T>` / `List<T>` / `Map<K,V>` / `Set<T>` |
| `runtime/buffer.y` `bytes.y` `error.y` `event.y` | `Buffer` / `Bytes` / `Error` / `Event` |
| `runtime/sys.y` | 系统公共部分：数字格式化、时间（`rt_localtime`/`rt_time_format`）、数学与数字包装 |
| `runtime/plat_windows.y` | Windows 平台层：malloc/free/WriteFile/ExitProcess/Sleep/命令行解析/UTF-8 代码页 |
| `runtime/sys_windows.y` | Windows 系统实现：fopen 文件、time、rand、数学（msvcrt / kernel32 导入） |
| `runtime/plat_linux.y` | Linux 平台层：mmap 分配器、write/exit_group/nanosleep/getpid 系统调用 + YI 版 memcpy/memset |
| `runtime/sys_linux.y` | Linux 系统实现：open/read/lseek 文件、clock_gettime、LCG 随机数、YI 自实现数学 |

### 内置类型运行时（根目录 `runtime/`）

正式编译器不再链接 `bootstrap/libyirt.a`：`yi` 在收集源文件时自动追加
`runtime/core.y`、`array.y`、`list.y`、`map.y`、`set.y`、`buffer.y`、
`bytes.y`、`error.y`、`event.y`、`sys.y` 以及按目标系统选择的
`plat_<os>.y`、`sys_<os>.y`（输入里已包含 `runtime/` 则跳过），
于是内置类型的实现与用户程序编进同一个目标文件。运行时文件不再带 `rt_` 文件名前缀
（函数名仍以 `rt_` 开头，便于与用户函数区分）。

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

### 并发与网络：`thread` / `sync` / `net`

三个包都是用 YI 写的薄封装，底层只依赖 `extern function`（Windows：kernel32 / ws2_32）
或 `Sys.call` 系统调用原语（Linux），不引入任何 C 运行时代码。

```yi
// 线程：线程体是无参函数，函数名当值即为入口地址
function worker(): void { ... }
var h = Thread.start(worker)     // 0 表示创建失败
Thread.join(h)
Thread.sleep(50)

// 锁 / 信号量 / 事件
var m = new Mutex()              // m.lock(); ...; m.unlock(); m.dispose()
var s = new Semaphore(0, 8)      // s.wait(); s.post(1); s.dispose()
var e = new SyncEvent(true, false)  // e.set(); e.reset(); e.wait(ms) → 0 超时 / 非 0 已置位

// TCP（阻塞式）
Net.startup()
var srv = Net.listen(8899, 4)    // 失败返回负数
var c = Net.accept(srv)
Net.send(c, "hello")
var got = Net.recv(c, 256)
Net.close(c)
Net.close(srv)
```

| 目标 | thread | sync | net |
| --- | --- | --- | --- |
| windows | `CreateThread` / `WaitForSingleObject`，**实测** | `CRITICAL_SECTION` / `Semaphore` / `Event`，**实测** | `ws2_32`（`socket/bind/listen/accept/connect/send/recv`），**实测（回环 8899）** |
| linux | 不支持（`start` 返回 0；线程需要 TLS/futex 原子），`sleep/currentId/exit` 可用 | 无保护降级（`lock/unlock` 空操作） | `Sys.call`（41/42/43/49/50/44/45/3），仅编译校验 |
| none（裸机） | 不支持 | 不支持 | 全部返回失败 |

线程入口靠"函数名当作值 = 函数地址"加内建 `Call(addr)` 间接调用实现
（`AsmBackend.callPtr`：x64/x86/arm64/arm/riscv 各一套指令），因此不需要函数指针类型系统。

```bash
# 综合测试（4 线程 × 20000 次加锁累加 + 信号量 + 事件 + TCP 回环）
./build/yi.exe modules/thread/thread.y modules/sync/sync.y modules/net/net.y \
               examples/apps/51_thread_net.y -o build/t51.exe && ./build/t51.exe
# counter 80000 / event 0 1 0 / echo echo:hello / done
```

> `sync` 的事件类名是 `SyncEvent`：根目录 `runtime/event.y` 已有 `Event`，同名会被覆盖。

## 七、示例 `examples/`

全部示例都用 `bash examples/run_all.sh` 编译 + 运行，并与 `examples/expect/*.expect`
逐行比对（58 个示例跨平台示例全部通过；`51_thread_net` 依赖 Windows 线程/套接字，单独测试）。目录按用途分组：

| 目录 | 内容 |
| --- | --- |
| `examples/*.y` | 早期综合示例：`hello` / `calc`（表达式求值）/ `collections` / `stdlib_demo` / `platform`（平台后缀 + `--test`）/ `unixdemo` |
| `examples/basics/` | 语法逐项覆盖（01-27）：变量与类型、运算符、控制流、`switch`、函数、默认与命名实参、字符串、数组、Map/Set、类、继承、接口、泛型、枚举、`alias/is/as`、`defer/using`、`struct`、嵌套集合、循环模式、位运算、字符串拼装、浮点、属性访问器、泛型函数、inline、优化器语义 |
| `examples/stdlib/` | 标准库逐模块覆盖（20-31）：`string_ext` / `array_ext` / `math` / `time` / `file` / `path` / `json` / `base64` / `log` / `testing` / 运行时容器（Buffer/Bytes/Event/Error） |
| `examples/apps/` | 综合应用（32-51）：词频统计、矩阵、埃氏筛、逆波兰计算器、栈与队列、链表、CSV 报表、银行账户、库存、JSON 配置、五种排序、图形面积、文本统计、迷宫 BFS、表达式求值、质因数分解、统计量、微基准、待办清单、**多线程 + 锁 + 信号量 + 事件 + TCP 回环（`51_thread_net`）** |

```bash
bash examples/run_all.sh            # 全量校验（58 个）
bash examples/run_all.sh --update   # 生成/更新期望输出
```

## 八、`yi` 支持的语言子集

已支持：`var/let/const`、`function`、`class`（字段、`init`、方法、`override`、
`super.init`/`super.method`、静态方法、`get/set` 解析）、`struct`（字段公开的数据结构，
与 class 同一套布局与语义）、`interface`（隐式实现、接口表派发）、
`enum`（显式与自增值）、完整表达式（算术/比较/逻辑/位运算含 `<<` `>>`/三元/强转/成员/
下标/调用/`new`/数组与映射字面量）、`if/else`、`while`、C 风格 `for`、`for in`（Range/
Array/Set/Map/string）、`break/continue/return`、**`switch`（整数/字符串/枚举、多值
`case`、`default`、不贯穿、`break`）**、`test "..."`、`print/assert/panic`、
`Math/Number/Date/Timer/os/File/Array.from/Set.from` 命名空间与集合/字符串方法、
`Buffer`（字节缓冲：`writeUint8/16/32/64`、`get*`、`set*`、`appendBytes`、`textAt`、
`length`、`resize`、`clear`）与 `File.readBytes/writeBytes/appendBytes`、
`extern function`（C ABI 外部函数声明）、`Memory.load/store/load8/store8/f64Bits/bitsF64`
（裸内存原语，运行时自举实现用）、顶层 `var` 全局变量、`class X<T>` 泛型类（类型参数
按**擦除**处理：`T` 的运行时表示是指向 16 字节装箱值的指针，泛型字段占 16 字节）、
`List<T>`（等同 `Array<T>`）。

新增语法（本轮补齐）：

| 语法 | 形式 | 说明 |
| --- | --- | --- |
| `switch` | `switch v { case 1, 2: ... default: ... }` | 整数/枚举按字比较，字符串按内容比较；分支不贯穿 |
| `alias` | `alias DeviceId uint32` / `alias Cb function(int): void` | 类型别名不产生运行时类型；函数类型别名登记为 `callback` 类型 |
| `is` / `as` | `x is Rect` / `x as Rect` | 沿类型描述符链判定（接口走接口表）；`as` 失败即 `panic` |
| 默认参数 | `function f(a: int, b: int = 2)` | 调用点自动补齐默认表达式 |
| 命名实参 | `f(b: 3, a: 1)` | 按形参名重排，可与位置实参混用 |
| `defer` | `defer print("收尾")` / `defer { ... }` | 函数出口按后进先出执行（`return` 也会执行） |
| `using` | `using f = open(...) { ... }` | 块结束调用 `dispose()`（其次 `close()`） |
| `throw` | `throw "消息"` / `throw errObj` | 走运行时 `panic`（错误对象取 `message()`），进程退出码 2 |
| `struct` | `struct Point { var x: int = 0 ... }` | 与 class 同一套语义（引用语义；值语义见限制） |
| 属性访问器 | `get fahrenheit(): int { ... }` / `set fahrenheit(v: int) { ... }` + `t.fahrenheit` | `obj.prop` 读走 `get_prop()`，`obj.prop = v` 与 `+=` 等复合赋值走 `set_prop(v)`（先 get 再 set）；只读/只写访问会报 S0022/S0021 |
| 泛型函数 | `function firstOf<T>(a: Array<T>): T` | 调用点按实参类型推断 `T`（也支持 `Array<T>` 一层解构）；擦除实现，函数体只生成一份 |
| `inline` | `inline function add1(x: int): int { return x + 1 }` | 优化器在调用点展开（限"函数体只有一条 `return <表达式>`"的顶层函数，见第十二节优化器） |
| 函数名作值 | `var fp = hello` | 顶层函数名在表达式位置求值为**函数地址**（`int`），可存变量/传参 |
| `Call` | `Call(fp)` | 按函数地址间接调用（无参、返回 `int`），后端对应 `callPtr`；线程入口桩用 |
| 包名 | 文件位于 `modules/<包>/` | 声明符号带包名前缀（见第六节） |

> `Array/Map/Set/List/Buffer/Bytes/Error/Event` 不是编译器内建类型，而是
> 根目录 `runtime/` 下用 YI 写的类（前四者是泛型类，类型参数按擦除处理）。
> 它们**只有类、没有任何 `rt_*` 自由函数**：下标、`for in`、数组/映射字面量等语法糖
> 由代码生成直接调用 `get/set/add/length/keys/values` 等方法（类内部只依赖
> `rt_alloc`/`rt_memcpy`/`rt_box_copy`/`rt_string_eq` 等 `core.y` 原语）。

> 泛型约定：`T` 的值在运行期是 16 字节装箱值的**地址**。runtime 包内的代码允许把
> 裸指针直接当泛型值传（如 `map.keys()` 把条目地址交给 `Array.add`）；runtime 之外的
> 代码传值给泛型形参时由代码生成自动装箱，读泛型字段/返回值时按标签拆箱
> （字符串走 `rt_box_text` 分派，整数/浮点/对象取载荷）。

> `any` 在代码生成中是 8 字节原值（无静态标签）；装箱输出时由运行时
> `yi_box_auto` 按堆地址范围区分"对象指针 / 整数"，因此 `print(anyValue)` 不会崩。

尚未实现（对照 `docs/YI语言设计文档v1.0.md`；标注"诊断"的会给出明确报错）：

- 语句：`try/catch/finally`（诊断）、解构声明（诊断）
- 函数：泛型约束 `where T: I`（诊断）、Lambda/捕获闭包（诊断）、
  `Callback` 类型的函数指针调用、函数重载（同名后者覆盖）、可变参数 `...`
  （泛型函数本体已支持：`function f<T>(...)`，擦除实现，`T` 不能直接参与算术/比较）
- 类型：`Ptr<T>`/`&`/`*`/`unsafe`、固定长度数组 `T[N]`（按动态数组处理）、
  `Object` 根类型（现按 `any` 处理）、`int8/16/32`、`float32` 的独立宽度
  （现统一为 64 位存储）
- 类与接口：泛型 Interface、接口聚合（接口嵌入其它接口）、可见性与 `weak`
  检查、`override` 校验、`deinit/dispose` 与 ARC（现为无操作，`using` 显式调用 `dispose`）
  （属性访问器已接线：见第八节语法表）
- 并发与事件：`async/await/run`、`Task`、事件总线（多线程与锁见第六节的
  `thread` / `sync` / `net`；`runtime/event.y` 的 `Event` 只有 `set/reset/isSet/wait/waitTimeout`）
- 模块与互操作：真正的 `import/export`（现为多文件合并 + `yi.mod` 描述工程，
  `export` 仅记标志）、导出为 C ABI、Struct/Ptr 的 C 映射、Callback→C 函数指针、
  链接外部静态库
- 集合：函数式方法 `map/filter/reduce`（无 Lambda 前无法提供）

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

没有 xmake 时可直接用 gcc（与 xmake 的 release 配置等价）：

```bash
cd bootstrap && gcc -O2 -std=c11 -D_CRT_SECURE_NO_WARNINGS -DYI_VERSION='"0.2.0"' \
  -Isrc -Iruntime src/*.c -o bs-yi.exe -L. -lyirt
```

> `bs-yi.exe` 不进版本库（`.gitignore` 里的 `*.exe`），首次构建请先按上面的命令生成。
> `gen.c` 的 `node_has_defer` 用单遍线性遍历（旧实现对兄弟链重复递归，深层 `else-if`
> 链会指数级放大导致卡死）。

`yi` 的回归：`bash examples/run_all.sh` 覆盖 58 个示例（语法逐项 + 每个标准库模块 +
综合应用），全部编译运行通过并与 `examples/expect/*.expect` 输出一致（另有
`51_thread_net` 依赖平台线程/套接字，不进入跨平台回归，见第六节）；`--test` 用例
通过；自举 stage-2/stage-3 字节一致；`bootstrap/tests/e2e/t01_basic` 与
`t02_string_collections` 用 `yi` 编译后输出与 `.expect` 完全一致（`t03/t04` 用到
Lambda/闭包等 `yi` 尚未实现的语法，由 `bs-yi` 覆盖）。

内置类型运行时（`runtime/`）随每个程序一起编译：Windows 产物的导入表只含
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
3. `runtime/` 的 Linux 版只在 x86-64 上接通（`Sys.call` 的实参寄存器与
   `syscall` 指令都是 x86-64 约定）；其它架构的运行时需要各自的语言层适配。
4. 自研 PE 链接器暂不生成 `.reloc`（不支持 ASLR，固定基址 0x140000000）；
   ELF 链接器固定基址 0x400000、两个 PT_LOAD、不带节表（`.shstrtab` 未输出）。
5. 不做 ARC 回收（生成代码不插入 retain/release），长生命周期程序会持续增长内存。
6. 无优化 pass：每个表达式都落栈槽，未做寄存器分配。
7. `.yar` 打包与 `alink/adump/afmt/alint/atest/abind` 等工具未实现。
8. `bs-yi` 的异常展开用 Win64 汇编恢复上下文（无 DWARF `.eh_frame`）。
9. 模块系统是"多文件合并为一个编译单元"，尚无独立编译 + 链接的模块边界。
10. `Bytes` / `Error` / `Event` 已在 `runtime/bytes.y|error.y|event.y` 实现为类（kind 6 / 8 / 9，布局与打印约定一致），
    但语言层尚无异常（`try/throw`）与事件总线语义。

## 十二、性能基准

`benchmarks/` 用同一套算法分别实现 C / Go / YI 十二个基准，覆盖整数运算、递归、
动态数组、哈希表、字符串、排序、矩阵、对象派发、浮点、字节缓冲、筛法与字符串键哈希：

| 基准 | 主要压力 | 默认规模 |
| --- | --- | --- |
| `loop` | 64 位整数乘加、取模 | 80,000,000 |
| `fib` | 递归调用（栈帧、调用约定） | fib(36) |
| `array` | 动态数组扩容、遍历、随机下标读写 | 12,000,000 |
| `map` | 整型键哈希表插入与查找 | 1,500,000 |
| `string` | 短字符串构造与字符访问 | 1,200,000 |
| `sort` | 快排递归 + 大量数组读写 | 1,200,000 |
| `matrix` | N×N 三重循环乘加 + 索引计算 | 450（约 9100 万次乘加） |
| `obj` | 对象分配 + 接口/虚表派发 | 8,000,000 |
| `float` | 双精度 `sqrt`、乘加、浮点转整数 | 20,000,000 |
| `bytes` | 字节缓冲写入 + 小端 32 位批量读取 | 28,000,000 |
| `sieve` | 埃氏筛字节标记表 + 素数求和 | 20,000,000 |
| `hashstr` | 字符串键构造、哈希、插入与查找 | 800,000 |

```bash
bash benchmarks/run.sh                 # 运行时基准，3 次取最小值
REPS=5 SCALE=2 bash benchmarks/run.sh  # 调整重复次数与规模
BENCHES="matrix bytes" bash benchmarks/run.sh   # 只跑指定项
bash benchmarks/compile.sh             # 编译器自身吞吐（缓存冷热 / -O0..-O3/-Os）
```

输出 `benchmarks/RESULTS.md`（运行耗时、构建耗时、相对 C 倍率、三语言校验值一致性）
与 `benchmarks/RESULTS_COMPILE.md`（编译耗时、词法单元数、万词法/秒）。

当前机器（gcc 10.3 `-O2` / go 1.27 / 自举 `yi` 默认 `-O2`）相对 C 的倍率：整数循环 1.8x、
递归 1.6x、排序 2.0x、整型哈希表 2.1x、字符串键哈希表 2.0x、埃氏筛 2.7x、对象派发 1.1x、
动态数组 4.2x、字符串构造 3.2x、浮点 4.4x、字节缓冲 4.6x、矩阵 5.4x。
编译器自身：`hello` 冷/热缓存 254/136 ms，13 个模块库的输入 395/204 ms，
自编译整份编译器（13 万词法单元）前端 451 ms、全流程 `-O0` 2.96 s / `-O2` 3.60 s
（优化器约占 18%），前端吞吐约 28.7 万词法/秒。

### 已做的运行时/代码生成优化

| 优化 | 位置 | 说明 |
| --- | --- | --- |
| bump 分配器 | `runtime/core.y` `rt_alloc` | 按 1 MiB 整块向平台取内存，块内只做指针上移（16 字节对齐）；单次分配从 malloc 的链锁开销降到约 6 条指令，`rt_free` 为空操作 |
| 字符串格式化一次分配 | `runtime/core.y` `rt_string_from_i64` | 数字从缓冲尾部向前写，最后前移数据指针，不再产生临时缓冲 |
| 哈希表单次探测 | `runtime/map.y` `probe` | 一次探测同时得出"同键槽/空槽"，`set/get/has/delete` 不再各探测两遍；取模改为 `cap` 恒为 2 的幂的掩码；`hashBox`/`sameBox` 内联进探测循环 |
| 数组扩容 | `runtime/array.y` `reserve` | 旧缓冲正好位于 bump 顶部时原地向后延伸，免申请免拷贝；`add/insert/reverse` 直接搬 16 字节装箱值，不再调用 `rt_box_copy` |
| 下标读写内联 | `compiler/codegen.y` `inlineArrGet/inlineArrSet` | 静态类型为 `Array` 时，`a[i]` / `a[i] = v` 直接展开为"取长度 + 越界分支 + 元素地址"，省掉一次方法调用 |
| `length` 内联 | `compiler/codegen.y` `genMember` | `a.length`（Array）与 `s.length`（string）直接读对象头偏移 32 |
| 更大的临时区与栈 | `compiler/codegen.y` `genFunc`、`compiler/pe.y` | 表达式临时槽 64 → 128，PE 栈保留 1 MiB → 8 MiB（编译器自身递归更深） |
| AST 优化器 | `compiler/opt.y` | 多 pass 管线：常量折叠/代数化简/常量分支/字面量拼接、局部常量传播、死代码消除、2 的幂强度削弱、`inline` 展开；`-O0/-O1/-O2/-O3/-Os` 分级（详见"优化器"一节） |

与最初基线相比（同一台机器）：字符串 5.1x → 3.2x、快排 3.3x → 2.0x、
动态数组 5.6x → 4.2x、整型哈希表 2.0x → 2.1x；编译器自举一次（含 runtime）约 3.0s。
