# YI 语言编译器 v1.0

本文描述 YI 编译器的**内部设计**。语法规范见 [YI语言设计文档v1.0.md](YI语言设计文档v1.0.md)，
调试器见 [YI语言调试器v1.0.md](YI语言调试器v1.0.md)。

YI 编译器是**自举**的：编译器本身用 YI 语言写成，不依赖初代编译器的 C 运行时，
也不依赖外部汇编器/链接器——它自己做词法、语法、语义分析、五种架构的机器码编码、
COFF 目标文件写出与映像链接。

---

## 1. 自举链

```
stage-0：初代编译器（C 实现）        bootstrap/ → bs-yi.exe（自带 C 运行时 libyirt.a）
stage-1：用初代编译器编译 YI 编译器   bs-yi.exe compiler/*.y → build/yi.exe
stage-2：正式编译器编译自身（验证）    build/yi.exe compiler/*.y → yi-self.exe
stage-3：自举产物再次编译自身（不动点） yi-self.exe compiler/*.y → yi-self2.exe
```

实测 stage-2 与 stage-3 产物字节一致，自举已收敛；全过程只调用 `yi` 自己。

```bash
xmake -P bootstrap            # stage-0
bash compiler/build.sh        # 一键构建到 bin/y.exe
./bin/y.exe examples/hello.y -o out/hello.exe
./bin/y.exe build             # 按当前目录 y.mod 编译工程
```

---

## 2. 目录结构

| 目录 | 内容 | 产物 |
| --- | --- | --- |
| `bootstrap/` | 初代编译器（C 实现，stage-0） | `bootstrap/bs-yi.exe` |
| `compiler/` | 正式编译器（YI 实现，自带后端） | `build/yi.exe` |
| `modules/runtime/` | 内置类型运行时（YI 实现） | 随用户程序一起编译 |
| `modules/` | 标准库（YI 实现，Windows 优先） | `.yo` 目标文件 |
| `debugger/` | 调试器（YI 实现） | `bin/ydb.exe` / `bin/ydbd.exe` |
| `examples/` | 示例与测试程序 | 可执行文件 |

---

## 3. 编译管线

```
源文件收集（平台后缀 + 运行时源码）
  → 词法（lexer.y，逐字符扫描，产出 Token）
  → 语法（parser.y，完整 AST）
  → 语义（sema.y，类型/布局/虚表/接口表）
  → 优化（opt.y，AST 级：常量折叠/传播/死代码/强度削弱/内联）
  → 机器码编码（按目标架构的自带汇编器，写 COFF 目标文件）
  → 链接（pe.y 出 PE32+，elf.y 出 ELF64 静态可执行文件）
```

### 3.1 编译器源文件

| 文件 | 职责 |
| --- | --- |
| `lexer.y` | 词法分析，关键字/运算符/字面量（双引号字符串、单引号字符 `'a'` → ASCII 码） |
| `parser.y` | 语法分析，AST 构建 |
| `sema.y` | 语义分析：类型解析、类布局、虚表、接口表、单态化 |
| `opt.y` | AST 优化器：折叠、传播、死代码、强度削弱、内联 |
| `codegen.y` | 代码生成：AST → 汇编文本（经 backend 抽象操作） |
| `backend.y` / `backend_*.y` | 后端接口 + 五架构实现 |
| `asm_*.y` | 五架构汇编器（文本 → 机器码/COFF） |
| `coff.y` | COFF 目标文件格式 |
| `pe.y` | PE32+ 链接器 |
| `elf.y` | ELF64 链接器 |
| `diag.y` | 诊断（错误/警告收集与格式化） |
| `consts.y` | 编译期常量（BoxTag / Off / ObjKind / SymPrefix） |
| `target.y` | 目标三元组矩阵 |
| `platform.y` | 平台差异（OS/可执行后缀/工具链） |
| `mod.y` | `y.mod` 工程文件解析 |
| `cache.y` | 库缓存（`.yar`） |
| `main.y` | 入口：CLI、管线调度 |

---

## 4. 目标矩阵

20 个目标三元组（`target.y`），架构 × 平台：

