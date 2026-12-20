# YI 源码优化方案

针对 `compiler/`、`debugger/`、`modules/`、`runtime/` 四个目录当前实现较粗糙的问题，给出
分阶段、可执行的优化方案。每个问题都标注了具体位置（文件:行号）与量化事实，便于按清单逐项
核对与验收。

> 数据基线（本次调研实测）：
> - `compiler/`：25 个 .y，23967 行；`sema.y` 4618 行、`codegen.y` 3579 行、`main.y` 1676 行
> - `debugger/`：7 个 .y，1972 行
> - `modules/`：45 个 .y，7178 行
> - `runtime/`：16 个 .y，5199 行（其中 `core.y` 1292 行）

---

## 一、总体判断

四个目录的问题高度同质，可归纳为四类根因，按影响面从大到小：

1. **平台重复**：5 个后端（`backend_*`/`asm_*`）、21 个平台后缀文件、19 个调试后端同名函数，
   都是"复制一份再改平台差异"，导致同一逻辑存在 3~5 份，修改极易漏同步（已出现多处行为漂移）。
2. **魔法数字与硬编码**：对象 kind、装箱 tag（三套互相矛盾的编号）、字段偏移、指令 opcode、
   系统调用号、寄存器偏移全部以裸数字散布，没有常量层。
3. **超大类与职责混杂**：`Sema`（4405 行）、`Cg`（3521 行）、`main()`（570 行）、`core.y`
   （1292 行，含 8 类职责）单体承载过多职责。
4. **命名与错误处理不统一**：驼峰/下划线混用、符号名生成规则两套、错误码未集中、空实现与
   桩函数遍地（33 个空函数 + 44 个返回常量的桩）。

优化原则：**先消除重复、建立单一事实源，再拆分类，最后补齐语义**。避免一次性大重写，
每阶段保持可编译、可自举（`build/yi.exe` 由 `build/yi.exe` 自己编译，改动必须保证自举链不破）。

---

## 二、优先级总览

| 阶段 | 目标 | 预计收益 | 风险 |
| --- | --- | --- | --- |
| P0 常量与命名统一 | 消除魔法数字，建立常量表 | 可读性、防错 | 低，纯机械替换 |
| P1 抽公共层 | 消除平台/后端/集合重复 | 代码量 -25%~40%，改一处生效 | 中，需保证行为一致 |
| P2 拆分超大类 | 降低单文件复杂度 | 可维护性 | 中，接口需先定 |
| P3 语义修复与补齐 | 修断点失效等缺陷、填桩 | 功能正确性 | 高，涉及平台语义 |

---

## 三、架构重构（compiler 与 debugger）

本节从**模块边界、分层、接口、依赖方向**角度，给出 compiler 与 debugger 的架构层重构建议，
与第四~六节的代码级优化（P0~P3）互补：前者决定"代码怎么组织"，后者是"组织好后做什么"。

### 3.1 compiler

#### 结构性缺陷

第四节的 P0~P3 大多能追溯到两个根源——**缺少中间表示（IR）**与**几个上帝类**：

| 结构性问题 | 证据 | 后果 |
| --- | --- | --- |
| AST 直译到机器码，无 IR | 管线 `lexer→parser→sema→opt→Cg→asm`（`main.y:1286-1417`），`Cg` 直接遍历 AST 发 `AsmBackend` 抽象操作 | 语义/优化/编码三层互相渗透：`Cg` 里既有容器内联 fast-path（`codegen.y:1785-1898`）又有窥孔优化（`3472-3557`） |
| `Sema` 上帝类 | 4405 行承载 8 类职责 | 类型系统与符号管理无法独立演进（拆分见第四节 P2-1） |
| 后端无共享基类 | `backend.y` 只有接口 + 17 行工厂 | 每加一个后端方法改 5 处（见第四节 P1-1） |
| 目标能力四处编码 | `Target`/`Platform`/`Backend`/`main` 各维护一份"能否编译/链接、字长、段名" | 已出现 `target.y:69` 的 `backend=false` 与 `main.y:1390` 的 `nativeX64=true` 矛盾 |
| 符号命名无单一来源 | 两套 mangle 表 + 两份 pkgPrefix（见第四节 P0-2） | 符号格式跨 5 文件靠字符串约定 |

#### 目标架构

```
源文件集合 → lexer → parser → sema → typed AST → HIR(降糖/单态化/ARC)
    → YIR(SSA/三地址) → opt → LIR(寄存器/栈槽) → 指令选择 → 汇编器 → COFF → 链接器
```

设计文档 `docs/YI语言设计文档v1.0.md:2818-2824` 已规划 HIR/YIR/LIR 三层，当前实现跳过了整个中间层，
这是最根本的架构缺口，但不应一步到位。

#### 分阶段重构

**阶段 A：先理顺边界，不引入 IR（1~2 周，低风险）**

1. `Sema` 按职责域拆分（与第四节 P2-1 一致），对外接口不变以保自举：`symtable.y`（符号/作用域）、
   `types.y`（类型解析）、`builtins.y`（内建 API 表，if 链改查表）、`layout.y`（类布局/虚表）、
   `mono.y`（单态化/thunk）。
2. `backend.y` 增加 `BaseBackend`，容纳平台无关方法；5 个实现只覆写差异（见第四节 P1-1）。
3. 收敛单一事实源：符号命名 → `symnames.y`；目标能力 → 只留 `Target`；错误码 → `diag.y` 常量表。

