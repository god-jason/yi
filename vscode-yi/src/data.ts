// YI 语言的静态 API 数据，来源：compiler/lexer.y、compiler/sema.y、runtime/、modules/

export interface ApiEntry {
    label: string;
    detail: string;
    doc?: string;
}

type Raw = [string, string];

function sigs(raw: Raw[]): ApiEntry[] {
    return raw.map(([sig, doc]) => {
        const i = sig.indexOf("(");
        return i < 0
            ? { label: sig, detail: sig, doc }
            : { label: sig.slice(0, i), detail: sig, doc };
    });
}

function names(list: string[], detail: string): ApiEntry[] {
    return list.map((name) => ({ label: name, detail, doc: detail }));
}

const K = "关键字";

export const KEYWORDS: ApiEntry[] = names([
    "var", "let", "const", "function", "return", "alias", "extern",
    "if", "else", "switch", "case", "default", "for", "while",
    "break", "continue", "in", "class", "extends", "interface",
    "this", "super", "new", "public", "private", "protected", "static",
    "override", "weak", "struct", "enum", "async", "inline", "await",
    "run", "try", "catch", "finally", "throw", "defer", "using",
    "import", "export", "is", "as", "unsafe", "where", "test",
    "true", "false", "nil", "void"
], K).concat(names(["implements"], "软关键字（类声明）"));

export const TYPES: ApiEntry[] = names([
    "void", "int", "uint", "bool", "float", "string", "any", "nil",
    "int8", "int16", "int32", "int64", "isize",
    "uint8", "uint16", "uint32", "uint64", "size_t",
    "float32", "float64", "double", "bytes", "Object",
    "Vector", "Array", "List", "Set", "Map", "Buffer", "Bytes", "Event", "Error", "Task", "Ptr", "byte"
], "类型");

export const GLOBALS: ApiEntry[] = sigs([
    ["print(...): void", "打印任意值到标准输出"],
    ["assert(cond: bool, msg?: string): void", "断言失败时输出错误并退出"],
    ["panic(msg: string): void", "打印 panic 信息并退出"]
]);