| 平台 | x64 | x86 | arm64 | arm | riscv |
| --- | --- | --- | --- | --- | --- |
| windows | ✅ 全链路 | 汇编 | 汇编 | 汇编 | 汇编 |
| linux | 链接 ELF | 汇编 | 汇编 | 汇编 | 汇编 |
| darwin | 汇编 | 汇编 | 汇编 | 汇编 | 汇编 |
| none（裸机） | 链接 ELF | 汇编 | 汇编 | 汇编 | 汇编 |

- ✅ = 后端完整（可编译 + 链接）；「汇编」= 只能 `--emit=asm/obj`，链接器尚未实现。
- `none` 平台无 CRT、无系统调用、无导入表。
- 当前只有 `x86_64-windows-gnu` 与 `x86_64-linux-gnu` 全链路可用（见 `main.y` 的 `nativeX64`）。

---

## 5. 后端架构

### 5.1 分层

代码生成器只面向「栈槽 + 抽象操作」：每个值占一个 8 字节帧槽，后端把抽象操作
翻译成具体指令（`backend.y:5-13`）。

```
codegen.y（AST → 抽象操作）
  → backend.y（AsmBackend 接口，52 方法）
  → backend_*.y（五架构实现：prologue/epilogue/placeArgs/算术/比较/调用）
  → asm_*.y（汇编器：文本 → 机器码 + 重定位）
  → coff.y → pe.y / elf.y
```

### 5.2 五架构后端

| 后端 | 目标 |
| --- | --- |
| `backend_x64.y` + `asm_x64.y` | x86-64 |
| `backend_x86.y` + `asm_x86.y` | x86（32 位） |
| `backend_arm64.y` + `asm_arm64.y` | AArch64 |
| `backend_arm.y` + `asm_arm.y` | ARMv7 |
| `backend_riscv.y` + `asm_riscv.y` | RISC-V 64 |

### 5.3 调用约定

- **Win64**：整型参数 `rcx/rdx/r8/r9`，浮点 `xmm0-3`，32 字节 shadow space，额外参数入栈。
- **SysV**：整型参数 `rdi/rsi/rdx/rcx/r8/r9`，浮点 8 个 xmm 寄存器。
- 返回值 `rax` / `xmm0`。
- 每函数固定帧指针 `rbp`，prologue/epilogue 完整。
- x86-64 的 Windows/Linux 目标不调用 `gcc`：汇编与链接都由 YI 代码完成。

### 5.4 运行时符号映射

自举模式下，`codegen.y:128-140` 的 `rt()` 把 `yi_xxx` 改写成 `_YI_F_rt_xxx`
（若原名已带 `rt_` 前缀则直接用 `_YI_F_xxx`）。符号前缀集中定义在 `consts.y`：

| 前缀 | 含义 |
| --- | --- |
| `_YI_F_` | 函数 |
| `_YI_T_` | 类型描述符 |
| `_YI_M_` | 类方法 |
| `_YI_VT_` | 虚表 |
| `_YI_G_` | 全局变量 |

---

## 6. 优化器

`opt.y` 是 AST 级优化器（语义分析之后、代码生成之前），默认 `-O2`：

1. 常量折叠：整型 `+ - * / % & | ^ << >>` 与比较、布尔、一元运算
2. 字符串字面量拼接：`"a" + "b"` → `"ab"`
3. 代数化简：`x+0 x-0 x*1 x*0 x/1 x&0 x|0 x^0 x<<0 !(!x) -(-x)`
4. 常量分支：`if` 常量条件只留被选分支、`while false` 删除
5. 常量安全：除 0 / -1、移位越界、溢出运算不折叠
6. 局部常量传播、死代码消除、强度削弱（2 的幂乘除模）、`inline` 展开

优化等级：`-O0`（关）/ `-O1` / `-O2`（默认）/ `-O3`；`-Os` / `-Oz` 体积优先。

---

## 7. 对象布局与装箱

运行时对象统一 24 字节对象头（`modules/reflect/type.y` + `compiler/consts.y`）：

```
偏移  字段
+16   flags（内置 kind 标记）
+24   kind    （对象类型号）
+32   len
+40   cap
+48   data
+56   esz     （原生数组元素宽度）
+64   etag    （原生数组元素标签）
```

16 字节装箱值 `{tag, payload}`，tag 定义（`consts.y` 的 `BoxTag`）：

| tag | 含义 |
| --- | --- |
| 0 | nil |
| 1 | bool |
| 2 | int |
| 3 | uint |
| 4 | float |
| 5 | 引用（对象指针） |

