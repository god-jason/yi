# YI 语言编译器开发计划与方案 v0.1

> 依据：《YI 语言设计文档 v1.0》（`docs/YI语言设计文档v1.0.md`）
> 实现语言：C11（初代 / 引导编译器）
> 构建系统：xmake + gcc（不使用 CMake、不引入第三方库）
> 本机环境：`gcc 10.3.0 (x86_64-w64-mingw32)`、binutils（as/ar/ld/objdump/nm/objcopy）、`xmake 3.0.9`

---

## 1. 总体结论（技术路线）

设计文档的完整目标（5 个 CPU 后端 × 4 类系统、AOT 直出原生目标文件、自举三阶段）是一个长期项目。本方案的做法是：
**语义一次做全、后端分期落地、代码生成走"先汇编、后自造目标文件"的两步路线**，让每个里程碑都有可运行的端到端产物，而不是长时间只有一个不完整的前端。

路线要点：

| # | 决策 | 内容 | 理由 |
| --- | --- | --- | --- |
| D1 | 后端分期（**已完成**） | M3 起输出 **x64 汇编文本**，调用 `gcc -c` 汇编为 `.o`（即 `.yo`）；M7 自研 ELF/COFF 写入器直出 `.yo`，gcc 仅用于链接 | 快速验证语义；`gcc -c` 产物天然是标准目标文件，满足"只产原生文件"约束；重定位与段编码放到语义稳定之后 |

> **进展（M7 已落地，x86-64 Windows）**：正式编译器 `yi` 不再调用任何外部工具链 ——
> `compiler/asm_x64.y` 把汇编编码成机器码，`compiler/coff.y` 写出 COFF 目标文件，
> `compiler/pe.y` 应用重定位、生成导入表并输出 PE32+ 可执行文件。
> 内置类型运行时改由根目录 `runtime/*.y`（YI 实现）与用户程序一起编译，
> **不再链接 `bootstrap/libyirt.a`**；产物导入表只有 msvcrt/kernel32。
> 全部示例、`--test` 与自举不动点均在该路径上验证。ELF / Mach-O 写入器仍待实现。

> **进展（汇编器全覆盖 + ELF64）**：五种架构各有独立后端文件与独立汇编器
> （`backend_x64/x86/arm64/arm/riscv.y` 与 `x64asm/x86asm/arm64asm/armasm/asm_riscv.y`），
> 汇编器都直出机器码；`compiler/elf.y` 把 COFF 目标文件链接成 **静态 ELF64**
> （2 个 PT_LOAD、`_start` 桩、无解释器/无动态依赖），因此 `--target=x64-linux`
> 能直接产出可执行文件。Linux 侧运行时（`plat_linux.y` / `sys_linux.y`）
> 不依赖 libc：全部经 `Sys.call` 系统调用原语，自带 mmap 分配器与数学实现。
> 其余架构（x86-32 / arm64 / arm / riscv）的链接器（PE/ELF 入口桩与架构重定位）
> 尚未实现，目前产出 `.o`。Mach-O 写入器仍待实现。
| D2 | 首个目标（**已确认**） | `x86_64-windows-gnu`（本机原生，可跑测试），随后 `x86_64-linux-gnu`（M9 前），再 arm64/arm/x86/riscv | 本机可执行 = 可用真实程序做回归，闭环最快 |
| D3 | 调用约定 | 第一版 YI 内部调用**直接复用平台 C ABI**，与 `callc` 一致；M10 前再引入自有 Fastcall 约定（仅作优化，语义不变） | 省掉一套 ABI 实现，且 `export`/`extern` 天然互通 |
| D4 | 异常 | 第一版：每函数 landing-pad 表 + `setjmp/longjmp` + 运行时 cleanup 链；M9 换为 `.eh_frame` / DWARF CFI，Windows 侧 `UNWIND_INFO` | 先把 `try/catch/finally/defer/using` 语义与执行顺序做对；对外 ABI 不变，内部实现可换 |
| D5 | 内存 | 编译器自身全部对象走 arena（分阶段 arena：词法/语法/语义/IR 各一层），退出时统一释放 | 编译器不需要细粒度 free，arena 消除大量泄漏与生命周期 bug，速度更快 |
| D6 | 编译单元 | 一个 `.y` 文件 = 一个模块 = 一个 `.yo`；前端按 package 一次性加载全部源码模块（`package.json` 的 `sources`），M7 后引入 `.yi.meta` 段做模块级元数据，支持独立编译 | 第一版不做增量编译，避免元数据序列化协议过早冻结 |
| D7 | 名字修饰 | 内部符号 `_YI_<module>_<name>__<mangled-params>`；`export function` 无修饰，与 C 符号一致 | 同时满足重载/泛型单态化与 §9.12 的 C ABI 导出要求 |
| D8 | `.yar` | 直接采用标准 `ar` 归档格式，仅扩展名不同，`apack` 只是封装 | 免自造格式，系统 `ar`/`ld` 可直接吃 |
| D9 | 溢出检查 | 默认开启（`jo`/`jc` + 运行时抛 `OverflowError`），优化 pass 负责消除可证明安全的检查；`unsafe` 内不消除 | 符合 §31「默认检查」；性能靠优化 pass 而非关闭检查 |
| D10 | 三方依赖 | 0 个。仅 libc + 目标平台系统接口 | 满足"第一阶段不依赖其他高层语言工具链" |