export const TYPE_METHODS: Record<string, ApiEntry[]> = {
    string: sigs([
        ["length(): int", "字符串字节长度"],
        ["isEmpty(): bool", "是否为空串"],
        ["trim(): string", "去掉首尾空白"],
        ["toUpperCase(): string", "转大写"],
        ["toLowerCase(): string", "转小写"],
        ["toString(): string", "转为字符串"],
        ["contains(sub: string): bool", "是否包含子串"],
        ["startsWith(pre: string): bool", "是否以前缀开头"],
        ["endsWith(suf: string): bool", "是否以后缀结尾"],
        ["indexOf(sub: string): int", "子串首次出现位置"],
        ["charCodeAt(i: int): int", "第 i 字节的字符码"],
        ["charAt(i: int): string", "第 i 字节对应的字符"],
        ["substring(start: int, len: int): string", "截取子串"],
        ["replace(from: string, to: string): string", "替换子串"],
        ["split(sep: string): Vector<string>", "按分隔符切分"],
        ["toInt(): int", "解析为整数"],
        ["toFloat(): float", "解析为浮点数"]
    ]),
    Vector: sigs([
        ["length(): int", "元素个数"],
        ["isEmpty(): bool", "是否为空"],
        ["reserve(need: int): void", "预留容量"],
        ["add(v: T): void", "追加元素"],
        ["get(i: int): T", "取第 i 个元素"],
        ["set(i: int, v: T): void", "设置第 i 个元素"],
        ["insert(i: int, v: T): void", "在指定位置插入"],
        ["remove(i: int): void", "删除指定位置元素"],
        ["removeValue(v: T): bool", "删除首个等值元素"],
        ["clear(): void", "清空"],
        ["indexOf(v: T): int", "查找元素位置"],
        ["contains(v: T): bool", "是否包含元素"],
        ["reverse(): void", "原地反转"],
        ["last(): T", "最后一个元素"],
        ["pop(): T", "弹出尾部元素"],
        ["copy(): Vector<T>", "复制数组"],
        ["from(src: Vector<any>): Vector<T>", "从任意数组构造"]
    ]),
    Map: sigs([
        ["size(): int", "键值对数"],
        ["isEmpty(): bool", "是否为空"],
        ["get(k: K): V", "取键对应值"],
        ["set(k: K, v: V): void", "设置键值"],
        ["has(k: K): bool", "是否包含键"],
        ["delete(k: K): void", "删除键"],
        ["clear(): void", "清空"],
        ["keys(): Vector<K>", "所有键"],
        ["values(): Vector<V>", "所有值"]
    ]),
    List: sigs([
        ["length(): int", "元素个数"],
        ["reserve(need: int): void", "预留容量"],
        ["add(v: T): void", "追加元素"],
        ["get(i: int): T", "取第 i 个元素"],
        ["set(i: int, v: T): void", "设置第 i 个元素"],
        ["insert(i: int, v: T): void", "插入元素"],
        ["remove(i: int): void", "删除元素"],
        ["clear(): void", "清空"],
        ["indexOf(v: T): int", "查找位置"],
        ["contains(v: T): bool", "是否包含"],
        ["from(src: Vector<any>): List<T>", "从数组构造"]
    ]),
    Set: sigs([
        ["size(): int", "元素个数"],
        ["isEmpty(): bool", "是否为空"],
        ["add(v: T): void", "添加元素"],
        ["remove(v: T): void", "删除元素"],
        ["has(v: T): bool", "是否包含"],
        ["clear(): void", "清空"],
        ["values(): Vector<T>", "所有元素"],
        ["from(src: Vector<any>): Set<T>", "从数组构造"]
    ]),
    Buffer: sigs([
        ["length(): int", "字节长度"],
        ["isEmpty(): bool", "是否为空"],
        ["reserve(need: int): void", "预留容量"],
        ["writeUint8(v: int): void", "写 8 位无符号整数"],
        ["writeUint16(v: int): void", "写 16 位无符号整数"],
        ["writeUint32(v: int): void", "写 32 位无符号整数"],
        ["writeUint64(v: int): void", "写 64 位无符号整数"],
        ["getUint8(off: int): int", "读 8 位无符号整数"],
        ["getUint16(off: int): int", "读 16 位无符号整数"],
        ["getUint32(off: int): int", "读 32 位无符号整数"],
        ["getUint64(off: int): int", "读 64 位无符号整数"],
        ["setUint8(off: int, v: int): void", "设置 8 位无符号整数"],
        ["setUint16(off: int, v: int): void", "设置 16 位无符号整数"],
        ["setUint32(off: int, v: int): void", "设置 32 位无符号整数"],
        ["setUint64(off: int, v: int): void", "设置 64 位无符号整数"],
        ["clear(): void", "清空"],
        ["resize(n: int): void", "调整长度"],
        ["appendBytes(src: Buffer, off: int, cnt: int): void", "追加字节"],
        ["writeBytes(p: int, cnt: int): void", "写入原始内存"],
        ["writeString(s: string): void", "写入字符串"],
        ["textAt(off: int, cnt: int): string", "读取指定区间文本"],
        ["text(): string", "转为文本"]
    ]),
    Array: sigs([
        ["length: int", "长度（字段）"],
        ["cap: int", "容量（字段）"],
        ["push(v: T): void", "尾部追加"],
        ["unshift(v: T): void", "头部插入"],
        ["pop(): T", "尾部弹出"],
        ["foreach(f: function(int): void): void", "遍历"],
        ["map(f: function(int): int): Array<T>", "映射"],
        ["filter(f: function(int): bool): Array<T>", "过滤"],
        ["reduce(init: int, f: function(int, int): int): int", "归约"],
        ["slice(begin: int, cnt: int): Array<T>", "切片"],
        ["join(sep: string): string", "按文本拼接"],
        ["resize(n: int): void", "调整长度"],
        ["writeUint8(v: int): void", "追加一个字节"]
    ]),
    Bytes: sigs([
        ["init(n: int)", "创建定长字节块"],
        ["length(): int", "字节长度"],
        ["get(i: int): int", "取字节"],
        ["set(i: int, v: int): void", "设置字节"],
        ["fromString(s: string): Bytes", "从字符串构造"]
    ]),
    Event: sigs([
        ["set(): void", "置位"],
        ["reset(): void", "复位"],
        ["isSet(): bool", "是否已置位"],
        ["wait(): void", "阻塞等待置位"],
        ["waitTimeout(ms: int): bool", "带超时等待"]
    ]),
    Error: sigs([
        ["message(): string", "错误消息"],
        ["capture(): void", "采集调用栈"],
        ["stack(): string", "调用栈文本"],
        ["of(text: string): Error", "创建错误"]
    ]),
    Task: sigs([
        ["start(): void", "启动任务"],
        ["cancel(): void", "取消任务"],
        ["wait(): void", "等待任务结束"],
        ["isDone(): bool", "是否结束"],
        ["status(): string", "任务状态"]
    ])
};