对象 kind（`ObjKind`）：1=String 2=Vector 3=Map 4=Set 5=Buffer 8=Error 9=Event 10=Array。

### 7.1 字段与元素的宽度

基础类型不装箱，按自然宽度存字段与数组元素（`sema.y` 的 `primWidth` / `T.bwidth`）：
`bool/byte/uint8/int8` = 1、`uint16/int16` = 2、`uint32/int32/float32` = 4，其余
（`int/uint/int64/uint64/isize/size_t/float/float64/double` 与所有引用类型）= 8。

- 字段布局（`resolveClass`）：按自身宽度紧密排布，偏移按宽度对齐（装箱的泛型字段
  16 字节、按 8 对齐）；因此 `class P { var ok: bool; var n: int }` 里 `n` 在 +32。
- `Array<T>` 元素：`T.esz` 取 `elemSizeOf`，数据区按 `len * esz` 紧凑分配，
  元素地址 = `data + i * esz`。
- 访存：宽度 1/2/4 走 `loadFldN/storeFldN`（x64 用 `movzbq/movsbq/movzwq/movswq/
  movslq/movl` 与 `movb/movw/movl`；其余后端用字节搬运拼装）。读入时按符号/零
  扩展到 64 位，算术按 64 位进行，写回截断到字段宽度。
- `float32`：内存里是 32 位位模式，读写时经运行期 `f32_to_f64` / `f64_to_f32`
  （`modules/runtime/mem.y`，按位重排）与双精度互转。
- 局部变量、参数、全局变量仍用 8 字节槽；`Vector<T>` 元素仍是 16 字节装箱值。

---

## 8. 指针与内存访问

语言级指针语法（`&x` / `*p` / `p[i]` / `p.f` / `p ± n` / `sizeof(T)`）跨语义与代码生成两层实现。

### 8.1 内存读写方式

裸内存读写一律用语言级指针语法完成，运行时**不再提供** `rt_mem_load/load8/store/
store8/ptr/frame` 这类原语：读 `*((Ptr<int>)addr)`、写 `*((Ptr<byte>)addr) = b`、
指针 ↔ 整数用 `(int)p` / `(Ptr<T>)addr`（见 8.2、8.5）。

`modules/runtime/mem.y` 只剩一个仍由编译器内联的入口：

| 名字 | 处理 |
| --- | --- |
| `rt_mem_as_string(addr)` | 地址 → 字符串引用（位直通，不做拷贝与校验），`sema.y` 的 `intrinsicCname` 登记为 `yi_mem_asstr` |
| `rt_mem_f64_bits(f)` | 普通函数（函数体就是 `*((Ptr<int>)&f)`）。编译器源码 `asm_*.y` 写 `.double` 时要取位模式，而它们还要被 stage-0（`bootstrap/by.exe`）编译，stage-0 侧按内建内联，故保留同名普通实现；反向转换用 `strconv.bits_f64` |

### 8.2 取地址与解引用

- 取地址 `&x`：`parser.y:1341` 生成 `addrof` 节点；`sema.y:2574` 返回 `Ptr<elem>`；
  `codegen.y` 的 `genAddrOf` 把变量/字段/数组元素的地址装入栈槽。
- 解引用 `*p`：`parser.y:1350` 生成 `deref` 节点；`sema.y:2581` 令结果类型为 `Ptr<T>.elem`；
  读写统一走 `codegen.y` 的 `loadAt` / `storeAt`：按 `T` 的自然宽度选整字或
  `loadFldN` / `storeFldN`（见 7.1）。

元素宽度判定复用 `sema.y` 的 `elemSizeOf`：取类型的 `bwidth`（1/2/4/8，见 7.1）。

### 8.3 sizeof(T)

`sizeof(T)` 是编译期求值的表达式：复用 `elemSizeOf` 求元素宽度；对类类型取字段布局
算出的字节数（`resolveClass` 已经算出各字段偏移与对象大小）。代码生成阶段直接替换成
整数常量，不产生运行期开销。

### 8.4 指针下标 / 算术 / 字段访问

- `p[i]`：`sema.y` 的 `index` 语义分支按 `n.a.ty.kind == "ptr"` 分派；地址 = `base +
  sizeof(T) * i`，再按 8.2 解引用。