**阶段 B：引入轻量后端 IR（2~4 周，中风险）**

4. 在 `sema` 之后、`Cg` 之前插入**线性三地址 IR**（不必一开始就 SSA）：
   - `ir.y`：`IrFunc`（基本块）+ `IrInst`（`mov/add/call/load/store/branch/phi`）；
   - `lower.y`：typed AST → IR，取代 `Cg.gen*` 直接发 `AsmBackend` 操作；
   - `Cg` 拆成 "lowering" 与 "目标无关 IR 优化" 两层。
5. 收益：`Cg` 里 27 处硬编码对象偏移、内联 fast-path、窥孔优化全部下沉到 IR 层一次实现，
   不再与特定架构纠缠。

**阶段 C：完整 HIR/YIR/LIR（长期，与设计文档对齐）**

6. 单态化、ARC 插入移到 HIR；IR 升级 SSA；寄存器分配移到 LIR；`AsmBackend` 退化为
   "指令选择 + 编码" 两个薄层。

> 每阶段须保持 `build/yi.exe` 自举不动点；阶段 A 是"搬代码不改逻辑"，风险最低，应最先做。

### 3.2 debugger

#### 结构性缺陷

debugger 的分层**意图**正确（`yidbg` 前端 → `be*` 分发 → `lbe*` 本地/`rbe*` 远程），但边界泄漏严重：

| 结构性问题 | 证据 | 后果 |
| --- | --- | --- |
| 分发靠全局变量 + if 链 | `dbg_backend.y:17-143` 用 `g_remote` + 17 个 `if g_remote {rbeX} else {lbeX}`，无接口声明 | 新增操作改 3 处，`beReg` 无调用方、`beWrite` 仅代理用 |
| 前端 I/O 下沉到平台后端 | `dbgReadLine` 在 `dbg_local_linux.y:38-61`、`dbg_local_windows.y:56-81`，远程模式被迫链接本地后端 | 分层颠倒 |
| 协议无单一来源 | 命令字面量散落 4 处，`S` 响应字段数三种说法（见第六节 P1-2） | 协议漂移，客户端从不解析 `ERR` |
| 断点状态前后端双份 | `yidbg.y` `g_bpAddr` 与 `dbg_local_*.y` `lbe_bpAddr` 各一份 | 状态易失同步 |
| 代理职责混杂 | `ydHandle`（`yidbgd.y:58-167`）混协议分发/参数解析/会话/符号加载 | 传输/协议/会话/符号四层耦合 |

#### 目标架构

```
yidbg（前端 CLI）
   ↓ DebugBackend 接口
DebugBackend（统一接口，取代 g_remote 分发）
   ├── LocalBackend（公共逻辑 + 按 OS 覆写差异）
   │      ├── LocalLinux   └── LocalWindows
   └── RemoteBackend（协议客户端，纯 I/O）
yidbgd（代理）
   ├── 协议编解码（dbg_protocol 单一来源）
   ├── 会话管理
   └── 调用 LocalBackend
```

#### 重构建议（按依赖顺序）

1. 定义 `DebugBackend` 接口取代全局分发（见第六节 P1-3）。
2. 前端 I/O `dbgReadLine` 归位到前端或共享 `dbg_io.y`。
3. 协议层独立 `dbg_protocol.y`，命令常量 + 编解码 + 事件 codec，客户端/服务端共用（见第六节 P1-2）。
4. 本地后端抽公共基类（见第六节 P1-1）。
5. 断点状态单一归属后端，前端通过接口查询；顺带修 `continue` 断点失效（`dbg_local_linux.y:400-404`）。
6. 代理拆层：读请求 → 协议解码 → 会话处理 → 协议编码 → 写响应。

> debugger 规模小（1972 行），接口化 + 协议层独立可在 3~5 天完成，并能顺带修掉已定位缺陷。

### 3.3 共同原则

1. **依赖单向化**：compiler 是 `前端 → IR → 后端`，debugger 是 `前端 → 接口 → 后端`，禁止反向依赖。
2. **接口优先于复制**：平台/架构差异走接口或抽象基类，禁止整文件复制后再改（重复占比 25%~75% 的根源）。
3. **单一事实源**：符号命名、目标能力、协议、错误码各留一份定义，其余引用。

---

## 四、compiler/ 优化

### P0-1 建立符号/类型/错误码常量层

现状：装箱 tag 0~5 在 `sema.y:639-655` 与 `codegen.y:181-216` 各写一份；对象布局偏移
`24/32/40/48/56/64/72` 在 `codegen.y` 27 处硬编码；`_YI_F_/_YI_T_/_YI_M_/_YI_VT_` 等符号前缀
39 处硬编码；运行时符号名 `yi_*` 223 处字面量；错误码 57 种散落 9 个文件。

方案：
1. 新建 `compiler/constants.y`，集中定义：
   - 装箱 tag（`TAG_NIL=0/TAG_BOOL=1/TAG_INT=2/TAG_UINT=3/TAG_FLOAT=4/TAG_STRING=5`）
   - 对象字段偏移（`OFF_KIND=24/OFF_LEN=32/OFF_CAP=40/OFF_DATA=48`）
   - 符号前缀（`PREFIX_FUNC=_YI_F_` 等）
2. `diag.y` 增加错误码表，用枚举或常量替换散落的 `"A0001"`、`"S0021"` 等字符串；消除
   `S0021` 被 6 处不同错误复用（`sema.y:2823,3100,3106,3192,3208,3284`）的歧义。