---

## 2. 构建系统（gcc + xmake）

### 2.1 目标定义

| target | 类型 | 说明 |
| --- | --- | --- |
| `yi_common` | static | arena、诊断、字符串、容器、哈希表、文件 IO |
| `yi_lexer` / `yi_parser` / `yi_ast` | static | 前端各阶段，可被测试单独链接 |
| `yi_sema` / `yi_hir` | static | 类型系统、符号表、单态化、ARC 插入 |
| `yi_yir` / `yi_lir` / `yi_codegen_x64` | static | IR 构建、校验、优化、降级、指令选择 |
| `yi_driver` | static | 选项解析、管线编排、链接调用 |
| `yirt` | static | stage-0 运行时静态库（由 `bootstrap/runtime/*.c` 现场编译出 `libyirt.a`，仅 `bootstrap/by.exe` 及其产物链接；正式程序用仓库根 `runtime/*.y`） |
| `ac` | binary | 编译器主程序（`tools/ac`） |
| `alink` / `adump` | binary | 链接驱动、IR/目标文件查看器 |
| `tests` | binary | 单元测试 + 黄金测试驱动 |

### 2.2 `xmake.lua` 骨架

```lua
set_project("yi")
set_version("0.1.0")
set_languages("c11")
set_warnings("all", "extra")
add_rules("mode.debug", "mode.release")

-- 编译器自身：无异常、无 RTTI 需求，尽量暴露警告
local compiler_cflags = {
    "-Wall", "-Wextra", "-Wno-unused-parameter",
    "-Wshadow", "-Wvla",
}

target("yi_common")
    set_kind("static")
    add_files("src/common/*.c")
    add_includedirs("src", "include", {public = true})
    add_cflags(compiler_cflags)

-- ... yi_lexer / yi_parser / ... 同构定义，通过 add_deps 串成依赖链

target("ac")
    set_kind("binary")
    add_files("tools/ac/*.c")
    add_deps("yi_driver", "yi_codegen_x64", "yirt")
    add_defines("YI_VERSION=\"0.1.0\"")
    set_targetdir("$(buildir)/bin")
```

约定：`xmake f -m debug` / `xmake -m release` 两种模式；`xmake test` 一条命令跑全部测试；编译告警默认不 `-Werror`（M2 后对 `src/lexer`、`src/parser` 单独开启）。

---

## 3. 目录规划

按设计文档 §29 落地，第一阶段只填必要目录，避免空壳：