- `p ± n`：`sema.y` 二元运算语义按 `ptr` 类型步进 `sizeof(T)`；结果仍是 `Ptr<T>`。
- `p.f`：`sema.y` 的 `semaMember` 按 `Ptr<T>` 展开为「解引用 + 字段偏移」，字段偏移来自
  `KClass` 布局。

### 8.5 指针与整数互转

`(int)p` 是纯位直通的 cast（指针值当整数用，不再经过 `rt_mem_ptr`）；`(Ptr<T>)addr`
同样位直通，不生成任何检查或转换指令。

### 8.6 unsafe 语义

当前**不做 unsafe 检查**：`unsafe` 关键字在词法/语法层保留（`lexer.y:262`、
`parser.y:1060`），但语义阶段不强制要求指针运算处于 `unsafe` 块内。指针运算可在任意
位置使用；未来如需收紧，在 `sema.y` 的 `unsafe` 分支补检查即可。

---

## 9. 运行时

运行时由 YI 实现（`modules/runtime/*.y`），随用户程序一起编译，不单独链接。源码按职责拆分：

| 文件 | 职责 |
| --- | --- |
| `core.y` | 启动、`panic`/`assert`、内置错误类描述符登记（`rt_set_error_descs`）；标准输出/错误在 `modules/os/io.y`（`write_stdout/write_stderr`） |
| `const.y` | 目标常量 `PLATFORM`/`ARCH`（编译器注入初值） |
| `object.y` | 对象基类 `Object`（所有类隐式继承：`toString/typeName/equals`）+ 对象分配 `rt_new_object`（按描述符 size 分配、字段清零、打对象块标记）+ `rt_is_obj`（指针是否为对象块起点，ARC 用） |
| `string.y` | 字符串类 `String`（构造/比较/拼接/查找/解析/格式化，原 `rt_string_*` 已并入） |
| `mem.y` | 内存工具：字符串视图 `rt_mem_as_string`（编译器内联为位直通）、浮点位模式 `rt_mem_f64_bits`（普通函数，stage-0 兼容名）+ 堆分配器 `rt_alloc/rt_free` + `memcpy/memset/memcmp/strlen`（纯 YI）+ 小工具 `mem_put_num`（十进制补零写入缓冲）/`mem_ld32`（读 C 结构体 32 位有符号字段）。裸内存读写直接用指针语法，不再有 `rt_mem_load/store/...` 原语 |
| `any.y` | `any` 的装箱值类 `Any`（实例方法：`tag/value/set/copy/setAuto/text/isNil`）+ 全局 `rt_nil_box` |
| `modules/reflect/type.y`（基础库） | 类型与标签：`Kind`/`Off`/`Tag`/`MetaTag` 枚举、`rt_kind_name`、类型/接口判定（`rt_itab`/`rt_is_instance`/`rt_box_*`/`rt_any_*`/`rt_type_name`） |
| `gc.y` | 引用计数回收（ARC）：`rt_retain`/`rt_release`/`rt_destroy`、自检统计 `g_arc_*`（归零即回收，不提供关闭开关） |
| `print.y` | 值格式化/打印：`print(...v)` / `println(...v)`（变参 any，空格分隔，后者带换行）、`prints`（字符串）、`print_cstr`（C 字符串）、`print_depth` 递归展开容器 |
| `memleak.y` | `--memleak` 泄漏跟踪与报告（原 core.y 内） |
| `modules/runtime/common.y` | 容器公共逻辑（装箱值相等/哈希/引用计数） |
| `array.y` `error.y` `event.y` | 原生数组 / 错误 / 事件 |
| `modules/runtime/buffer.y` | 可增长字节缓冲 `Buffer`（`writeUint*` 大端 / `writeUint*LE` 小端、`writeBytes(byte[])`、`bytes/toString`，兼作字符串拼接工具） |
| `modules/runtime/*.y`（同属基础库） | `Vector` `Set` `Map` `List` 容器类 |
| `modules/os/plat_<os>.y`（基础库） | 平台层（堆分配、字节读写 `read/write(fd,…)`、停机、睡眠、入口参数、内存原语、任务线程） |
| `modules/os/sys_<os>.y`（基础库） | 系统实现：`exec/cwd/pid/now/sleep`、随机数、`localtime`、Linux 的 `rt_sys_call` 原语 |
| `modules/thread/thread*.y`（基础库） | 任务/线程：`rt_task_new`、`task_spawn/task_join` 与 `Thread`（Windows 走 CreateThread；Linux/裸机同步退化） |
| `modules/os/prog_<os>.y`（基础库） | 入口参数解析 `plat_args`，公共部分 `prog.y`（`argc/argv/args`） |
| `modules/os/env_<os>.y`（基础库） | 环境：`getenv/setenv/tempdir/homedir`，公共部分 `env.y`（`env_or`） |
| `modules/os/io.y`（基础库） | 标准输入/输出/错误：`Stdio`（`read(byte[])` / `write(byte[])` / `writeString(string)`）+ `stdin/stdout/stderr` 常量，以及运行时统一入口 `write_stdout/write_stderr`；底层是平台层字节读写 `read/write(fd,…)` |
| `modules/runtime/crt_<os>.y` | `memcpy`/`memset`/`memcmp`/`strlen`（Windows 转发 msvcrt，Linux/裸机为纯 YI 循环） |
| `modules/fs/fs.y` + `fs_<os>.y`（基础库） | 文件系统：`fs_<os>.y` 直接实现 `open/read/write/seek/close/flush/exists/remove/rename/mkdir/size/list`，`fs.y` 提供 `read_text/write_text/read_bytes/...` 文本与二进制封装 |
| `modules/io/io.y`（基础库） | 字节流接口 `Stream`（`Reader/Writer/Seeker/Flusher/Closer` 聚合）与 `stream_*` 工具 |