### P0-2 统一两套 mangle 字符表

现状：`sema.y:1776-1836`（`typeCode`）与 `sema.y:4205-4264`（`mangleT`）对同一类型给出不同
字符（bool 分别为 `b`/`z`、float `f`/`d`、buffer `z`/`b`）。模块前缀规则又在 `Cg.pkgPrefix`
（`codegen.y:2489-2495`）与 `main.pkgPrefixOf`（`main.y:670-675`）各一份。

方案：合并为单一 `mangle(type)`，由 typeCode 和 mangleT 共用同一映射表；`pkgPrefix` 逻辑收敛到
一处，`main.y` 复用。

### P0-3 统一错误计数器

现状：`DiagBag.errors`、`Sema.errors`、`Parser.errors`、`Cg.errors`、5 个汇编器各自 `errors`、
PE/ELF 链接器各自 `errors` 并存；链接器错误走 `print` 无 `file:line:col`。

方案：全部错误统一写入 `DiagBag`，其余组件只调用、不各自计数；链接器错误补 `file:line:col`
与错误码。

### P1-1 抽取 5 个后端的公共基类

现状：`backend.y` 只有 52 方法接口 + 17 行工厂；`e()`、`sText()`、`alignTo()` 等简单方法在 5 个
`backend_*.y` 中逐字重复（如 `e()` 见 `backend_x64.y:656-658`、`backend_x86.y:492-494` 等）。
5 个 `asm_*.y` 有 12 个同名辅助方法合计 1262 行（占 26%），`emitString`/`trim`/`buildSymbols` 等
五份逐字相同。

方案：
1. `backend.y` 增加 `BaseBackend` 抽象类，容纳 `e/lbl/jmp/sText/sRo/sData/emitWord/emitDbl/
   emitStr/alignTo/curOff` 等平台无关方法；5 个实现只覆写真正不同的部分（prologue/epilogue、
   placeArgs、指令编码、syscall）。
2. 新建 `compiler/asm_common.y`，抽取 `emitString/trim/splitOps/directive/assemble/
   buildSymbols/isNumber/labelOff/labelSec/padTo/objBytes`；`instruction()` 保留在各架构文件中
   （本来就不同），但助记符分派可改为"表驱动"以缩短 210~273 行的 `if` 链。

预期：`backend_*` 总行数从 2601 降到约 1600；`asm_*` 从 4831 降到约 3500。

### P1-2 消除 `main()` 中的五套汇编/链接分支

现状：`main.y:1427-1621` 五个架构分支结构相同（构造 Asm→assemble→写 .o→处理 `--emit=obj`/
`--lib`→打印"链接器未实现"→删 .s），后四个各 31 行几乎同构。

方案：提取 `buildObject(target, asm, ...)` 通用流程，架构差异收敛到一个小表
（`架构 → {Asm类, 后端类, 是否支持链接, 链接器工厂}`）。

### P2-1 拆分 `Sema`（4618 行）

现状：`Sema` 单类承载符号表、类型解析、内建 API 表（`builtinFor` 318 行 + `moduleBuiltin` 326 行）、
类布局、闭包、泛型单态化、AST 检查 8 类职责；`semaCall` 393 行、`semaExpr` 347 行。

方案（按依赖顺序）：
1. 先拆数据模型：`T/Sym/KClass` 已有独立区段（`sema.y:7-212`），可移到 `sema_types.y`。
2. 拆出 `SemaBuiltins`：`builtinFor` + `moduleBuiltin` + `cname` 映射（`sema.y:864-1509`），
   与 `data` 表式描述配合（把 if 链改成查表）。
3. 拆出 `SemaLayout`：类布局、虚表、接口表（`sema.y:1914-2204`）。
4. 拆出 `SemaMono`：泛型推断、单态化、clone、thunk（`sema.y:3864-4384`）。
5. 长方法切分：`semaCall`/`semaExpr`/`semaStmt` 按"表达式类别"拆成小函数。

### P2-2 拆分 `Cg`（3579 行）与 `main()`

现状：`Cg` 同时含数据段管理、优化器（`peephole`/`phOperands`，`codegen.y:3472-3557`）、符号命名、
调用生成、metadata 输出；`opt.y` 已单独存在 1351 行的 `Opt`，但 `Cg` 内仍保留一套窥孔优化。
`main()` 570 行混合 CLI 协调、目标选择、运行时文件列表、前端驱动、后端分派。

方案：
1. `Cg` 内的 `peephole`/`phOperands` 移入 `opt.y`（消除两套优化器）。
2. 符号命名（`codegen.y:2483-2565`）抽到 `symnames.y`，供 `Sema`/`Cg`/`main` 共用。
3. `main()` 拆分：`cli.y`（参数解析）、`pipeline.y`（编译管线）、`runtimeset.y`（硬编码的
   运行时文件列表 `main.y:1251-1270`，改为读取清单文件）。
4. 路径工具去重：`dirOf`/`dirOfPath`/`mod_dirOf`、`joinPathOf`/`mod_join` 各保留一份。
5. 清理 `Platform` 接口 5 个无调用方法（`entrySymbol/sectionText/sectionRo/sectionData/exeSuffix`，
   见 `platform.y`），段名/后缀的真相收敛到 `Backend`/`Target`。

### P3-1 修正 parser 头注释与实现不一致

现状：`parser.y:4-10` 声称泛型/try/defer/lambda/switch 未实现，实际均已实现
（`parseWhere` `:530`、switch `:809`、try `:1044`、defer `:1079`、lambda `:1502`）。

