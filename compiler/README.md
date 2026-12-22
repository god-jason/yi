# compiler —— 正式编译器 `y`（自举，YI 语言实现）

`compiler/` 是 YI 语言的正式编译器：**它自己也是 YI 程序**，不依赖 C 运行时、
不调用外部汇编器/链接器 —— 词法、语法、语义、类型布局、五个架构的机器码编码
（每个架构自带汇编器）、COFF 目标文件读写、Windows PE32+ 与 Linux ELF64 链接
全部由 YI 代码完成。产出 `bin/y.exe`，可自举。

```
源文件收集（平台后缀 + modules/runtime/ 自动并入）
  → 词法 → 语法（完整 AST）→ 语义（类型/布局/虚表/接口表）
  → 机器码编码（各架构汇编器，直接写 COFF 目标文件）
  → 自带链接器（合并节 + 导入表 → PE32+；或合并节 → ELF64 静态可执行文件）
```

## 一、构建

```bash
bash compiler/build.sh        # 根目录执行
# bootstrap/by.exe（stage-0）→ compiler/build/y0 → y1 → y2 → y3（cmp 不动点）→ bin/y.exe
```

- 中间产物与库缓存在 `compiler/build/`（`y0..y3`、`cache/`、`tmp/`）。
- 也支持在 `compiler/` 目录下按 [y.mod](y.mod) 构建：`../bin/y.exe`（输出 `../bin/y.exe`）。
- `stage-2` 与 `stage-3` 产物字节一致（自举已收敛），构建脚本用 `cmp` 校验。

## 二、文件

| 文件 | 职责 |
| --- | --- |
| [main.y](main.y) | 命令行（`build`/`clean` 子命令）、源文件收集、管线编排、按包分单元编排、汇编/链接驱动、`.dbg` 输出 |
| [lexer.y](lexer.y) | 源文件读取（`SourceText`）+ 词法单元模型（`TokenKind`/`Token`）+ 词法器 |
| [parser.y](parser.y) | AST + 递归下降解析（表达式优先级、语句、类/接口/枚举成员） |
| [sema.y](sema.y) | 类型系统、符号表、类布局（字段偏移/虚表槽/接口表）、接口 id（名字哈希）、内置函数 |
| [codegen.y](codegen.y) | 指令无关的代码生成（ABI 抽象、装箱、虚调用、接口派发、数据段） |
| [backend.y](backend.y) | `AsmBackend` 接口 + 后端工厂 |
| [backend_x64.y](backend_x64.y) | x86-64（Win64 / SysV）：整数 `rcx..` 或 `rdi..`，浮点 `xmm0-7` |
| [backend_x86.y](backend_x86.y) | x86-32（i386 cdecl） |
| [backend_arm64.y](backend_arm64.y) | arm64（AArch64 / AAPCS64） |
| [backend_arm.y](backend_arm.y) | armv7（AAPCS + VFP） |
| [backend_riscv.y](backend_riscv.y) | riscv64（LP64） |
| [platform.y](platform.y) | `Platform` 接口 + Windows / Linux / Darwin 三个平台实现 |
| [asm_x64.y](asm_x64.y) | **x86-64 汇编器**（两遍式：标签/重定位、SIB 寻址、SSE、syscall） |
| [asm_x86.y](asm_x86.y) | **x86-32 汇编器**（ModRM/SIB、SSE、`int $0x80`；与 GNU as 逐字节核对过） |
| [asm_arm64.y](asm_arm64.y) | **arm64 汇编器**（定长 4 字节：立即数展开、`adrp/add`、`ldp/stp`、分支、VFP） |
| [asm_arm.y](asm_arm.y) | **armv7 汇编器**（A32 + VFPv3、条件后缀、`ldr =sym` → `movw/movt`） |
| [asm_riscv.y](asm_riscv.y) | **riscv64 汇编器**（R/I/S/B/J 型编码、`la`、浮点 D 扩展、`ecall`） |
| [coff.y](coff.y) | **COFF 读写**：目标文件写出（节/符号/重定位/字符串表）与读入（x64/x86/ARM64/ARM/RV64） |
| [pe.y](pe.y) | **PE 链接器**：符号解析、重定位、导入表（msvcrt/kernel32/ws2_32）、PE32+ 输出 |
| [elf.y](elf.y) | **ELF 链接器**：两个 PT_LOAD 段、REL32/ADDR64 重定位、`_start` 桩 |
| [target.y](target.y) | 目标矩阵与 ABI 描述（架构 × 系统），`--arch` / `--platform` 名字规范化 |
| [mod.y](mod.y) | `y.mod`（YAML 子集，兼容旧名 `yi.mod`）解析：工程名/默认目标/入口/源文件（支持 `*.y`、`**/*.y` 通配符）/模块 |
| [cache.y](cache.y) | 库编译缓存 `.yar`：源文件指纹 + COFF 对象读写（runtime 与 modules 免重编译） |
| [opt.y](opt.y) | AST 级优化器：常量折叠、代数化简、常量分支消除、字面量拼接（`--no-opt` 关闭） |
| [consts.y](consts.y) | 编译期常量：装箱 tag、对象字段偏移、符号前缀 |
| [diag.y](diag.y) | 诊断收集与打印（错误码、行列、摘要） |