内存：size class 空闲链表分配器（1MiB 整块申请、释放复用）+ 引用计数（`gc.y`）；

---

## 10. 诊断

`diag.y` 统一收集错误/警告，格式与初代编译器一致：

```
file:line:col: error[CODE]: message
```

错误码前缀：`L` 词法、`P` 语法、`S` 语义、`C` 命令行、`A` 汇编。

---

## 11. 命令行

```
用法: y [选项] <入口.y> [更多.y ...]
      y build [选项]     按当前目录的 y.mod 编译工程
      y clean [选项]     清理库缓存、输出与中间产物
      y run <文件.y> [选项] [-- 程序参数]
                         编译并立即运行

选项:
  -o <文件>          指定输出文件
  --arch <架构>      目标架构：x64 / x86 / arm64 / arm / riscv（默认 x64）
  --platform <平台>  目标平台：windows / linux / darwin / none
  --noabi            不依赖任何 ABI/CRT（等价 --platform none）
  --target <目标>    目标三元组或 arch-os 简写
  --list-targets     打印目标矩阵
  --no-opt           关闭优化器
  -O0/-O1/-O2/-O3    优化等级（默认 -O2）
  -Os / -Oz          体积优先
  --emit=tokens      输出词法单元
  --emit=ast         输出语法树
  --emit=asm         只生成汇编文本
  --emit=obj         只生成 COFF 目标文件
  --emit=check       仅做词法/语法/语义检查
  --lib              库方式编译（不要求 main，产出 .yo）
  --test             启用 test 块
  --leak-check       目标程序退出前打印内存分配统计
  --memleak          检测内存泄漏
  --keep             保留 .s/.o 中间文件
  -v, --verbose      显示过程
  --version          显示版本
  -h, --help         显示帮助
```

---

## 12. 工程文件（y.mod）

`y.mod`（兼容旧名 `yi.mod`）放在工程根目录，使用 YAML 子集描述工程。`mod.y` 的
`ModFile.find()` 从当前目录向上查找两级：每级先找 `y.mod`，再找 `yi.mod`
（当前目录、上级、上上级）。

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
  - ../modules/net/net.y
modules:
  - runtime
```

### 12.1 格式与字段

每行是 `key: value` 或 `- item`；`#` 开头的行是注释，空行忽略；值可用单引号或双引号
包裹（去掉外层引号），未加引号的值在 `#` 处截断为注释。缩进不参与语义：`- item`
归属最近一个列表键；只支持 `sources` / `deps` / `modules` 三个列表键，不支持行内列表
或嵌套映射，未知键忽略。