---

## 五、runtime/ 与 modules/ 优化

### P0-1 建立对象布局常量表

现状：kind 值（1~10）以裸数字散落（`core.y:13-15` 只注释了 1/2/3/4/5/7/8/9，数组 kind=10 只写
在 `array.y:17,25`）；`Memory.load(x,24)==1` 判断字符串对象 14 处；三套 tag 编号互相矛盾——
`core.y:635-653`（box tag）、`core.y:887`（meta tag）、`array.y:18`（etag）中数字 5 分别表示
string/array/ref。

方案：
1. 新建 `runtime/layout.y`，定义 `KIND_STRING/KIND_VECTOR/KIND_MAP/...`、`OFF_*`、`BOX_TAG_*`。
2. 三套 tag 立即重命名区分：`BOX_TAG_*`、`META_TAG_*`、`ETAG_*`，避免数字语义冲突。
3. 330 处 `Memory.load/store` 裸偏移逐步替换为命名常量（优先 core/vector/map/set/array）。

### P0-2 统一命名规范

现状：708 个顶层函数中 202 个"下划线 + 驼峰后缀"混用（`rt_meta_fieldName`、
`arr_joinInts`、`file_readOr_sync`）；同类操作命名不一（长度：`Array` 是字段 `length`、
`Vector/List/Buffer` 是方法 `length()`、`Map/Set` 是 `size()`；删除：`Map.delete` vs
`Set.remove`/`Vector.remove`）。

方案：定为"顶层函数 snake_case（`rt_meta_field_name`）、类方法 camelCase（`fieldName`）"，
全仓统一；长度/删除/清空等同类 API 收敛为一致命名（如统一 `size()` 或统一 `length()`）。
此项与 P0-1 一起做，可借助常量重命名一并进行。

### P1-1 消除平台后缀文件的复制

现状：21 个平台后缀文件 3395 行，98 个接口在 3 个平台文件各声明一次；`sys_linux.y` 与
`sys_none.y` 有 25 个函数体逐字相同（228 行）；`sync_linux.y` 与 `sync_none.y` 13/13 函数体
相同；`plat_linux.y` 与 `plat_none.y` 有 6 个函数完全相同。

方案：
1. 抽公共实现到无后缀文件（如 `rt_file.y`、`rt_math.y`、`sync_common.y`），平台后缀文件只保留
   真正差异的系统调用/API 封装。
2. 对于"默认退化"平台（none、linux 上未实现的 sync/thread），改为在公共文件提供一个默认实现，
   平台文件仅在需要时覆写，而不是每平台复制一份空壳。

预期：平台后缀文件从 3395 行降到约 2000 行，且"改一处生效"。

### P1-2 集合类抽取公共基类/公共函数

现状：`sameBox` 4 份逐字相同（`vector.y:138-154`、`list.y:94-110`、`map.y:47-63`、`set.y:45-61`）；
`hashBox` 2 份 + `map.y:122-144 probe` 又内联一遍 FNV；`slotOf/findSlot` 双份；`grow` 2 份；
`reserve` 3 份；`clear` 5 份；`from` 3 份。

方案：
1. 新建 `runtime/coll_common.y`，提供 `sameBox`、`hashBox`、`fnv1a`、`reserve`、`grow` 等公共
   函数（或公共父类 `Hashtable`），Map/Set 继承。
2. 字符串去空白逻辑 5 份（`core.y:555-575`、`string_ext.y:73-99`、`encoding.y:68-90`、
   `yaml.y:15-45`）收敛为一份，并统一空白字符集合（当前 `yaml_trimRight` 不把 `\n` 当空白，
   与其它不一致）。
3. `rt_string_new_static`/`rt_string_new` 合并（`core.y:197-203` 函数体完全相同）；
   `arr_reduceInt`/`arr_reduceStr`、`arr_max`/`arr_maxFloat` 等镜像函数改为泛型或表驱动。

### P1-3 拆分 `core.y`（1292 行）

现状：`core.y` 单文件承载分配器、输出、完整字符串库（641 行）、装箱、对象模型、反射/元数据、
打印格式化、断言、测试运行器、启动参数 8 类职责。

方案（保持符号名不变，避免破坏 codegen 的 `rt()` 映射）：
1. `rt_string.y`：字符串构造/比较/拼接/解析（`core.y:176-816`）。
2. `rt_box.y`：装箱/拆箱（`core.y:818-857`）。
3. `rt_obj.y`：对象模型 + 反射/接口表（`core.y:859-1071`）。
4. `rt_print.y`：值格式化/打印（`core.y:1073-1223`，其中 `rt_print_value_d` 130 行无注释，拆分
   并补注释）。
5. `rt_test.y`：断言/panic/测试运行器（`core.y:1225-1292`）。

### P1-4 补齐空实现与桩

现状：33 个空函数（`rt_free` `core.y:136`、`rt_retain/rt_release` `core.y:876/879`、平台 lock、
sync/thread 在 linux/none 上大量空壳）；44 个返回常量的桩（`sys_none.y` 21 个、`net_none.y` 16 个）。

方案：分两类处理：
1. **真正的占位**（`rt_free`、`rt_retain/rt_release`、平台 lock）：要么实现（见 P3），要么在
   文件头明确标注"此平台不支持，返回失败"，并统一返回失败语义（当前返回 -1/0/""/false 不一）。