## 三、用法

```bash
./bin/y.exe build                                  # 按当前目录的 y.mod 编译工程
./bin/y.exe clean                                  # 清理库缓存 .yar、输出文件（含 .dbg/.map）与中间产物
./bin/y.exe clean --cache-dir=build/mycache        # 只清理指定缓存目录
./bin/y.exe run examples/hello.y                   # 编译并立即运行（产物在 compiler/build/tmp）
./bin/y.exe run examples/hello.y -- a b            # -- 之后的参数传给目标程序
./bin/y.exe run examples/hello.y --memleak         # 同上，并做内存泄漏检测
./bin/y.exe examples/hello.y -o out/hello.exe                       # 自带汇编 + 自带链接
./bin/y.exe examples/hello.y --arch x64 --platform linux -o out/hello   # 静态 ELF64
./bin/y.exe examples/hello.y --arch x86 --platform windows --emit=obj -o out/hello.o
./bin/y.exe examples/hello.y --target=x64-linux -o out/hello       # 兼容写法
./bin/y.exe --list-targets
./bin/y.exe                                                        # 用 y.mod 的入口与源码构建
./bin/y.exe --emit=tokens examples/hello.y
./bin/y.exe --emit=ast    examples/collections.y
./bin/y.exe --emit=asm    examples/hello.y -o out/hello
./bin/y.exe --emit=check  --platform linux examples/unixdemo.y
./bin/y.exe --lib modules/log/log.y -o out/log.yo
./bin/y.exe --test examples/platform.y -o out/platform_test.exe
./bin/y.exe -v --keep examples/calc.y -o out/calc.exe
./bin/y.exe --no-cache examples/calc.y -o out/calc.exe     # 关闭库缓存
./bin/y.exe --no-opt  examples/calc.y -o out/calc.exe      # 关闭优化器
./bin/y.exe -O2 examples/calc.y -o out/calc.exe            # -O0/-O1/-O2/-O3/-Os
./bin/y.exe --noabi examples/hello.y -o out/hello.elf      # 裸机 ELF（无 CRT/系统调用）
./bin/y.exe --cache-dir=build/mycache examples/calc.y -o out/calc.exe
```

### `y run` 与内存泄漏检测（`--memleak`）

`y run` 等价于「编译 + 执行 + 透传退出码」：产物固定落在 `compiler/build/tmp/run_<名>`，
编译器自身的提示信息在非 `-v` 时不打印，程序输出与退出码原样返回（可直接用于脚本断言）。

`--memleak` 打开运行时的**存活块记账**：`rt_alloc`/`rt_free` 维护一张开放寻址哈希表
（键 = 块头地址），`main` 主体开始前记一次基线，退出时只报告基线之外仍未释放的块：

```
yi: [leak] 运行期新增未释放 0 个块，0 字节（对象 0 个，超 64KiB 大块 0 个；启动基线 0 个块）
yi: [leak] 未检测到内存泄漏
```

有泄漏时给出大小分布、类型分布（按对象头 kind）与类分布（按描述符里的类名）：

```
yi: [leak] 运行期新增未释放 202 个块，12960 字节（对象 202 个，…）
yi: [leak] 大小分布： 32B×1 64B×200 128B×1
yi: [leak] 类型分布：Object×200，String×1，Raw×1
yi: [leak] 类分布：Node×200，RtObj×1
```

判定方法：同一程序跑不同规模的负载（如 `-- 1` 与 `-- 1000`），**数量不变**说明没有泄漏，
只增不减即为泄漏（典型是循环引用 —— 引用计数回收不了，需要 `weak` 手工断开）。
记账只在开启 `--memleak` 时进行，普通构建没有任何额外开销；报告档位的"启动基线"
把运行时常驻对象与全局变量排除在外，避免误报。