```text
yi/
├── xmake.lua
├── include/yi/            # 运行时公开头：yi.h yi_types.h yi_object.h yi_arc.h ...
├── src/
│   ├── common/            # arena.c diag.c strbuf.c vec.c map.c hash.c file.c
│   ├── lexer/             # token.c lexer.c literal.c   (含 ASI 规则)
│   ├── ast/               # ast.c ast_dump.c
│   ├── parser/            # parser.c expr.c decl.c stmt.c type_syntax.c
│   ├── sema/              # type.c symbol.c scope.c const_eval.c convert.c overload.c
│   │                      # mono.c (泛型单态化) arc.c (retain/release 插入) cycle.c (强引用环检查)
│   ├── hir/               # hir.c hir_build.c desugar.c (属性/using/defer/foreach/switch 降糖)
│   ├── yir/               # module.c inst.c builder.c ssa.c verify.c print.c
│   │   └── passes/        # const_prop.c dce.c cse.c inline.c mem2reg.c licm.c arc_opt.c
│   ├── lir/               # select.c regalloc.c frame.c
│   ├── codegen/x64/       # abi_sysv.c abi_win64.c asm_emit.c target.c
│   ├── obj/               # elf/ coff/ (M7 起) meta.c (模块元数据段)
│   └── driver/            # options.c pipeline.c link.c
├── runtime/               # C 运行时（yirt）
│   ├── object/ type/ arc/ allocator/ string/ collection/ exception/ startup/ module/ native/ debug/
├── tools/{ac,alink,adump}/
├── libs/                  # 标准库 .y 源码（M8）
├── tests/
│   ├── unit/              # C 单元测试
│   ├── golden/            # 输入 .y + 期望 token/AST/YIR 快照
│   └── run/               # 端到端：.y + .expect（stdout + 退出码）
├── examples/
└── bootstrap/{c,selfhost}/ # M10 起
```

---

## 4. 编译管线（pass 顺序固定）

```text
.y 源码
  → [lexer]      tokens（含换行/ASI 信息、位置）
  → [parser]     AST（arena 分配，带源码位置）
  → [sema]       类型解析/推导 → 符号表 → 重载解析 → 转换插入 → 泛型单态化
                  → 属性访问器改写 → is/as 校验 → 强引用环静态检查
  → [hir]        显式化：ARC 标注、defer/using/foreach/switch 降糖、默认参数展开
  → [yir]        基本块 + SSA(phi) + 三地址指令 + 显式 load/store/gep
  → [yir-verify] SSA 支配性、类型一致性、表索引范围（§27.1.13，不通过即终止）
  → [yir-opts]   常量折叠/传播、DCE、CSE、内联、mem2reg、LICM、ARC 配对消除、不可达裁剪
  → [lir]        指令选择、虚拟寄存器、栈帧布局
  → [regalloc]   线性扫描 + 溢出处理
  → [asm]        x64 汇编文本（--emit=asm）→ gcc -c → .yo
  → [obj]        M7 起：自研 ELF/COFF 直出 .yo
  → [link]       gcc/ld/alink：.yo + .a + .o → .exe / .elf
```

调试开关（第一版就提供，后续所有阶段靠它自测）：
`--emit=token|ast|hir|yir|asm|obj`、`--dump-sema`、`--opt-level=0..2`、`--no-overflow-check`、`--debug-arc`、`--verify-only`。

---

## 5. 关键技术方案

### 5.1 ASI（自动语句结束）规则

用"括号深度栈 + 行尾 token 类别"判定，不靠启发式回退：

1. 维护 `()`、`[]`、`{}` 深度；深度 > 0 时换行**永不**结束语句（自动覆盖 C 风格 `for var i = 0; i < 10; i++` 与多行实参）。
2. 行尾 token ∈ {操作符, `,`, `(`, `[`, `.`, `?.`, `->`, `=`, 赋值符, `:` 除外} 时视为续行。
3. 行首 token ∈ {`.`, `?.`, `->`, 二元操作符} 时吞掉上一行的隐式结束（支持链式调用换行）。
4. `{` 出现在行尾时不结束语句（块开始）；`}` 之后按语句结束处理。
5. 显式 `;` 始终合法，且会抑制隐式结束。

### 5.2 语法歧义消解（文档未明确，必须先在 M2 定死）

| 歧义 | 判定规则 |
| --- | --- |
| `(T)expr` 强转 vs 括号表达式 | 解析器在 `(` 后先做"类型前瞻"（关键字类型名 / 标识符 + `<` / `Ptr<` / `T[N]` / `[...]`）；成功且紧跟 `)` 则按强转，否则回退到括号表达式（保存回溯点） |
| `{...}` Struct 字面量 / Map 字面量 / 块 | 依赖期望类型：期望 `Map<K,V>` → Map；期望 Struct → Struct；期望未知时看首元素：`string_literal :` → Map，`ident :` → 语法错误（要求显式标注）；空 `{}` 必须显式标注类型 |
| `<` 泛型 vs 小于 | 仅在"声明位置"或"标识符紧跟 `<` 且回溯成功匹配 `>` 与实参列表"时按泛型 |
| `&` 取地址 vs 按位与 | 一元位置（表达式起始）→ 取地址；二元位置 → 按位与（由 Pratt 优先级自然区分） |
| `*` 解引用 vs 乘 | 同上，一元位置前缀 → 解引用 |
| Class 成员 `name(...)` vs 字段 | 成员位置 `ident (` 且能匹配 `)` 后跟 `{`/`:`/`{` 返回类型 → 方法；否则字段 |
| `get`/`set`/`init`/`deinit`/`dispose` | 非关键字，按成员上下文识别（§4 明确要求） |