// 编译器内建命名空间（无需 import）
export const MODULES: Record<string, ApiEntry[]> = {
    Math: sigs([
        ["abs(x: int): int", "绝对值"],
        ["min(a: int, b: int): int", "较小值"],
        ["max(a: int, b: int): int", "较大值"],
        ["floor(x: float): float", "向下取整"],
        ["ceil(x: float): float", "向上取整"],
        ["round(x: float): float", "四舍五入"],
        ["sqrt(x: float): float", "平方根"],
        ["pow(x: float, y: float): float", "幂"],
        ["log(x: float): float", "自然对数"],
        ["log10(x: float): float", "常用对数"],
        ["exp(x: float): float", "e 的 x 次方"],
        ["sin(x: float): float", "正弦"],
        ["cos(x: float): float", "余弦"],
        ["tan(x: float): float", "正切"],
        ["clamp(x: float, lo: float, hi: float): float", "限制区间"],
        ["random(): float", "随机数"],
        ["f64Bits(x: float): int", "浮点位模式"]
    ]),
    Number: sigs([
        ["parseInt(s: string): int", "解析整数"],
        ["parseFloat(s: string): float", "解析浮点数"],
        ["toString(v: int): string", "整数转字符串"],
        ["isNaN(x: float): bool", "是否 NaN"],
        ["toInt(x: float): int", "转整数"],
        ["toFloat(v: int): float", "转浮点数"]
    ]),
    Date: sigs([
        ["now(): int", "当前时间戳"],
        ["timestamp(): int", "当前时间戳"],
        ["format(ts: int, fmt: string): string", "格式化时间"]
    ]),
    Timer: sigs([
        ["sleep(ms: int): int", "休眠指定毫秒"]
    ]),
    os: sigs([
        ["argc(): int", "命令行参数个数"],
        ["argv(i: int): string", "第 i 个命令行参数"],
        ["getenv(name: string): string", "读取环境变量"],
        ["setenv(name: string, value: string): bool", "设置环境变量"],
        ["getcwd(): string", "当前工作目录"],
        ["getpid(): int", "进程 ID"],
        ["exit(code: int): void", "退出进程"],
        ["exec(cmd: string): int", "执行命令"],
        ["mkdir(path: string): bool", "创建目录"],
        ["platform(): string", "平台名称"],
        ["arch(): string", "架构名称"],
        ["tempDir(): string", "临时目录"],
        ["homeDir(): string", "用户主目录"],
        ["args(): Vector<string>", "全部命令行参数"],
        ["summary(): string", "系统摘要"]
    ]),
    File: sigs([
        ["exists(path: string): bool", "文件是否存在"],
        ["readAll(path: string): string", "读取全部文本"],
        ["readBytes(path: string): Buffer", "读取全部字节"],
        ["writeText(path: string, text: string): void", "写入文本"],
        ["appendText(path: string, text: string): void", "追加文本"],
        ["writeBytes(path: string, buf: Buffer): void", "写入字节"],
        ["appendBytes(path: string, buf: Buffer): void", "追加字节"],
        ["remove(path: string): bool", "删除文件"],
        ["listDir(path: string): string", "列出目录"],
        ["size(path: string): int", "文件长度"],
        ["open(path: string, mode: string): int", "打开文件"],
        ["read(h: int, buf: byte[], n: int): int", "读取文件"],
        ["write(h: int, buf: Buffer, n: int): int", "写入文件"],
        ["seek(h: int, off: int, whence: int): int", "移动读写位置"],
        ["close(h: int): void", "关闭文件"],
        ["flush(h: int): void", "刷新缓冲"]
    ]),
    Memory: sigs([
        ["load(p: int, off: int): int", "读取 64 位整数"],
        ["load8(p: int, off: int): int", "读取 8 位整数"],
        ["store(p: int, off: int, v: int): void", "写入 64 位整数"],
        ["store8(p: int, off: int, v: int): void", "写入 8 位整数"],
        ["ptr(v: int): int", "取地址"],
        ["frame(): int", "当前栈帧地址"]
    ]),
    Sys: sigs([
        ["call(n: int, a1: int, a2: int, a3: int, a4: int, a5: int, a6: int): int", "系统调用（仅 Linux）"]
    ]),
    core: sigs([
        ["arr_sum(a: Vector<int>): int", "整数数组求和"],
        ["arr_max(a: Vector<int>): int", "整数数组最大值"],
        ["arr_min(a: Vector<int>): int", "整数数组最小值"],
        ["arr_average(a: Vector<int>): float", "整数数组平均值"],
        ["arr_joinInts(a: Vector<int>, sep: string): string", "整数数组拼接"],
        ["arr_sortedInts(a: Vector<int>): Vector<int>", "整数数组排序"],
        ["arr_reversedInts(a: Vector<int>): Vector<int>", "整数数组反转"],
        ["arr_uniqueInts(a: Vector<int>): Vector<int>", "整数数组去重"],
        ["arr_containsStr(a: Vector<string>, s: string): bool", "字符串数组包含判断"],
        ["arr_indexOfStr(a: Vector<string>, s: string): int", "字符串数组查找"],
        ["arr_mapInt(a: Vector<int>, f: function): Vector<int>", "映射整数数组"],
        ["arr_filterInt(a: Vector<int>, f: function): Vector<int>", "过滤整数数组"],
        ["arr_reduceInt(a: Vector<int>, init: int, f: function): int", "归约整数数组"],
        ["str_repeat(s: string, n: int): string", "重复字符串"],
        ["padLeft(s: string, n: int, c: string): string", "左侧补齐"],
        ["padRight(s: string, n: int, c: string): string", "右侧补齐"],
        ["isDigit(s: string): bool", "是否全为数字"],
        ["isAlpha(s: string): bool", "是否全为字母"],
        ["trimLeft(s: string): string", "去掉左侧空白"],
        ["trimRight(s: string): string", "去掉右侧空白"],
        ["splitTo(s: string, sep: string): Vector<string>", "切分字符串"],
        ["join(a: Vector<string>, sep: string): string", "拼接字符串数组"],
        ["reverse(s: string): string", "反转字符串"],
        ["hex(v: int): string", "转十六进制"],
        ["hexToInt(s: string): int", "十六进制转整数"],
        ["toInt(s: string): int", "字符串转整数"],
        ["toFloat(s: string): float", "字符串转浮点数"]
    ]),
    math: sigs([
        ["isEven(n: int): bool", "是否偶数"],
        ["isOdd(n: int): bool", "是否奇数"],
        ["absInt(n: int): int", "整数绝对值"],
        ["gcd(a: int, b: int): int", "最大公约数"],
        ["lcm(a: int, b: int): int", "最小公倍数"],
        ["ipow(a: int, n: int): int", "整数幂"],
        ["clampInt(x: int, lo: int, hi: int): int", "限制整数区间"],
        ["isPrime(n: int): bool", "是否素数"],
        ["factorial(n: int): int", "阶乘"],
        ["fib(n: int): int", "斐波那契数"],
        ["sqrtInt(n: int): int", "整数平方根"],
        ["digitSum(n: int): int", "各位数字之和"],
        ["reverseInt(n: int): int", "反转整数"]
    ]),
    fs: sigs([
        ["path_join(a: string, b: string): string", "拼接路径"],
        ["path_dir(p: string): string", "所在目录"],
        ["path_base(p: string): string", "文件名"],
        ["path_ext(p: string): string", "扩展名"],
        ["path_stem(p: string): string", "不含扩展名的文件名"],
        ["path_parent(p: string): string", "父目录"],
        ["path_isRooted(p: string): bool", "是否绝对路径"],
        ["readTextSync(p: string): string", "同步读取文本"],
        ["writeTextSync(p: string, text: string): void", "同步写入文本"],
        ["readLinesSync(p: string): Vector<string>", "同步读取所有行"],
        ["writeLinesSync(p: string, lines: Vector<string>): void", "同步写入所有行"],
        ["copySync(src: string, dst: string): void", "同步复制文件"],
        ["sizeSync(p: string): int", "文件长度"],
        ["exists(p: string): bool", "文件是否存在"],
        ["readText(p: string): Task<string>", "异步读取文本"],
        ["writeText(p: string, text: string): Task<int>", "异步写入文本"]
    ]),
    encoding: sigs([
        ["json_escape(s: string): string", "JSON 转义"],
        ["json_quote(s: string): string", "JSON 字符串字面量"],
        ["json_object(pairs: Vector<string>): string", "构造 JSON 对象"],
        ["json_get(text: string, key: string): string", "读取 JSON 字段"],
        ["json_has(text: string, key: string): bool", "JSON 是否含字段"],
        ["json_keys(text: string): Vector<string>", "JSON 所有键"],
        ["base64_encode(text: string): string", "Base64 编码"],
        ["base64_decode(text: string): string", "Base64 解码"],
        ["hex_encode(text: string): string", "十六进制编码"],
        ["hex_decode(text: string): string", "十六进制解码"],
        ["yaml_get(text: string, key: string): string", "读取 YAML 字段"],
        ["encoder(name: string): Encoder", "取编码器"],
        ["decoder(name: string): Decoder", "取解码器"]
    ]),
    log: sigs([
        ["log_debug(msg: string): void", "调试日志"],
        ["log_info(msg: string): void", "信息日志"],
        ["log_warn(msg: string): void", "警告日志"],
        ["log_error(msg: string): void", "错误日志"],
        ["log_setLevel(level: int): void", "设置日志级别"],
        ["log_default(): Logger", "默认日志器"]
    ]),
    net: sigs([
        ["net_startup(): void", "初始化网络"],
        ["connect(host: string, port: int): int", "建立 TCP 连接"],
        ["listen(port: int, backlog: int): int", "监听端口"],
        ["accept(s: int): int", "接受连接"],
        ["send(s: int, text: string): int", "发送文本"],
        ["recv(s: int, maxBytes: int): string", "接收文本"],
        ["close(s: int): void", "关闭套接字"],
        ["tcp_listen(port: int, backlog: int): TcpListener", "创建 TCP 监听器"],
        ["tcp_connect(host: string, port: int): Task<NetStream>", "异步连接"],
        ["http_get(url: string): Task<HttpResponse>", "异步 HTTP GET"],
        ["http_getSync(url: string): HttpResponse", "同步 HTTP GET"],
        ["http_post(url: string, body: string): Task<HttpResponse>", "异步 HTTP POST"],
        ["http_urlEncode(s: string): string", "URL 编码"],
        ["http_urlDecode(s: string): string", "URL 解码"]
    ]),
    stream: sigs([
        ["stream_readAll(s: Stream): string", "读取全部内容"],
        ["readText(s: Stream): string", "读取文本"],
        ["writeText(s: Stream, text: string): int", "写入文本"],
        ["copy(src: Stream, dst: Stream): int", "复制流"],
        ["readLine(s: Stream): string", "读取一行"],
        ["lines(s: Stream): Vector<string>", "读取所有行"]
    ]),
    sync: sigs([
        ["sync_mutex_new(): int", "创建互斥锁"],
        ["mutex_lock(m: int): void", "加锁"],
        ["mutex_unlock(m: int): void", "解锁"],
        ["sem_new(initial: int, max: int): int", "创建信号量"],
        ["sem_wait(s: int): void", "等待信号量"],
        ["sem_post(s: int, n: int): void", "释放信号量"],
        ["event_new(manual: bool, initial: bool): int", "创建事件"],
        ["event_set(e: int): void", "置位事件"],
        ["event_wait(e: int, ms: int): int", "等待事件"]
    ]),
    thread: sigs([
        ["thread_start(body: function): int", "启动线程"],
        ["thread_join(h: int): void", "等待线程"],
        ["thread_sleep(ms: int): void", "线程休眠"],
        ["thread_current_id(): int", "当前线程 ID"],
        ["thread_exit(code: int): void", "退出线程"]
    ]),
    time: sigs([
        ["time_nowMs(): int", "当前毫秒时间戳"],
        ["elapsedMs(start: int): int", "经过的毫秒数"],
        ["formatNow(): string", "格式化当前时间"],
        ["sleepMs(ms: int): void", "休眠"],
        ["durationText(ms: int): string", "时长文本"],
        ["isLeapYear(y: int): bool", "是否闰年"],
        ["daysInMonth(y: int, m: int): int", "当月天数"]
    ]),
    testing: sigs([
        ["test_joinInts(a: Vector<int>, sep: string): string", "拼接整数数组用于测试"]
    ])
};