编译器自己也会在编译产物写完后**显式释放编译期结构**（`releaseCompileState`：断开
AST 的 a/b/c/d/kids/params/tref/ty/sym、符号表的 decl/defNode/owner/ty、类表的成员表），
再让 `--memleak` 的报告统计。设置 `YI_KEEP_STATE=1` 可跳过释放（排查"释放后行为变化"时用）。

> ARC 现状：`rt_retain` / `rt_release` 是真实计数（对象头 +8 是 rc，+16 是内置 kind
> 标记），归零后的 `rt_destroy` 会归还字符串 / Buffer 的 data 缓冲、Vector/Map/Set
> 的 data 与元素，并把对象块挂回分配器的空闲链表。
>
> 逐点回收**始终开启、不提供关闭开关**：引用计数归零即归还 data 缓冲、容器元素
> 与对象块（见 `modules/runtime/gc.y`）。
> 代码生成侧的归属规则已经完整（写入方 retain、调用返回值由调用方接管、返回值
> 移动语义、容器 `get`/`last` 返回借用值时补 retain、数组元素写入 retain）。
>
> 已经修掉的"少 retain"（打开回收后都会段错误，`g_arc_dbg` 只报正常的 `rc0`、
> 没有 `over-release`，即对象被提前回收后被复用）：
>
> * `rt_mem_as_string` 这类**位直通内建**的返回值被当成"自有值"：接收方不 retain
>   却在作用域结束 release，把容器内部仍持有的字符串减到 0（`codegen.ownsResult`
>   现在把 `yi_mem_asstr` 判为借用）。
> * `String.split` 用 `str_box(substring(...))` 把新串塞进 `Vector<string>`：装箱
>   不 retain，调用方随后归还临时量，元素就成了悬垂指针（改为 `vec_add_str`，
>   由一个临时箱写入后立即归还，元素计数由容器持有）。
> * `Buffer` 的类型 kind 是 `"buffer"`，`isArcTy` 只认 `"buf"`，于是 Buffer 字段
>   赋值完全没进 ARC：`this.buf = new Buffer()` 直接把新建值存进字段、又把临时
>   计数还掉，字段指向已回收对象（`X64Asm.code` 因此变成别的对象，虚派发踩空）。
> * `Map.get/delete/has` 里 `pr & 1 == 0` 的优先级（`==` 先结合）让"空槽"分支
>   永远不成立，`get` 会把空槽的装箱值当命中返回（`delete` 也会删空槽）。
> * **泛型字段**（`var value: T`）赋值走 `Any.copy` 整箱复制、不 retain 引用载荷：
>   `new Box<string>("文本")` 的字段指向已被归还的临时串（读出来是空串）。新增
>   `Any.copyHold` 在持有者槽位复制时补一次 retain。
> * **接口值**（kind `"iface"`）不在 `isArcTy` 里：`g_logger = new X()` 存进接口
>   全局后不 retain，随后的临时量归还会把它销毁，下一次接口派发查 itab 就踩到
>   已回收对象（`rt_itab` 里 `desc` 读到字符串内容）。现在 iface 按引用类型计数。
>
> 还有一个"少 retain"是**泛型容器的内联下标写**：`v[i] = x` 走内联写元素，
> 判定要不要补 retain 用的是 `target.ty`，而泛型 `Vector<T>` 的下标类型是擦除后的
> `T<X>`（`isArcTy(gen)` 为 false），于是新元素没有计数，容器析构时把元素多减一次
> → 元素被提前释放、内存被复用（表现为编译器在代码生成阶段读到坏寄存器名，写出
> `movq :, %rax` 这样的非法汇编）。现在改为按**容器元素类型**判定，并从 16 字节箱
> 里取载荷补 retain（`codegen.genAssign` 的 index 分支）。
>
> 修掉之后自举链**全程开启回收**（`compiler/build.sh` 不再传 `--arc-off`）。
>
> 打开回收后的收益很大：自举编译峰值从 ~4.0 GB 降到 **884 MB**（累计分配仍是
> 4.8 GB，但空闲块会被复用），因此修掉这类少 retain 是把自举内存压到 1 GB 以内
> 的关键（10 万次字符串循环的实测从 200002 个块降到 2 个块）。
>
> 另外注意：runtime 文件的**全局初始化器不参与入口初始化**（`var x: int = 0x…` 不会
> 生效），运行时里带初值的开关与块标记必须在 `rt_init()` 里显式赋值，否则标记会
> 退化成 0，`rt_free` / `rt_is_obj` 的校验形同虚设。