### 5.3 类型系统落地顺序

固定宽度整数 → `int`/`uint`（目标字长，写入 TargetInfo）→ `float/float32/float64` → `bool`/`void`/`nil` → `string`/`bytes` → `T[N]` → `Ptr<T>` → Struct（布局、对齐、pack 配置、`sizeof/offsetof` 编译期求值）→ Enum（底层类型、范围检查）→ Class（单继承、字段偏移、vtable/接口表）→ Interface（隐式实现、聚合、多接口 `+` 约束）→ 泛型（单态化 key = `函数 + 实参类型元组`，模块内去重）→ `any`（16 字节装箱 + tag）。

显式量化：`int` 宽度、`Ptr` 宽度、`Struct` 对齐、装箱值 16 字节、对象头 3 字段，全部集中在 `TargetInfo` / `RuntimeAbi` 两个结构里，后端不得各写一份。

### 5.4 运行时库

顺序即依赖顺序：`allocator` → `object/type` → `arc`（含弱引用表）→ `string` → `collection`（Array/Map/List/Set/Buffer）→ `exception`（Error 体系 + 展开）→ `startup`（`main` 前后 + 模块 init/dispose 注册表）→ `native`（extern 绑定）→ `debug`（ARC 计数、环检测、`print` 实现）。

落地形态分两层：

- **stage-0（`bootstrap/src/*.c` + `bootstrap/runtime/*.c` 构建的 `bootstrap/libyirt.a`）**：只用于构建初代编译器 `bootstrap/by.exe`。
- **正式（根目录 `runtime/*.y`，YI）**：`core.y`（分配/输出/字符串/装箱/对象模型/打印/测试运行器/启动）、
  `array.y`/`list.y`/`map.y`/`set.y`/`buffer.y`/`bytes.y`/`error.y`/`event.y`（容器与对象类型）、
  `sys.y`（File/os/time/math/number）与 `plat_<os>.y`/`sys_<os>.y`。
  `yi` 编译任何程序时自动并入这三个文件，符号前缀 `_YI_F_rt_`，不链接任何运行时静态库；
  统一对象头 `kind/len/cap/data/aux/aux2` + 16 字节装箱值 `{tag,payload}`。

对外只暴露：`retain` / `release` / `runtime_init` / `runtime_shutdown` + `print`/`assert`/`panic` 实现（§23.6）。

### 5.5 名字修饰（内部 ABI）

```text
函数：_YI_<module>_<name>__<param_sig>[__<generic_args>]
字段：结构内以偏移表示，不生成符号
导出：export function → 原始名（C ABI，无修饰）
类型：_YI_T_<module>_<TypeName>[__<generic_args>]（类型描述符）
```

`param_sig` 用单字符编码表（`i`int32 `l`int64 `u`uint64 `f`float64 `p`Ptr `s`string `o`Object `a`Array…），保证稳定、可读、无歧义。

---

## 6. 里程碑计划（每阶段均有可运行产物）

> 与文档 §30.1 的 P0–P16 对应关系见 §6.1。

### M0 工程骨架与闭环

- 交付：`xmake.lua`、`src/common`（arena/diag/strbuf/vec/map）、`ac` CLI 骨架、测试框架、`examples/hello.y`。
- 验收：`xmake` 单命令构建出 `ac.exe`；`ac --version`/`ac --help` 正常；`xmake test` 跑通首个用例；错误诊断格式（文件:行:列 + 源码行 + 箭头）可视化正常。

### M1 词法分析

