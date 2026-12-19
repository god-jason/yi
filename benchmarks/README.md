# YI / C / Go 典型性能对比

同一套基准（相同算法、相同规模、相同输出校验值）分别用 C、Go、YI 实现，
由 `run.sh` 统一编译、计时（外部墙钟，取多次最小值）并生成对比表。
另有 `compile.sh` 度量**编译器自身**的编译吞吐（缓存冷热、优化等级、前端/后端）。

## 目录

```
benchmarks/
├── run.sh              # 运行时基准：编译 + 运行 + 生成 RESULTS.md
├── compile.sh          # 编译器基准：编译耗时/吞吐 + 生成 RESULTS_COMPILE.md
├── README.md           # 本文件
└── src/
    ├── loop.{c,go,y}      # 整数算术循环（CPU 密集、取模/乘法）
    ├── fib.{c,go,y}       # 递归 fib(n)（函数调用开销）
    ├── array.{c,go,y}     # 动态数组：追加、步长遍历、按索引随机读写
    ├── map.{c,go,y}       # 哈希表：插入 + 查找（int 键）
    ├── string.{c,go,y}    # 字符串构造与字符访问
    ├── sort.{c,go,y}      # 快速排序（递归 + 大量下标读写）
    ├── matrix.{c,go,y}    # 矩阵乘法（N×N 三重循环、扁平数组索引）
    ├── obj.{c,go,y}       # 对象分配 + 接口/虚表派发
    ├── float.{c,go,y}     # 双精度 sqrt、乘加、浮点转整数
    ├── bytes.{c,go,y}     # 字节缓冲写入 + 小端 32 位读取
    ├── sieve.{c,go,y}     # 埃氏筛（字节标记表 + 素数计数/求和）
    └── hashstr.{c,go,y}   # 字符串键哈希表（构造键 + 插入 + 查找）
```

## 运行

```bash
bash benchmarks/run.sh            # 运行时基准（每个基准跑 3 次取最小值）
REPS=5 bash benchmarks/run.sh     # 更多次
SCALE=2 bash benchmarks/run.sh    # 规模翻倍
BENCHES="matrix bytes" bash benchmarks/run.sh   # 只跑指定项

bash benchmarks/compile.sh        # 编译器自身性能（缓存冷热 / -O0..-O3/-Os）
REPS=5 bash benchmarks/compile.sh
```

输出：

- `run.sh`：终端对比表 + `benchmarks/RESULTS.md`（环境、构建耗时、运行耗时、
  相对 C 的倍率、校验值一致性），中间产物在 `benchmarks/out/`；
- `compile.sh`：终端表格 + `benchmarks/RESULTS_COMPILE.md`（编译耗时、词法单元数、
  万词法/秒吞吐），中间产物在 `benchmarks/out/compile/`。

## 运行时基准说明

| 名称 | 主要压力 | 默认规模 N |
| --- | --- | --- |
| loop | 64 位整数乘加、取模（CPU/整数单元） | 80,000,000 |
| fib | 递归调用（栈帧、调用约定） | fib(36)，约 4800 万次调用 |
| array | 动态数组扩容、遍历、随机下标读写 | 12,000,000 |
| map | 哈希表插入与查找（int 键） | 1,500,000 |
| string | 短字符串构造（数字转字符串 + 拼接）与字符访问 | 1,200,000 |
| sort | 快排递归 + 大量数组读写 | 1,200,000 |
| matrix | N×N 三重循环乘加 + 一维数组索引计算 | 450（约 9100 万次乘加） |
| obj | 逐迭代对象分配 + 接口方法派发 | 8,000,000 |
| float | 双精度 `sqrt`、乘加、浮点转整数截断 | 20,000,000 |
| bytes | 逐字节写入 + 小端 32 位批量读取 | 28,000,000 |
| sieve | 埃氏筛字节标记表（稀疏写入 + 素数求和） | 20,000,000 |
| hashstr | 字符串键构造、哈希、插入与查找 | 800,000 |

每个程序支持可选命令行规模参数（`./loop_c.exe 5000000`），`run.sh` 通过它统一缩放。

## 编译器基准说明

`compile.sh` 度量四类场景（耗时取 `REPS` 次最小值，并统计输出里的词法单元数）：

| 场景 | 说明 |
| --- | --- |
| `hello` 冷/热缓存 | 单文件程序；`--no-cache` 与复用 `build/cache/*.yar` 对比 |
| `wordcount` 冷/热缓存 | 叠加 13 个模块库（`modules/`），体现库缓存收益 |
| 自编译 `--emit=check` | 只跑词法/语法/语义（前端吞吐，单位：万词法/秒） |
| 自编译 `-O0/-O1/-O2/-O3/-Os` | 全流程（前端 + 优化器 + 代码生成 + 汇编 + 链接） |

## 公平性说明

- C：`gcc -O2`；Go：`go build`（默认优化）；YI：`build/yi.exe`（自举编译器，
  默认 `-O2`：常量折叠/传播/死代码/强度削弱/内联）。
- 计时在进程外部用墙钟测量，包含进程启动与运行时初始化；每项先热身一次，
  再取 `REPS` 次最小值，降低调度噪声。
- 各语言输出 `RESULT <校验值>`，脚本会核对三种语言结果一致，确保没有
  “被优化掉”或算法不一致导致的误判。
- C 的 `array` 基准使用 `malloc` 预分配（贴近 C 的常规写法），YI 使用 `Vector<T>.add`
  动态追加（贴近 YI 的常规写法）；`map` / `hashstr` 基准 C 使用开放寻址自实现，
  Go 使用内置 `map`，YI 使用运行时 `Map<K,V>`。
- `obj` 基准：C 用 `malloc` + 函数指针，Go 用接口 + 结构体指针，YI 用 `class` +
  `interface`（YI 的分配器是 bump 分配、不做回收，因此该项分配成本偏低）。
- `bytes` / `sieve` 基准：C 用 `malloc`/`calloc` 裸数组，Go 用 `[]byte`，
  YI 用运行时 `Buffer`（带边界检查的 `getUint8/setUint8/getUint32`）。
- `float` 基准三种语言都按同一顺序做 IEEE 双精度运算，最后用整数校验值输出，
  避免浮点格式化差异。
- 结果只反映本机当前工具链；横向比较看倍率，不要跨机器直接比较绝对毫秒。