### 自带汇编器与链接器

```
汇编文本（受限 GAS 子集）
  → asm_x64/asm_x86/asm_arm64/asm_arm/asm_riscv   机器码字节 + 待定符号
  → coff.y                                        COFF 目标文件（节 + 符号表 + 重定位）
  → pe.y      [windows x64]  应用 REL32/ADDR64/ADDR32NB、合并节、RVA、导入目录
                             （ILT+IAT+hint/name）、入口桩（.ctors → main → ExitProcess）
  → elf.y     [linux x64]    应用 REL32/ADDR64、合并 .text/.rodata/.data、
                             2 个 PT_LOAD（RX + RW）、_start 桩（argc/argv → main → exit_group）
```

- 导入符号按 `__imp_X`（IAT 槽）与 `X`（`jmp [IAT]` 形参）两种形态自动生成，
  DLL 按名字归类（`kernel32.dll` / `msvcrt.dll` / `ws2_32.dll`），不解析导入库。
  导入顺序按重定位扫描顺序固定 → 构建可复现（自举不动点依赖这一点）。
- Windows 运行时只依赖 msvcrt/kernel32 的真实导出；整数/浮点格式化、`%g` 风格输出、
  参数解析（`GetCommandLineA`）都由 YI 运行时自己实现。
- Linux 运行时不依赖 libc：全部走 `rt_sys_call`（codegen 直接编码 `syscall`），
  分配器按块 `mmap`，`memcpy/memset/memcmp/strlen` 与 `sqrt/exp/log/pow/sin/cos/tan`
  都是 YI 实现 → 产物是无解释器、无动态依赖的静态 ELF64。
- 目标文件/PE 可用 `objdump` 校验，ELF 可用 `readelf -h/-l` 校验；
  各架构汇编器的机器码用 capstone/objdump 反汇编回读核对（x86-32 另与 GNU as 逐字节比对）。

### 接口抽象设计

代码生成只面向"栈槽 + 抽象操作"，机器相关差异全部收敛到两个接口：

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
    sym/osName/exeSuffix          //   符号装饰、可执行后缀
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
- ARC：局部变量/字段/全局/闭包捕获/容器元素持有计数，作用域退出、字段覆写、容器销毁、
  返回值与临时量处插入 `rt_retain`/`rt_release`。归属规则是"转移/接管"模型：
  `new`、字面量、字符串 `+`、`(string)` 转换、**返回引用类型的调用**都由使用方接管，
  返回本作用域局部变量走移动语义（不 retain、也不再在作用域末尾 release）；
  容器 `get`/`last` 返回借用值时由容器侧补一次 retain，让调用方可以安全接管。
  循环引用不回收（需 `weak` 或追踪式 GC）。详见 [modules/runtime/core.y](../modules/runtime/core.y)。

#### 容器元素访问（`elemAddr`）

容器（`Vector`/`Array`/`Set`）的下标访问原先由一串抽象操作拼出来（取 len、两次带符号
边界判断、取 data、取常数 16、乘、加、搬地址），一次访问要 25 条以上指令。现在收敛为
一条后端操作 `elemAddr(coll, idx, stride, dst, lbad)`：

- `len = coll[32]`；用**无符号**比较 `idx >= len` 一次判掉 `idx < 0` 与 `idx >= len`；
- `dst = coll[48] + idx * stride`；
- 越界跳到 `lbad`，由调用点决定语义（读 → `rt_nil_box()`，写 → 直接跳过）。

步长由调用方给出，因此同一套指令覆盖三种布局：

| 容器 | 元素布局 | stride |
| --- | --- | --- |
| `Vector<T>` / `Set<T>` | 16 字节装箱值（tag@0 / payload@8） | 16 |
| `Array<T>`（`int[]`/`byte[]` 等原生数组） | 紧凑存放，宽度在对象头 `ESz@56` | 走 `elemAddrN` |
| `Buffer` / `string` | 1 字节 | 1 |

`inlineArrGet` / `inlineArrSet` / 原生数组下标读写与 `for x in arr` 遍历、以及
`String.charCodeAt` / `Buffer.getUint8` 内联都走它，语义分别与 `Vector.get`/
`Vector.set`/`String.charCodeAt`（越界 -1）/`Buffer.getUint8`（越界 0）一致。
非 x64 后端用各自指令集实现同一语义（注意内置汇编器只接受寄存器操作数，且移位只支持
`%cl` 计数形式，所以元素偏移用乘法算）。