- 交付：`lexer`、`token`、字面量解析（十进制/十六进制/二进制/浮点/下划线分隔/转义/UTF-8）、三种注释、ASI 元信息。
- 验收：`tests/golden/lexer` 快照全覆盖（正常 + 错误用例）；随机字节流 fuzz 不崩溃、不越界（含 `\0`、超长 token、非法 UTF-8）；`ac --emit=token examples/hello.y` 可读。

### M2 语法分析与 AST

- 交付：完整语法（声明/表达式/语句/类型语法/字面量），Pratt 表达式解析器，回溯点机制，AST dump。
- 验收：设计文档 §32 综合示例**完整 parse 成功**并输出 AST；§5.2 全部歧义用例有对应测试；错误恢复后仍能报出多条错误且位置准确。

### M3 最小端到端（hello world → exe）

- 交付：`sema`（仅 int/int32/bool/string/void）、`hir`、`yir`（基本块 + 三地址，暂不做 phi）、x64 汇编输出、`gcc -c` + `gcc` 链接、`yirt` 的 `print`/`string` 最小实现。
- 验收：`examples/hello.y`、`examples/fib.y`、`examples/loop.y` 运行结果与期望一致；`--emit=yir` 可读；-O0 与 -O1 行为一致。

### M4 完整类型与全语法语义（不含对象系统）

- 交付：固定宽度整数与溢出检查、`int`/`uint` 目标字长、浮点、转换规则表（§6.4）、`struct`（布局/对齐/pack/`sizeof`/`offsetof`）、`enum`、`Ptr<T>`（`& * -> []` + `unsafe`）、`T[N]`、`alias`、Callback/Lambda/闭包、重载/默认参数/命名参数/可变参数、`switch`（整数/Enum/string）、Range/foreach/`defer`/`using`、Array/Map/List/Set/Buffer/String 方法。
- 验收：`tests/run` 下每个特性至少 1 个端到端用例；§6.4 类型兼容表逐条对应测试；整数溢出/移位越界/空指针检查均能按规范抛错。

### M5 YIR 完整化、校验与优化

- 交付：SSA + phi、`--emit=yir` 文本格式（§24.7 风格）、`verify`（支配性/类型/表索引）、优化 pass 第一轮。
- 验收：verifier 对合法用例 100% 通过、对构造的非法 YIR 全部拒绝；每个 pass 具备"优化前后输出一致"的差分测试；优化开启后程序行为不变。

### M6 对象系统 + 异常 + 异步

- 交付：Class/Object/单继承/`init`/`deinit`/`dispose`/`using`/属性访问器/`static`/可见性、Interface 与接口表分发、泛型单态化、`is`/`as`、ARC（retain/release/weak + 静态环检查）、`try/catch/finally/throw`、`Task`/`async`/`await`/`run`/`Event`。
- 验收：§32 综合示例编译运行通过；ARC 生命周期断言测试（构造/释放计数）；弱引用置 `nil` 时序正确；异常展开时 `defer`→`using`→`finally` 顺序正确；接口分发表与直接调用结果一致。

### M7 自研目标文件与 C 互操作

- 交付：ELF(.o/.yo) 与 COFF 写入器、重定位、段布局（`.text/.rodata/.data/.bss/.eh_frame`）、`alink` 链接驱动、`extern`/`export` C ABI、`abind` 第一版（C 头 → `extern` 块）、模块元数据段。
- 验收：`ac -c` 产出的 `.yo` 被 `objdump`/`nm` 正常识别；YI 调 C 静态库函数、C 调 YI `export function`、双向共享 `Struct` 内存布局；`--gc-sections` 下符号可达。

### M8 标准库与工具链

- 交付：`core/math/time/os/io/file/json/log/flag/sync/event/crypto` 模块，`afmt`/`alint`/`atest`/`adump`/`apack`。
- 验收：模块级用例通过；`alint` 能检出可直接判定的强引用环；`atest` 可执行 `test "..." { }` 用例。

### M9 多目标后端与一致性

- 交付：`x86_64-linux-gnu` → arm64 → arm → x86 → riscv，异常换 `.eh_frame`/`UNWIND_INFO`，MCU 裁剪开关（关异常/关线程/关反射），`.yar`。
- 验收：§25.7 跨后端一致性矩阵（整数溢出、移位边界、浮点精度、Struct 布局、异常展开、ARC 顺序、接口分发、Ptr、外部符号）在全部已支持后端逐项一致。

### M10 自举（对应文档 §30.2 / §30.3）