export const MODULE_NAMES: string[] = Object.keys(MODULES);
export const TYPE_NAMES: string[] = Object.keys(TYPE_METHODS);

export interface ApiLookup {
    entry: ApiEntry;
    owner: string;
}

// 按名字查找 API：优先全局/命名空间，其次各类型方法
export function lookupApi(name: string, receiver?: string): ApiLookup | undefined {
    if (receiver) {
        const table = TYPE_METHODS[receiver] ?? MODULES[receiver];
        if (table) {
            const entry = table.find((e) => e.label === name);
            if (entry) {
                return { entry, owner: receiver };
            }
        }
        return undefined;
    }
    for (const entry of GLOBALS) {
        if (entry.label === name) {
            return { entry, owner: "全局" };
        }
    }
    for (const owner of MODULE_NAMES) {
        const entry = MODULES[owner].find((e) => e.label === name);
        if (entry) {
            return { entry, owner };
        }
    }
    for (const owner of TYPE_NAMES) {
        const entry = TYPE_METHODS[owner].find((e) => e.label === name);
        if (entry) {
            return { entry, owner };
        }
    }
    return undefined;
}

export function lookupKeyword(name: string): ApiEntry | undefined {
    return KEYWORDS.find((e) => e.label === name);
}

export function lookupType(name: string): ApiEntry | undefined {
    return TYPES.find((e) => e.label === name);
}