> 窄宽度写（指针解引用 `*(Ptr<byte>)p = b`、1/2/4 字节字段与数组元素）受 x86 编码限制：
> 源值必须是 `%dl`/`%dx`/`%edx`。`storeFldN` 因此把源值搬进 `%rdx`，并且**必须**
> 避开基址寄存器（`cRead2(baseSlot,"%rdx","")` 与 `cRead2(src, rb, "")`）；否则临时槽
> 的"地址被取过"标记会让基址不走缓存，源值又落进同一个寄存器，基址被覆盖成源值。
> `Buffer.setUint8` 的调用点内联暂未启用，先保留方法调用。

#### 寄存器分配（x64 指令选择层）

`backend_x64.y` 在"槽 → 寄存器"这一层做了局部寄存器分配：表达式求值过程中栈槽的值
留在调用者保存寄存器里，避免每个操作数都走内存。

- 寄存器池：`%rax %rcx %rdx %r8 %r9 %r10 %r11`（全部调用者保存，不需要在调用点
  额外保存/恢复；`%rbx/%rsi/%rdi/%r12-15` 属于被调者保存，不用）；
- 映射表：`c_slots`（槽号）/ `c_regs`（寄存器）/ `c_dirty`（寄存器里的值是否比栈上新）；
  `c_addr` 记录"地址被取过"的槽，这些槽永不进缓存（可能被指针写入）；
- 读：`cRead(slot)` 命中则零指令返回，否则 `movq slot(%rbp), %r`（`cAlloc` 优先取空闲
  寄存器，没有空闲就淘汰一个并把脏值落栈）；
- 写：`cBind(slot, reg)` 只改映射并置脏，等汇合点再落栈；
- 落栈时机（`cFlush`）：标签、`jmp`/`jcc`、调用、取地址、返回、函数出口、
  除法/浮点等"写固定寄存器"的指令之前。`movq` 不影响标志位，所以 `cmpq/testq`
  之后可以先落栈再 `jcc`；
- 固定寄存器约定：`setcc` 只写 `%al`、移位计数必须在 `%cl`、`idivq` 用 `%rax/%rdx`、
  `movb` 的字节源必须是 `%dl` —— 这些位置先 `cEvict` 把占用的槽落栈；
- 不变量：每个寄存器最多对应一个槽；映射的寄存器持有该槽当前值；覆盖寄存器前
  必须落栈。任何时刻丢弃映射只损性能、不改语义（前提是脏值先落栈）。

栈上形参落槽（`spillArg`）借 `%rax` 中转，必须先 `cEvict("%rax")`；这是这套方案里
唯一一处"借用固定寄存器但不经过通用助手"的地方，改这里时最容易漏。

浮点值仍走 `xmm0/xmm1` + 内存（未做 xmm 缓存）。

### 编译缓存（`.yar`）

从 `modules/runtime/` 与 `modules/<包>/` 编译出来的目标文件会被缓存，下次编译直接复用：

| 项 | 说明 |
| --- | --- |
| 编译单元 | 用户文件 = 一个单元；`modules/runtime/` = 一个单元；`modules/<包>/` 每个包 = 一个单元 |
| 缓存文件 | `compiler/build/cache/<包>.<目标三元组>.yar` |
| 缓存内容 | `YIAR` 头 + 版本 + 编译器指纹 + 目标三元组 + 每个源文件的内容哈希（FNV-1a）+ COFF |
| 命中条件 | 编译器指纹（`bin/y.exe` 自身映像的 FNV-1a 内容哈希 ^ 全局接口布局签名）+ 目标三元组 + 该包全部源文件内容哈希 |
| 命中效果 | 跳过该包的代码生成与汇编，直接把缓存的 COFF 与用户目标文件一起链接 |
| 失效 | 改任一源文件、换目标（`--arch`/`--platform`）、换编译器、改接口布局后自动重新编译 |

> 接口 id 用 `pkg.name` 的 FNV-1a 稳定哈希（不是顺序号），因此库单元里内嵌的
> itab 与接口派发在不同程序间一致；全局接口布局签名再兜住"同一份库遇到不同接口
> 集合"的情况 —— 这两点是缓存能安全跨程序复用的前提。

### 优化器（AST 级多 pass，`compiler/opt.y`）

`-O2` 默认开启，`--no-opt` 关闭；`-v` 会打印每个 pass 的命中数量：