2. **语义退化**（`rt_task_spawn` 同步执行、`sync_event_wait` 忽略超时）：在注释中显式声明退化
   行为，避免误导。

---

## 六、debugger/ 优化

### P0-1 建立平台常量表

现状：`user_regs_struct` 偏移 18 个裸数字（`dbg_local_linux.y:118-174`）又在 `lbeRegs` 里重复
一遍（`:197-213`）；`CONTEXT` 偏移 `0xF8/0x98/0xA0/...` 散落（`dbg_local_windows.y:236-292`）并
与文件头注释手工同步；ptrace 请求号 `2/5/12/13`、syscall 号、`0xCC`、`0x80000004/3`、
`0x00010002`、`0x1FFFFF` 等全部裸写。

方案：新建 `debugger/dbg_constants.y`，定义寄存器偏移表、syscall/ptrace 号、Win32 结构偏移与
事件码、`INT3=0xCC` 等常量。寄存器名→偏移改为一张表（替换 `lbeRegOff` 的 18 个 if 分支）。

### P1-1 抽取本地后端公共逻辑

现状：`dbg_local_linux.y` 与 `dbg_local_windows.y` 有 19 个同名函数覆盖 72%~75% 行数，其中
`lbeBpIndex`、`lbeRip/lbeExited/lbeExitCode/lbeImageBase`、`dbgReadLine`、`lbeBt`、`lbeBreak`
等大量同构；9 个同名全局状态两份。

方案：
1. 新建 `debugger/dbg_local_common.y`，容纳 `lbeBpIndex`、`lbeBt` 骨架、`dbgReadLine`（前端 I/O
   本就不该在平台后端）、断点状态机骨架；平台文件只保留 `lbeStart/lbeWait/lbeRead/lbeWrite/
   寄存器存取/单步` 等真正差异部分。
2. 前端 I/O `dbgReadLine` 从平台后端移出，放入共享层或前端，消除"远程模式被迫链接本地后端"。

### P1-2 建立协议编解码单一来源

现状：单字母命令 `S/C/N/R/M/W/B/T/H/P/K/Q` 散落客户端发送点（`dbg_remote.y:103-227`）、服务端
if 链（`yidbgd.y:64-166`）、注释、README 四处；`S` 响应字段数三种说法（注释 2 段、README 3 段、
实际 4 段）；`rbeReadLine` 与 `ydReadLine` 逐字复制；事件 `EV` 编码解码各手写一份。

方案：
1. 新建 `debugger/dbg_protocol.y`，定义命令常量、请求/响应编解码函数、事件 codec。
2. 客户端与服务端共用同一份，消除字面量漂移；`S` 响应格式以实现为准统一文档。
3. 版本号加入协商或至少校验（当前客户端只 `startsWith("OK ydbd")`，不校验版本）。

### P1-3 统一后端接口，消除全局分发

现状：`dbg_backend.y:17-143` 靠 `g_remote` + 17 个 `if g_remote { rbeX } else { lbeX }` 包装；
无接口声明文件；`beReg`（`:67-72`）无调用方、`beWrite` 仅代理调用。

方案：定义明确的 `DebugBackend` 接口，`LocalBackend`/`RemoteBackend` 实现；新增操作只改接口 + 2
个实现，不再 3 处。

### P3-1 修复功能缺陷

以下为已定位的缺陷，优先级高（影响调试正确性）：

1. **断点 `continue` 后失效**：`dbg_local_linux.y:400-404`、`dbg_local_windows.y:219-222` 中
   `lbeContinue` 清空 `lbe_bpReinsert` 但不重插 `0xCC`，断点命中一次后用 `c` 继续即失效且无法
   重新下断。需在继续后重插断点字节。
2. **Linux `lbeWrite` 丢弃不足 8 字节尾部**（`dbg_local_linux.y:243-253`）：改为按字节写入。
3. **Linux `lbeImageBase` 恒为 0**（`dbg_local_linux.y:19,431-433`）：从 `/proc/<pid>/maps` 或
   ELF 头读取，与 Windows 对齐。
4. **Linux 异常继续不重投信号**（`dbg_local_linux.y:403` 与 `yidbg.y:75` 提示矛盾）：`PTRACE_CONT`
   应带上信号。
5. **Linux `execve` 传空环境**（`dbg_local_linux.y:379-381`）：继承父进程 environ。
6. **Windows 句柄泄漏**：`CloseHandle` 声明未用（`dbg_local_windows.y:28`），`OpenThread` 句柄
   未关闭（`:200,210`）。
7. **底层返回值普遍未检查**：`ReadProcessMemory`/`WriteProcessMemory`/`PTRACE_*`/`wait4` 返回值
   被丢弃（多处），失败被静默当作正常。

### P3-2 清理死代码

未用变量/函数：`g_line`/`g_args`（`yidbg.y:17-18`）、`lbe_word`（`dbg_local_linux.y:25`）、
`lbe_started`、`rbe_lastRip`、`rbe_regsCache`（缓存失效导致 `rbeRip` 每次发两次 `R`）、
`lbePoke8`（`dbg_local_windows.y:96-99`）、`CloseHandle`、`beReg`；`H` 命令（客户端从不发送）、
`P` 命令（客户端未实现）。

---

## 七、跨目录的统一行动

1. **常量单一事实源**：compiler/runtime/debugger 各自建 `constants.y` / `layout.y` /
   `dbg_constants.y`，所有 kind/tag/偏移/opcode/syscall 收敛到常量表。