- 交付：`bootstrap/selfhost` 用 YI 重写前端 → 语义 → YIR → 后端，逐步替换。
- 验收：YI 编译器能编译自身；自举产物与 C 版产物通过同一套一致性测试；YIR 语义与运行时 ABI 不变。

### 6.1 与文档 §30.1 的映射

| 文档阶段 | 本方案里程碑 |
| --- | --- |
| P0 | M1 + M2 |
| P1–P2 | M3（切片）+ M4 |
| P3–P5 | M4 |
| P6–P9 | M5 + M7 |
| P10–P12 | M6 |
| P13 | M3 / M7（x64 + ELF + C 静态库） |
| P14–P15 | M9 |
| P16 | M8 + M5（优化第二轮） |

---

## 7. 测试与质量策略

1. **四层测试**：C 单元测试（arena/lexer 字面量/类型推导）→ 黄金快照（token/AST/YIR 文本比对）→ 端到端（`.y` + `.expect`，比对 stdout 与退出码）→ 一致性矩阵（跨后端/跨优化级别/跨编译器版本）。
2. **差分测试**：同用例在 `-O0/-O1/-O2` 下输出必须一致；SEM 阶段改动后跑全量回归。
3. **负向测试**：每个诊断码至少一个触发用例，保证"该报错的必须报错"（编译期安全约束占文档很大篇幅，不能用运行时兜底）。
4. **内存与越界**：arena 统一释放 + 关闭自由 `free`；Windows 上无 ASAN 时用自建 arena 统计与 `--leak-report`；Linux 目标上补 `-fsanitize=address,undefined` 回归。
5. **Fuzz**：自研极简 fuzzer（随机字节 + 变异合法用例），断言"不崩溃、不挂死、不越界"。
6. **规范一致性**：`docs` 中新增 `docs/decisions.md` 记录实现决策（本方案 §5.2 之类文档未明确处），避免实现与规范漂移。

---

## 8. 编码规范与工程约束

- C11；单线程编译器（不引入线程）；错误处理一律返回错误码 + 诊断列表，**不使用 longjmp 做大范围控制流**（异常机制只出现在生成的代码和运行时）。
- 内存：编译期对象仅经 arena；字符串/容器接口带长度；所有数组访问集中封装，禁止裸指针算术扩散。
- 诊断：统一 `diag_error(loc, code, fmt, ...)`，带错误码（`E1xxx` 词法、`E2xxx` 语法、`E3xxx` 类型、`E4xxx` 泛型/对象、`E5xxx` IR、`E9xxx` 内部错误）。
- 命名：文件与函数 `snake_case`，类型 `PascalCase`（与语言自身命名规范一致）。
- 注释：关键算法（SSA 构造、线性扫描、单态化去重、ARC 插入）写中文说明；不自解释代码不写注释。
- 禁止 UB：移位、有符号溢出、对齐、别名一律显式处理；编译器自身行为不依赖未定义行为（否则会污染生成代码的测试基线）。
- 每个里程碑结束必须：`xmake test` 全绿 + 无新增告警 + 更新 `docs/decisions.md`。

---

## 9. 风险与对策

| 风险 | 影响 | 对策 |
| --- | --- | --- |
| 语言特性面极大（31 章 + 11 工具 + 5 后端） | 长期看不到可运行产物 | 严格 MVP 切片：M3 先出可运行 exe；单后端、单系统先行 |
| 异常展开实现复杂（DWARF/SEH） | 阻塞 M6 | D4 两阶段：先 setjmp + cleanup 链，M9 再换标准展开信息，ABI 不变 |
| ARC 正确性（尤其跨异常/跨 await/闭包捕获） | 隐蔽的内存错误 | ARC 计数可断言（`--debug-arc`）、生命周期专项测试、弱引用表时序测试、静态强引用环检查 |
| 泛型单态化 × 重载 × 默认参数 × 命名参数 组合爆炸 | 符号与实例化去重难 | 单态化 key 只含"实参类型元组"，默认参数在调用点展开、命名参数在调用点重排，实例去重按 key 哈希 |
| 目标平台差异（Windows 开发 / Linux 部署） | ABI/路径/链接参数分叉 | 一切平台差异集中在 `TargetInfo` + `driver/link`，其它模块禁止 `#ifdef _WIN32` |
| 性能目标"接近 C" | 优化工作量巨大 | 正确性优先；溢出检查/边界检查靠优化 pass 消除；benchmark 从 M5 起建立基线，只做有基线证明的优化 |
| 文档未明确点（`Wrap` 语法、`bytes` 字面量、`.yar` 内部结构等） | 实现走偏 | §10 清单逐条确认后写入 `docs/decisions.md` |