| pass | 内容 |
| --- | --- |
| 常量折叠 | 算术/比较/位运算/字符串连接的编译期求值 |
| 代数化简 | `x+0`、`x*1`、`x*0`、`!!x`、双重取负等 |
| 常量分支消除 | `if (true/false)`、`while (false)` 死分支删除 |
| 字面量拼接 | 相邻字符串字面量合并 |
| 常量传播 | 局部 `var x = <常量>` 的只读传播 |
| 死代码删除 | `return` 之后的不可达语句 |
| 强度削弱 | 乘/除以 2 的幂 → 移位 |
| inline | 展开"函数体只有一条 `return <表达式>`"的顶层函数 |

## 四、目标矩阵

| 目标 | 状态 |
| --- | --- |
| `x86_64-windows-gnu` | **全链路实测**：汇编 + 链接 + 运行（PE32+，固定基址 `0x140000000`，无 `.reloc`） |
| `x86_64-linux-gnu` | 产出静态 ELF64（两个 PT_LOAD、无 `.interp`、无节表），本机无 Linux 环境，**未实机运行** |
| `x86`（i386） | 只产出 `.o`（PE 链接器未接 32 位重定位） |
| `arm64` / `arm` / `riscv64` | 只产出 `.o`（对应链接器与运行时适配尚未实现） |
| `--noabi`（noos） | 裸机 ELF：无 CRT/系统调用，静态 bump 堆 + 内存输出 |

`--arch` / `--platform` / `--target=<arch>-<os>` / `--list-targets` 选择目标；
平台后缀（如 `foo_windows.y`、`foo_linux.y`）由源文件收集阶段自动筛选。

## 五、语言子集

已支持：`var/let/const`、`function`、`class`（字段、`init`、方法、`override`、
`super.init`/`super.method`、静态方法、`get/set`）、`struct`、`interface`（隐式实现、
接口表派发）、`enum`、完整表达式（算术/比较/逻辑/位运算/三元/强转/成员/下标/调用/
`new`/数组与映射字面量）、`if/else`、`while`、C 风格 `for`、`for in`（Range/Vector/
Set/Map/string）、`break/continue/return`、`switch`（整数/字符串/枚举、多值 `case`、
`default`、不贯穿）、`test "..."`、`print/assert/panic`、`Buffer`、`extern function`、
指针语法 `&x` / `*p` / `p[i]` / `p.f` / `p ± n` / `sizeof(T)` / `(Ptr<T>)addr`（裸内存
读写直接用它，运行时原语 `rt_mem_load/store/...` 已删除）、`rt_mem_as_string`（由
`mem.y` 声明、编译器内联为位直通）、`rt_sys_call`（Linux 系统调用）、顶层 `var` 全局、
`class X<T>` 泛型类（擦除）、`List<T>`。

原内建命名空间（`Math` / `Number` / `Date` / `Timer` / `os` / `File` / `Memory` / `Sys`）
已全部删除，改由模块包提供（名字不带包名前缀）：`sqrt/pow/log…`（modules/math）、
`parse_int/format_float`（modules/strconv）、`now/format_ms`（modules/time）、
`getenv/exec/sleep`（modules/os）、`file_*` / `File`（modules/fs，流式接口）。

语言扩展（按实现阶段）：