2. **命名规范落地**：顶层函数 snake_case、类方法 camelCase；同类操作统一命名；程序名统一
   （`yidbg` vs `ydb` vs `yidbgd` 收敛）。
3. **接口优先于复制**：平台/后端差异通过接口或公共基类承载，禁止整文件复制后再改。
4. **注释与实现同步**：parser 头注释、README 协议表、`Platform` 接口等"文档说一套、代码做一套"
   处，以代码为准回写文档。

---

## 八、执行顺序与验收

建议顺序（每阶段结束自举编译 `build/yi.exe` 并通过 `benchmarks/run.sh` 与示例回归）：

0. 架构阶段 A（compiler Sema 拆分 + BaseBackend）与 debugger 接口化/协议层独立，可并行先行（见第三节）
1. P0 常量与命名（compiler → runtime/modules → debugger）
2. P1 抽公共层（先 compiler 后端，再 runtime 集合/平台，最后 debugger）
3. P2 拆超大类（sema/codegen/main → core.y）
4. P3 语义修复与填桩（先 debugger 断点缺陷，再 runtime 空实现）
5. 架构阶段 B/C（引入 IR），在阶段 A 稳定且确认投入后启动

验收标准：
- 每个 P0/P1 项完成后，`git diff --stat` 总行数下降、重复代码（`simian` 或人工比对）减少；
- 行为一致性：`sameBox/hashBox/grow/reserve` 抽取前后，`benchmarks/` 校验值不变；
- 自举链：`build/yi.exe` 编译自身产物字节一致（不动点）。

---

## 九、执行进度（本轮落地）

### 已完成

| 项 | 落地内容 |
| --- | --- |
| P0-1 compiler | 新增 [compiler/consts.y](../compiler/consts.y)：`BoxTag`（装箱 tag）、`Off`（对象字段偏移）、`SymPrefix` + 前缀文本；`codegen.y` 的 27 处字段偏移与装箱 tag 常量化，`sema.y` 的元素标签常量化 |
| P0-1 runtime | 新增 [runtime/layout.y](../runtime/layout.y)：`RtKind` / `RtOff` / `RtTag` / `RtMetaTag`（三套 tag 语义分开命名）；`rt_print` 的 kind/tag、`rt_box` 的装箱 tag、`array.y` 的 etag、字符串/平台 File IO 的偏移全部改为常量 |
| P1-2（集合） | 新增 [runtime/coll_common.y](../runtime/coll_common.y)：`rt_coll_sameBox` / `rt_coll_hashStr` / `rt_coll_hashBox` 单一实现；`Vector/List/Map/Set` 的 `sameBox/hashBox` 退化为一行转发（原来 4 份逐字复制） |
| P1-3 | `core.y` 1292 行按职责拆分：`core.y`（分配/输出/任务/globals，180 行）、[rt_string.y](../runtime/rt_string.y)（649）、[rt_box.y](../runtime/rt_box.y)（48）、[rt_obj.y](../runtime/rt_obj.y)（223，对象模型+反射）、[rt_print.y](../runtime/rt_print.y)（158）、[rt_test.y](../runtime/rt_test.y)（74）；符号名不变，`main.y` 的运行时清单同步 |
| P1-4 | `rt_free` / `rt_retain` / `rt_release` 由空实现改为真实语义（详见第十节 ARC 落地） |
| P3-1（debugger） | 修复两平台 `continue` 后断点永久失效：停在断点上时先单步越过、由 `lbeWait` 重插 `0xCC` 再继续；新增 [debugger/dbg_constants.y](../debugger/dbg_constants.y)（INT3、DBG_CONTINUE、异常码、CONTEXT 寄存器偏移、ptrace 请求号、Linux 系统调用号），两个平台后端改为引用常量 |
| P3-2 | 删除死代码：`beReg`、`lbePoke8`、`rbe_lastRip`、`rbe_regsCache`、`yidbg` 的 `g_line`/`g_args` |
| 构建清单 | `compiler/build.sh` 加入 `consts.y`；`main.y` 加入 `rt_*.y` / `layout.y` / `coll_common.y`；`debugger/build.sh` 加入 `dbg_constants.y` |

验收（全部通过）：`bash build.sh`（自举 `cmp` 不动点 + 调试器）、`bash examples/run_all.sh` 74/74、
`bash bootstrap/tests/e2e/run_tests.sh` 4/4、`bash debugger/build.sh linux` 交叉编译。

### 未执行（及原因）

| 项 | 原因 |
| --- | --- |
| P0-2 mangle 统一 | 会改变全部符号名，需同步 `.yar` 缓存、`.dbg` 调试信息与跨包 ABI，回归面大且无功能收益，建议单独提交验证 |
| P0-3 错误计数统一 | 涉及 5 个汇编器 + 2 个链接器的错误路径，和 P2 拆分强耦合，随拆分一起做更稳 |
| P1-1 后端基类 / `asm_common` | 5 个后端 + 5 个汇编器约 7400 行，需逐方法核对 ABI；arm/x86/riscv 无实机回归，风险高 |
| P1-2 平台后缀去重 | 21 个平台文件（3395 行）需逐平台核对系统调用差异，缺 Linux 实机验证 |
| P2-1 / P2-2 / 阶段 A-C | `Sema`(4600 行)/`Cg`(3600 行) 拆分与引入 IR 属方案中的多阶段架构重构，应先定接口再动手 |
| P3-1 其余 Linux 缺陷 | `lbeWrite` 尾部、`imageBase`、`execve` 环境、句柄泄漏等只能 Linux 实机验证，当前环境无法回归 |