| 键 | 说明 |
| --- | --- |
| `name` / `version` / `description` | 元信息，`--info` 展示 |
| `arch` | 默认架构；规范化为 `x64` / `x86` / `arm64` / `arm` / `riscv`（接受 `amd64`/`x86_64`、`i386`/`i686`、`aarch64`、`armv7`/`armv6`、`riscv64` 等别名） |
| `platform` | 默认平台；规范化为 `windows` / `linux` / `darwin` / `none`（接受 `win`/`win32`/`win64`、`gnu`/`gnu-linux`/`unix`、`macos`/`mac`/`osx`、`bare`/`baremetal`/`noos`/`freestanding`/`elf`） |
| `entry` | 入口源文件（相对 y.mod 所在目录） |
| `output` | 默认输出文件（相对 y.mod 所在目录） |
| `sources` | 源文件/通配符列表（相对 y.mod 所在目录） |
| `deps` / `modules` | 依赖模块/目录列表；两个键合并后同样处理 |

### 12.2 构建行为

- 目标优先级（`resolveTarget`）：`--target` > `--arch`/`--platform` > `y.mod` 的
  `arch`/`platform` > 本机默认；输出优先级：`-o` > `y.mod` 的 `output` > 按入口推导。
- `y build`：必须能找到 `y.mod`/`yi.mod`（否则 `C0007`），且不接受源文件参数
  （`C0008`）；未给输入时使用 `entry` + `sources`。默认使用 `ModFile.find()` 查找到的
  工程文件，也可用 `--mod <文件>` 指定其它 mod 文件（见 §12.6）。
- 普通 `y`：未给输入文件且 `entry` 非空时也用 `entry` + `sources`；给了显式输入
  文件时忽略 `entry`/`sources`，但 `arch`/`platform` 与 `deps`/`modules` 仍生效。
- `y --info` 调用 `ModFile.describe()` 打印解析出的工程字段；`y clean` 删除
  `-o`/`output` 指定的输出及其 `.dbg`/`.map`，并清理缓存目录的 `.yar` 与
  `compiler/build/tmp` 下的中间产物。

### 12.3 源文件收集

- `sources` 普通路径按 `y.mod` 目录相对解析，原样加入输入列表；含 `*` 的项按通配符
  展开：`*` 任意串、`?` 单字符，`dir/` 定位目录，`**` 表示递归子目录。
  `*.y` 只收当前目录，`**/*.y` 递归整个工程目录，`src/*.y` 收指定目录；
  展开结果按路径字节序排序，保证不同文件系统的目录顺序下产物一致；通配符没匹配到
  任何文件时报 `C0012`。
- `deps` 与 `modules` 合并处理：每个条目依次在 `<编译器根>/modules/<名>`、
  `<编译器根>/<名>`、`<y.mod 目录>/<名>` 查找目录，递归收集目录下全部 `.y` 加入
  输入；三处都找不到报 `C0009`。条目也可直接写目录路径。
- 平台后缀过滤（`suffixMatches`）：文件名主体以 `_windows` / `_linux` / `_darwin`
  结尾的只在对应系统编译，`_unix` 只在 linux/darwin，`_none`/`_bare` 只在平台 none，
  `_test` 只在 `--test`；不匹配的输入被跳过，入口文件不匹配报 `C0005`。
- 伴随文件（`addCompanions`）：每个显式输入 `foo.y` 会自动检查同目录的
  `foo_windows.y`、`foo_linux.y`、`foo_darwin.y`、`foo_unix.y`、`foo_none.y`
  （以及 `--test` 下的 `foo_test.y`），存在且匹配当前目标的加入输入。
- 同目录工程单元（`addSiblingSources`）：入口文件所在目录若存在 `y.mod` 或
  `yi.mod`，该目录下所有 `.y`（不含子目录，按平台后缀过滤）自动并入同一编译单元，
  文件之间无需互相 `import`。子目录不在此列，按 §12.5 的严格子目录模块机制处理。

### 12.4 `.y/` 构建目录（目标规范，尚未实现）

`y build` 的目标行为是在 `y.mod` 所在目录创建 `.y/` 并集中存放所有构建产物：

| 目录 | 内容 |
| --- | --- |
| `.y/cache/` | 库缓存（`.yar` 文件，默认缓存目录；`--cache-dir` 可覆盖） |
| `.y/temp/` | 编译临时文件（汇编/链接中间文件） |
| `.y/objs/` | 目标文件（各单元 `.o`） |
| `.y/bin/` | 生成的二进制文件（`output`/`-o` 未指定时的默认输出目录） |