| 语法 | 形式 | 说明 |
| --- | --- | --- |
| `switch` | `switch v { case 1, 2: ... default: ... }` | 整数/枚举按字比较，字符串按内容比较 |
| `alias` | `alias DeviceId uint32` / `alias Cb function(int): void` | 不产生运行时类型 |
| `is` / `as` | `x is Rect` / `x as Rect` | 沿类型描述符链（接口走接口表）；`as` 失败 `panic` |
| 默认参数 | `function f(a: int, b: int = 2)` | 调用点补齐默认表达式 |
| 命名实参 | `f(b: 3, a: 1)` | 按形参名重排，可与位置实参混用 |
| `defer` | `defer print("收尾")` / `defer { ... }` | 出口按后进先出执行（`return` 也执行） |
| `using` | `using f = open(...) { ... }` | 块结束调用 `dispose()`（其次 `close()`） |
| `throw` | `throw "消息"` / `throw errObj` | 走运行时 `panic`，进程退出码 2 |
| `struct` | `struct Point { var x: int = 0 ... }` | 与 class 同一套语义（引用语义） |
| 属性访问器 | `get fahrenheit(): int {...}` / `set ...` + `t.fahrenheit` | 读走 `get_prop()`，写走 `set_prop(v)` |
| 泛型函数 | `function firstOf<T>(a: Vector<T>): T` | 调用点推断并**单态化**克隆函数体 |
| `inline` | `inline function add1(x: int): int {...}` | 优化器在调用点展开（限单 `return` 顶层函数） |
| 函数名作值 | `var f = function(): void { hello() }` | 函数类型值按**闭包**表示；裸函数名当值报 `S0062` |
| `rt_mem_fnaddr` | `rt_mem_fnaddr(rt_task_entry)` | 取顶层函数地址（仅运行时/线程入口桩使用） |
| `import` | `import "fs"` / `import "fs" as fs2` / `import "net/http"` / `import "lib/util.y"` | 两种模块形式 + 相对文件；**成员必须带「模块名.」前缀**（`fs.exists(...)`，用 `as` 时用别名；模块名 = 路径末段，`net/http` → `http.`）。**不支持选择性导入**（`import { a } from "x"` 会报语法错误）。裸写模块符号报 `S0068`/`S0069`——**modules/ 下的库代码同样遵守**（只有本包内可裸写，runtime 例外）。前缀后能取类/变量并用于类型位置与 `new`，枚举写成 `包名.枚举名.成员`。包路径只定位**目录**：`"fs"` 取 `modules/fs/` 整个包、`"net/http"` 取 `modules/net/http/` 整个子包（不递归）；指向包内文件的写法（`reflect/type`）是错的，直接 `import "reflect"`。目录先查工程 `modules/` 再查编译器 `modules/`；`./`、`../` 或 `.y` 结尾按相对文件并入。除 runtime 外，其它包都要 import |
| `export` | `export function add(...)` / `export class C {...}` | **跨包可见性**开关；工程自身代码（包名为空）里的 export 另进 Windows PE `.edata` 导出表 |
| `private` | `private function f()` / `private var x` | 顶层：仅本文件可见（`S0064`）；成员：仅本类可见（`S0065`） |
| 注解 | `@meta class User { ... }` | 生成类型元数据表（每字段 40 字节：名字/标签/元素标签/元素2标签/偏移），供反射与 JSON·YAML 编解码使用 |
| `extern "C"` | `extern "C" function puts(s: int): int` | 与 `extern function` 等价 |
| `async`/`await` | `async function f(n: int): int` / `await t` | **尚未实现**（只保留语法说明；当前写 `async`/`await` 会报 `P0001`，请按普通阻塞函数书写） |
| `deinit` | `deinit() { ... }` | 对象局部变量离开作用域时逆序自动调用 |
| `weak` | `weak var w = obj` / `weak var w: T = nil` | 非拥有引用，离开作用域不触发 deinit |
| 包名 | 文件位于 `modules/<包>/` | 符号带包名前缀：函数 `_YI_F_<包>_<名>`、方法 `_YI_M_<包>_<类>_<方法>`、类型 `_YI_T_/VT_/IF_/META_<包>_<名>`、全局 `_YI_G_<包>_<名>`，接口 id 按"包名.接口名"哈希；只有 runtime（基础库）不加前缀 |

> `Vector/Set/Map/List` 不是编译器内建类型，而是基础库 `modules/runtime/*.y`
> 里的 YI 类（`common/vector/set/map/list.y`，原 `collection` 包已并入 runtime）；
> `Array/Error/Event/Buffer` 也在 `modules/runtime/*.y`（泛型类按擦除处理）。基础库
> （runtime）编译任何程序都会自动并入，不需要 import。它们
> **只有类、没有 `rt_*` 自由函数**；下标、`for in`、数组/映射字面量等语法糖
> 由代码生成直接调用 `get/set/add/length/keys/values` 等方法。
>
> 原生数组 `type[]` / `type[n]` 在语义层是 `T.kind == "narr"`（`Array<T>` 实例，
> 带 `esz` 元素宽度与 `etag` 装箱标签）；`new type[n]` 由代码生成分配紧凑缓冲，
> 下标读写与 `for in` 直接按 `esz` 访存（1/2/4 字节走 `loadFldN/storeFldN`，
> 8 字节走整字访存；`float32` 经 `f32_to_f64/f64_to_f32` 转换）。
> 数组长度在 `new` 时固定（S0067 拒绝写 `length/cap/data/esz/etag`），没有原地增长；
> `a + b` 走 `rt_narr_concat` 产生新数组，字面量在原生数组上下文里由
> `adaptLit()` 改写成 `Array<T>` 字面量（声明/实参/返回/赋值/拼接五处）。
>
> 泛型约定：`T` 在运行期是 16 字节装箱值的**地址**；runtime 包内允许把裸指针当
> 泛型值传，runtime 之外的代码传值给泛型形参时由代码生成自动装箱，读时按标签拆箱。
>
> `any` 在代码生成中是 8 字节原值（无静态标签）；`print(anyValue)` 由运行时
> `yi_box_auto` 按堆地址范围区分"对象指针 / 整数"，因此不会崩。