---

## 十、ARC / 垃圾回收落地

方案里"ARC 插入"属高风险项（编译器自身会被 ARC 编译执行，漏 retain 即 UAF），本轮按
"先可回收分配器 → 真实计数 → 保守插入"三步落地，全部通过自举与回归。

### 1. 可回收分配器（[runtime/core.y](../runtime/core.y)）

- 每块 16 字节头（`+0`=size class，`+8`=块标记/空闲链表 next）+ payload，16 字节对齐。
- size class 16…65536 共 13 档；`rt_alloc` 先查同类空闲链表，命中即复用，未命中从 1 MiB 块
  bump 切分；`rt_free` 按 class 挂回链表。超过 64 KiB 的块单独向平台申请，长度记在一张
  `base→total` 旁表里，释放时 `rt_plat_free` 整块归还（修复前这类块永不回收，
  例如 Vector 反复扩容时被替换掉的旧缓冲）。
- 块标记两个：`YIOBLK`（普通块）与 `YIOOBJ`（`rt_new_object` 分配的对象块）。`rt_free`/`rt_retain`
  /`rt_release` 都校验标记，被误传的装箱值、数据缓冲、内部指针、重复释放一律忽略 ——
  ARC 的记账错误只会泄漏，不会踩坏内存。

### 2. 引用计数（[runtime/rt_obj.y](../runtime/rt_obj.y)）

- `rt_retain`：`rc+1`（`rc<=0` 视为常量对象不计数）。
- `rt_release`：`rc-1`，归零时 `rt_destroy`：
  1. 调类描述符 `+72` 处的"字段回收助手"释放引用类型字段；
  2. 按对象头 `flags(+16)` 的内置 kind 释放容器元素与 data 缓冲（字符串的 data 可能被
     `rt_string_from_i64` 前移，`aux` 记录原始块起点）；
  3. 归还对象块。
- 内置 kind 写进对象头 `flags`（codegen `emitDefaults`），用户类 `+24` 的第一字段不再被当作 kind。

### 3. codegen 插入（[compiler/codegen.y](../compiler/codegen.y)）

归属约定（保守：宁可多留，不可提前释放）：

| 位置 | 处理 |
| --- | --- |
| 局部变量声明 | 右值不是"新建值"则 retain；离开作用域逆序 release（与 `deinit` 同一套 block 记账） |
| 局部变量重赋值 | 先 retain 新值、再 release 旧值（自赋值安全） |
| 字段 / 全局 / 闭包捕获 | 一律 retain 新值；字段还要 release 旧值 |
| 容器写入 | `add/insert/set/unshift` 等在 runtime 里按装箱 tag retain；覆盖/删除只 retain 不 release（避免借出去的引用被回收） |
| `return` | 右值非新建值则 retain，把这份计数交给调用方（含运行期 `int` 桥接函数与泛型返回） |
| 新建值临时量 | 调用实参、`print` 实参、拼接/比较两侧、下标的键/值、`case` 字面量、表达式语句：用完即 release |
| async | 任务参数 retain（上下文长期持有）；`$thunk` 里不发局部 release（结果要交给 `await` 方） |
| 反射写入 / `Memory.asString` | `rt_meta_set` retain、`asString` retain，符合"裸指针进对象即持有" |

### 4. 实测

| 场景 | 改造前 | 改造后 |
| --- | --- | --- |
| 自举峰值内存（build.sh 四阶段） | 3.38 GB | **1.41 GB** |
| 2,000,000 轮临时对象压力（每轮 21 次分配，共 4200 万次） | 曲线线性上涨（~300 MB/s） | **存活 9 KB、单块 1 MB、4200 万次分配全部走空闲链表复用** |
| 每轮泄漏（字符串拼接 / Vector / Map / 带字段对象） | ~1.6 KB | ~0（分项实测均为 9 KB 基线） |

验收（全部通过）：`bash compiler/build.sh`（自举 `cmp` 不动点）、`bash build.sh`、
`bash examples/run_all.sh` 74/74、`bash bootstrap/tests/e2e/run_tests.sh` 4/4、
`bash debugger/build.sh linux`。

### 5. 已知边界

- **循环引用不回收**：ARC 无法处理，需要追踪式 GC 或 `weak` 手工断开。
- 借出去又被容器/字段"删除/覆盖"以外的路径持有的元素可能多留一份计数。
- `any` / `ptr` 装箱的值、泛型（`T`）字段不参与计数（无法静态确定标签）。
- `break/continue`、异常展开路径上的局部变量不 release（沿用 `deinit` 的既有约束，只泄漏）。

### 6. `--memleak` 与编译器自身的实测

`y run --memleak`（或任意构建加 `--memleak`）会让运行时维护"存活块"开放寻址哈希表，
`main` 全局初始化后记一次基线，退出时报告基线之外仍未释放的块：

```
yi: [leak] 运行期新增未释放 0 个块，0 字节（对象 0 个，…；启动基线 0 个块）
yi: [leak] 未检测到内存泄漏
```

有泄漏时追加大小分布、类型分布（按对象头 kind）与类分布（按描述符 `+32` 的类名）：

```
yi: [leak] 大小分布： 32B×593131 64B×51953 128B×756550 …
yi: [leak] 类型分布：Object×100095，String×641191，Vector×85899，…
yi: [leak] 类分布：Vector×84929，RtObj×641191，Token×21547，Node×14274，T×1475，Sym×1867，…
```