`.y/` 由 `y build` 自动创建，可整体删除后重建，不纳入版本控制；`y clean` 清理
`.y/` 下的构建产物及 `output` 指定的输出。

当前实现尚未切换到该布局：缓存默认仍在 `compiler/build/cache`（`--cache-dir`），
临时文件/中间产物在 `compiler/build/tmp`，输出由 `-o`/`y.mod` 的 `output` 指定。

### 12.5 子目录模块（目标规范，尚未实现）

`y.mod` 所在目录为工程根目录；根目录下的每个子目录都是一个独立模块，按相对路径
递归识别，模块名用 `/` 分隔（如 `lib/util`），根目录自身的 `.y` 属于主模块。同一
模块目录内的文件共享包级命名空间，可裸名互访；不同子目录模块之间互相引入必须走
严格模块机制：

- 只能用 `import "<相对 y.mod 目录的模块路径>"` 或 `import "<模块路径>" as <别名>`
  引入其它模块（默认前缀为路径末段），成员带模块前缀访问；跨模块使用的符号必须在
  声明处加 `export`，否则报 `S0060`；裸写其它模块的符号报 `S0068`/`S0069`。
- 相对文件导入 `import "xxx.y"`（含 `./`、`../`）只把文件纳入编译单元，不提供跨
  模块可见性，不能绕过前缀与 `export` 规则。
- 模块归属由源文件所在目录决定，与收集方式（`entry` / `sources` / 通配符 /
  `deps` / `modules` / 伴随文件 / `import` 展开）无关；`runtime` 照旧自动并入且可
  裸用。
- 现状：`pkgOfPath` 只把路径中的 `modules/<包>/` 映射为包名，`y.mod` 工程内文件
  （含子目录）包名均为空、共用同一命名空间；严格的子目录模块隔离尚未实现，当前
  子目录之间可不经 `import` 直接裸名互访。

### 12.6 指定工程文件（`--mod`，目标规范，尚未实现）

`y build` 默认使用 `ModFile.find()` 查找到的 `y.mod`（或 `yi.mod`）；也可用
`--mod <文件>` 指定一个 mod 文件，用于同一工程的多种构建/输出：

- `--mod <文件>` 直接使用指定文件，不再向上查找默认 `y.mod`；路径相对当前目录
  解析。指定文件不存在（或未给 `--mod` 且找不到默认工程文件）报 `C0007`。
- 指定文件与 `y.mod` 格式相同；其中所有相对路径（`entry`、`sources`、
  `deps`/`modules`、`output`）以该 mod 文件所在目录为基准；`.y/` 构建目录与缓存、
  `addSiblingSources` 的工程目录判断也都以该 mod 文件所在目录为准。
- 同一工程可放多个 mod 文件（如 `y.mod`、`y_dbg.mod`、`y_lib.mod`），分别声明
  入口、源文件子集、目标平台或输出；用 `y build --mod y_dbg.mod` 切换，不改动
  默认 `y.mod`。输出优先级仍为 `-o` > mod 的 `output` > 默认 `.y/bin/`，目标优先级
  仍为命令行 > mod 的 `arch`/`platform` > 本机默认。
- 现状：`parseArgs`/`Options` 尚无 `--mod` 选项，`runMain` 只调用 `ModFile.find()`；
  指定 mod 文件与多输出构建尚未实现。

---

## 13. 库缓存

`cache.y` 实现 `.yar` 库缓存：把 runtime 与 modules 的编译结果按哈希缓存，
避免每次都重编。`--cache-dir` 指定目录，`--no-cache` 关闭。

---

## 14. 已知限制

- 仅 x64 的 Windows/Linux 全链路可用，其它架构只有汇编器（链接器未实现）。
- 无独立 IR：AST 直接生成机器码（设计文档规划 HIR/YIR/LIR 三层，尚未落地）。
- 泛型按擦除处理，无单态化专门优化。
- 内存用引用计数回收（始终开启：归零即归还缓冲/元素/对象块，不提供关闭开关）；循环引用不回收。
  自举链全程开启回收（`compiler/build.sh` 不再需要 `--arc-off`）。
- `async/await` 语法暂未实现（只保留语法说明），并发请直接用 `thread` 包或阻塞接口。