### 包与可见性（`export`）

包名 = `modules/` 下一级目录名。**除 `runtime` 之外，顶层声明默认只在包内可见**：
`function` / `class` / `interface` / `struct` / `enum` / `alias` / 全局 `var`
要跨包使用，必须在声明处写 `export`。

```yi
// modules/mylib/util.y（包名 mylib）
export function add(a: int, b: int): int { return a + b }   // 外部可调用
function helper(): int { return 1 }                        // 仅 mylib 内部可用
export class Point { var x: int = 0 }                      // 外部可 new / 引用类型
export enum Color { RED, GREEN }
export var g_count: int = 0
```

| 引用方 → 被引用符号所在包 | 规则 |
| --- | --- |
| 同包（`modules/<pkg>/` 内部任意文件） | 直接可见，不需要 export |
| `runtime` 包的符号 | 对所有包豁免（`Vector/Map/Buffer/...` 与 `rt_*` 内部原语） |
| 空包（用户程序、`compiler/` 工程自身代码） | 全局可见；它们引用 modules 时仍要求对方 export |
| 其它包 → modules 包 | **必须 export**，否则报 `S0060` |

> 这是一条"库 API 边界"规则：模块作者显式列出对外接口，包内实现细节（辅助函数、
> 内部全局、平台实现）不加 `export` 就不会泄漏。`modules/` 下现有对外 API 已全部
> 补上 `export`（平台实现文件如 `net_windows.y` 同样导出，因为它们与 `net.y`
> 同属 `net` 包，加不加不影响同包调用）。
>
> **同目录即同一编译单元**：入口文件所在目录若存在 `y.mod`/`yi.mod`，该目录下的
> 所有 `.y` 会被一起收集，文件之间不需要互相 `import` 就能用对方的非 `private`
> 顶层定义。没有 `y.mod` 的目录不做自动并入（`examples/` 里每个文件都是独立程序）。

尚未实现（标注"诊断"的会给出明确报错）：

- 函数：泛型约束 `where T: I`（校验）、`Callback` 类型的函数指针调用、
  函数重载、可变参数 `...`；
  **命名函数赋给 `function(...)` 类型值**（函数类型值按闭包 `env[0]=代码地址`
  解释，裸函数名报 `S0062`；用匿名函数包装或接口）
- 类型：`unsafe` 块的强制检查（指针语法本身已实现）、固定长度数组 `T[N]`（按动态数组处理）、
  `Object` 根类型（按 `any`）
- 类与接口：泛型 Interface、循环引用的自动回收（ARC 已生效，环需 `weak` 手工断开）
- 并发：`async/await` 语法（仅保留在语法说明中）、`run`、`Task` API、事件总线
- 模块：ELF 导出表、导出名改写、Struct/Ptr 的 C 映射、链接外部静态库
- 集合：函数式 `map/filter/reduce`（可用 Lambda 手写）

## 六、性能基准

`benchmarks/` 用同一套算法分别实现 C / Go / YI 十二个基准（`bash benchmarks/run.sh`）。
调节 `compiler/opt.y` 与 `codegen.y` 时以它为准；`-v` 会打印各优化 pass 的命中数，
例如：

```
[优化] -O2：折叠 91 处，化简 0 处，常量分支 1 处，字面量拼接 0 处，
       常量传播 19 处，死代码 8 处，强度削弱 94 处，内联 0 处
```

基准覆盖：整数乘加、递归、动态数组、哈希表、短字符串、快排、矩阵乘加、
对象分配 + 接口派发、双精度数学、字节缓冲、筛法、字符串键哈希。

## 七、调试信息

编译时同时写出 `<目标>.dbg`（文本符号表，供 [debugger/](../debugger/README.md) 使用）：

```
# YI DEBUG 1
IMAGEBASE 0x140000000
FILE <idx> <路径>
SYM 0x<虚拟地址> <函数符号名>
LINE 0x<虚拟地址> <文件idx> <行号>
```