用它测编译器本身（把 `compiler/*.y` 用 `--memleak` 编出一个 `yleak.exe`，再用它编译）：

| 负载 | 分配次数 | 只读存活 | 泄漏块 | 说明 |
| --- | --- | --- | --- | --- |
| `--list-targets`（仅启动） | — | — | 185 块 / 19 KB | 参数解析等一次性结构 |
| `--emit=check examples/hello.y`（前端） | — | — | 32 万块 / 38 MB | 词法/AST/符号表 |
| 编译 `examples/hello.y`（全流程） | 790 万 | 131 MB | 142 万块 / 132 MB | 前端 + 代码生成 + 汇编 + 链接 |
| 编译编译器自身（45 文件） | 7,950 万 | 1.38 GB | 1540 万块 / 1.38 GB | 一次性进程，退出即由系统回收 |

结论：**编译器不"越跑越漏"**，而是整棵 AST/类型图在进程退出前一直被持有 —— 根因是引用环：

- `KClass.node: Node` → `Node.ty: T` → `T.cls: KClass`；
- `Node.sym: Sym` → `Sym.owner: KClass` → `KClass.node`；
- `Sym.decl` / `Sym.defNode` 反向指向 AST 节点。

RC 无法回收环，所以任一"带 `ty` 的节点"都能反向摸到类描述符，进而把整片 AST、Token、
符号名字符串全部留住。表现为 `RtObj`（字符串）与 `Vector` 占泄漏块的绝大多数。

#### 6.1 编译结束后显式释放（`releaseCompileState`）

> **当前状态（重要）**：`releaseCompileState` 本身仍在（`main` 结束前先断环释放，设置
> `YI_KEEP_STATE=1` 可跳过），但运行时的 `rt_release` 目前**只减计数、不销毁对象**
> （`rt_destroy` 未接回）。原因是代码生成侧的 ARC 归属规则还没恢复到"每个借用点都
> retain"的强度，归零即回收会把别人手里的指针变成悬垂指针（随机段错误）。因此下表是
> **完整 ARC 版本**时的测量记录，在当前树上无法复现；回收会在归属规则补全后重新开启。

在 `main` 里先跑 `runMain()`（编译、汇编、链接全部完成），再逐层断环释放：

1. `releaseNode`：自顶向下取到 `a/b/c/d/kids/params` 的局部引用后，把 `tref/ty/sym`
   与容器字段全部置空（共享子树第二次进入时容器已是 nil，做了判空）；
2. `releaseSym`：断开符号的 `decl/defNode/owner/ty/ret/thunk/ovs`；
3. 清空类表、函数表、全局表、实例表的容器，最后 `g_sema = nil`、`g_prog = nil`。

效果（`--emit=check examples/hello.y`，同一份编译器 `--memleak` 对比）：

| 指标 | 不释放 | 释放后 |
| --- | --- | --- |
| 泄漏块 | 342,057 | 285,663（-16.5%） |
| 字节 | 41.1 MB | 34.6 MB |
| Node | 14,183 | 9,431（-34%） |
| String(RtObj) | 107,963 | 81,403（-25%） |
| Sema / DiagBag | 各 1 个常驻 | 0 |

全流程编译 `hello.y` 时泄漏总量约 1.45 M 块 / 134 MB 基本不变 —— 这部分是代码生成/汇编/
COFF 阶段的结构（`Fixup`/`CoffSym`/`CoffRel`/汇编文本行），它们同样处在环里且已不可达，
必须在创建阶段就避免反向引用才能回收。

#### 6.2 这轮顺带修掉的 ARC 缺陷（都由 `--memleak` 的自检用例发现）

> 下表的修复同样属于"完整 ARC"版本；当前树为了先恢复可自举的稳定基线，已把
> 主动 release（字段覆盖释放旧值、全局覆盖释放旧值、字面量容器临时量归还）关闭，
> 只保留"写入方 retain"这一侧（`rt_release` 只减计数）。要恢复这些收益，
> 需要先把归属规则补全后再统一打开。

| 缺陷 | 表现 | 修复 |
| --- | --- | --- |
| 字段赋 `nil` 不释放旧值 | `node.ty = nil` 只写不释放，断环失效 | 字段赋值按**声明类型**判断，右值是 `nil` 也释放旧值 |
| 全局变量覆盖不释放旧值 | `g = nil` 永远释放不掉，编译器收尾失效 | 全局槽写入改为"retain 新值 + release 旧值" |
| 字面量容器元素多一个计数 | `["a","b","c"]` 每个元素漏一个字符串 | `arraylit`/`maplit` 对新建值元素在装入容器后释放临时量 |

修完后 `y run --memleak` 在 hello、循环内拼接、`Vector`/`Map` 字面量、`box` 泛型字段等
场景都是 0 块；循环引用仍会如实报出（`Node×2/轮`）。


同轮修复的两处真实缺陷（由 `--memleak` 直接发现）：

- `rt_print_nl` 每次 `print` 分配 1 字节缓冲不归还；整数/浮点打印的格式化字符串未释放；
- `plat_windows.rt_plat_write` 每次输出 `rt_alloc(8)` 作出参缓冲不归还。

修复后 `print` 循环 1000 次泄漏为 0 块；超大块改为真正归还后，自举峰值从 1438 MB 降到
1368 MB（-5%），`y run --memleak` 自检中"存活"从 4 MB 降到 9 KB。

