# YI Language 编译器（自举工程）

本仓库是 YI 语言的自举编译器工程：

| 目录 | 内容 | 产物 |
| --- | --- | --- |
| `bootstrap/` | 初代编译器（C 实现，stage-0） | `bootstrap/bs-yi.exe` + `bootstrap/libyirt.a` |
| `compiler/` | **正式编译器（YI 语言实现，自带 x86-64 后端）** | `build/yi.exe`，可自举 |
| `modules/` | YI 标准库（YI 实现，Windows 优先） | `.yo` 目标文件 |
| `examples/` | 示例与测试程序（YI 实现） | 可执行文件 |

设计依据：[docs/YI语言设计文档v1.0.md](docs/YI语言设计文档v1.0.md)。

## 一、自举链（bootstrap chain）

`yi` 完全用 YI 语言写，**运行时不依赖初代编译器**：它自己做词法、语法、语义分析与
x86-64 代码生成，只把"汇编 + 链接"交给系统 `gcc`（与 `bs-yi` 相同的做法）。
初代编译器只在**构建** `yi` 时用作 stage-0。

```bash
# stage-0：构建初代编译器（C 实现）
xmake -P bootstrap

# stage-1：用初代编译器编译 YI 写的正式编译器
./bootstrap/bs-yi.exe compiler/yi.y compiler/source.y compiler/diag.y \
    compiler/target.y compiler/token.y compiler/lexer.y compiler/parser.y \
    compiler/sema.y compiler/codegen.y compiler/platform.y compiler/backend.y \
    -o build/yi.exe

# stage-2：正式编译器编译自身（自举验证）
./build/yi.exe compiler/yi.y compiler/source.y compiler/diag.y \
    compiler/target.y compiler/token.y compiler/lexer.y compiler/parser.y \
    compiler/sema.y compiler/codegen.y compiler/platform.y compiler/backend.y \
    -o build/yi-self.exe

# stage-3：自举产物再次编译自身，产物与 stage-2 大小一致（不动点）
./build/yi-self.exe compiler/yi.y ... -o build/yi-self2.exe
```

实测：stage-2 与 stage-3 产物均为 978,240 字节，自举已收敛。

## 二、正式编译器 `yi` 的管线

```
源文件收集（平台后缀）→ 词法 → 语法（完整 AST）→ 语义（类型/布局/虚表/接口表）
→ x86-64 汇编 → gcc -c → 与 libyirt.a 链接 → exe
```

| 文件 | 职责 |
| --- | --- |
| [compiler/yi.y](compiler/yi.y) | 命令行、源文件收集、管线编排、汇编/链接驱动 |
| [compiler/lexer.y](compiler/lexer.y) | 词法器（注释/转义/0x/浮点/区间/运算符） |
| [compiler/parser.y](compiler/parser.y) | AST + 递归下降解析（表达式优先级、语句、类/接口/枚举成员） |
| [compiler/sema.y](compiler/sema.y) | 类型系统、符号表、类布局（字段偏移/虚表槽/接口表）、内置函数 |
| [compiler/codegen.y](compiler/codegen.y) | x86-64 代码生成（Win64 ABI、装箱、虚调用、接口派发、数据段） |
| [compiler/backend.y](compiler/backend.y) | `AsmBackend` 接口 + x86-64 / x86-32 / arm64 / armv7 / riscv64 五个指令后端 |
| [compiler/platform.y](compiler/platform.y) | `Platform` 接口 + Windows / Linux / Darwin 三个平台实现 |
| [compiler/target.y](compiler/target.y) | 目标矩阵与 ABI 描述（架构 × 系统） |
| [compiler/diag.y](compiler/diag.y) / [token.y](compiler/token.y) / [source.y](compiler/source.y) | 诊断、词法单元、源文件 |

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
./build/yi.exe examples/hello.y -o build/hello.exe
./build/yi.exe --list-targets
./build/yi.exe --emit=tokens examples/hello.y
./build/yi.exe --emit=ast    examples/collections.y
./build/yi.exe --emit=asm    examples/hello.y -o build/hello   # 输出 .s
./build/yi.exe --emit=check  --target=x64-linux examples/unixdemo.y
./build/yi.exe --lib modules/log/log.y -o build/log.yo
./build/yi.exe --test examples/platform.y -o build/platform_test.exe
./build/yi.exe -v --keep examples/calc.y -o build/calc.exe
```

## 四、目标矩阵与验证程度

| 架构 | 后端实现 | windows | linux | darwin |
| --- | --- | --- | --- | --- |
| x64 | `X64Backend`（Win64 / SysV） | **完整链接运行（实测）** | 生成汇编 | 生成汇编 |
| x86 | `X86Backend`（i386 cdecl，32 位字长） | 生成汇编 + `gcc -m32` 汇编通过 | 生成汇编 | 不适用（无 i386 macOS） |
| arm64 | `Arm64Backend`（AAPCS64 / Win-ARM64） | 生成汇编 | 生成汇编 | 生成汇编 |
| arm | `ArmBackend`（AAPCS + VFP） | 生成汇编 | 生成汇编 | 生成汇编 |
| riscv | `RiscvBackend`（RV64GC / LP64） | 生成汇编 | 生成汇编 | 生成汇编 |

- **实测可运行**：`x86_64-windows-gnu`（本机 MinGW 汇编 + 链接 + 运行全部示例与自举）。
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
`enum`（显式与自增值）、完整表达式（算术/比较/逻辑/位运算/三元/强转/成员/下标/调用/
`new`/数组与映射字面量）、`if/else`、`while`、C 风格 `for`、`for in`（Range/Array/
Set/Map/string）、`break/continue/return`、`test "..."`、`print/assert/panic`、
`Math/Number/Date/Timer/os/File/Array.from/Set.from` 命名空间与集合/字符串方法。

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
bash bootstrap/tests/e2e/run_tests.sh          # 端到端：4 个用例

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

1. 五个架构后端均已实现，但只有 `x86_64-windows-gnu` 在本机完成"汇编 + 链接 + 运行"
   验证；x86-32 完成汇编校验；arm64 / arm / riscv 与 linux / darwin 需要交叉工具链与
   对应平台的 `libyirt` 运行时才能产出可执行文件。
2. 目标文件由外部汇编器（`gcc` / `clang`）产出；自研 COFF/ELF/Mach-O 写入器未实现。
3. 不做 ARC 回收（生成代码不插入 retain/release），长生命周期程序会持续增长内存。
4. 无优化 pass：每个表达式都落栈槽，未做寄存器分配。
5. `.yar` 打包与 `alink/adump/afmt/alint/atest/abind` 等工具未实现。
6. `bs-yi` 的异常展开用 Win64 汇编恢复上下文（无 DWARF `.eh_frame`）。
7. 模块系统是"多文件合并为一个编译单元"，尚无独立编译 + 链接的模块边界。