---

## 10. 评审清单：文档待澄清项与建议取值

以下 8 条文档未给死，但必须在对应里程碑前定稿（否则黄金测试与代码生成无法开工）。"建议取值"是本方案准备采用的默认值，确认或改判后写入 `docs/decisions.md`。

| # | 待澄清项 | 出处 | 建议取值 | 影响里程碑 |
| --- | --- | --- | --- | --- |
| 1 | `Wrap` 算术的具体语法 | §6.4 / §7.3 只说"提供显式 Wrap 操作" | 用标准库函数形式：`math.wrap_add(a, b)` 等；不引入语言级关键字，避免语法面继续膨胀 | M4 |
| 2 | `bytes` 的字面量与构造语法 | §14.5 仅说明"不可变字节序列" | 字面量 `b"..."` + `bytes.from(Array<uint8>)`；`b"..."` 内的 `\xNN` 为原始字节 | M4 |
| 3 | `.yar` 是否为标准 `ar` 归档 | §3.1 只说"YI 目标文件归档" | 是，标准 `ar` 格式仅换扩展名，`apack` 只是封装，系统 `ld`/`ar` 可直接处理 | M8 |
| 4 | `int`/`uint` 在 `x86_64-windows-gnu` 上的宽度 | §6.1 "等价 `intptr_t`" | 64 位（与指针同宽），写入 `TargetInfo`；LP64/LLP64 差异不影响该结论 | M3（最先用到） |
| 5 | `switch` 分支是否强制 `break` | §8.2 说"需显式 break"，§32 示例只用 `return` | 规则改为：每个 `case` 必须以 `break`/`return`/`throw`/`continue` 结尾，否则编译错误；`default` 可空 | M4 |
| 6 | `print` 对 Struct/Class/集合的精确输出格式 | §9.13 只说"调试格式" | 固定为：Struct `MotorConfig{speed=1000, mode=0}`；Class `Motor#3{speed=1200}`（`#` 后为对象序号）；Array `[1, 2, 3]`；Map `{"tom": 18}`；`nil` 打印 `nil`。格式一经确定不再改，作为黄金测试基线 | M3（`print` 最小版）/ M4 |
| 7 | `eventBus`、`Timer` 的归属 | §19 用全局 `eventBus`，§22.1 中 `event` 是模块 | 二者都属标准库（`event`、`time` 模块）；§19 的 `eventBus` 视为 `import event` 后由模块提供的单例，不是语言内置全局 | M6 |
| 8 | `test "name" { ... }` 的编译产物形态 | §28.2 + §4 保留字说明 | `atest` 编译时把每个 `test` 块登记进测试注册表并生成独立入口，不进入普通可执行文件；普通 `ac` 编译遇到 `test` 报错，`ac --test` 才收集 | M8 |

另有两处文档笔误，实现时按正确语义处理，不改文档原文：
- §6.4 类型兼容表在第 525–528 行被截断，`Struct → Struct`、`数值溢出` 两行脱离表格（属排版问题，语义按正文）。
- §1 目标平台表中 `arm` 行 Windows 标"不支持"，但 §25.1 后端清单含 `arm`，二者不冲突（后端支持 ≠ 系统支持），实现时以三元组为准。


---

## 11. 立即执行的第一步（M0 拆解）

1. 写 `xmake.lua`（`yi_common` + `ac` + `tests` 三个 target，一个能编译的最小 `main`）。
2. 写 `src/common/arena.[ch]`、`diag.[ch]`、`strbuf.[ch]`（诊断是后续一切的观测手段，必须最先可用）。
3. 写 `tools/ac/main.c`：解析 `--target`/`-o`/`--emit`/`--version`，无输入时打印用法并返回非 0。
4. 写 `tests` 驱动与第一个 `tests/run/hello.expect` 骨架，跑通 `xmake test`。
5. 提交后进入 M1（词法分析），先用黄金快照把 token 流固定下来。
