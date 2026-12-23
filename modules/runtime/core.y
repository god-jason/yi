// ============================================================================
// YI 运行时（YI 语言实现）—— 核心：启动、断言、任务上下文
//
// 设计说明：
//   正式编译器不再使用 bootstrap/ 里的 C 运行时。codegen 把内置类型/内置函数
//   的调用点映射为 _YI_F_rt_xxx 符号，由运行时目录的 YI 代码提供实现：
//     * 对象模型：24 字节对象头（type/rc/flags）+ 字段；接口表查找；
//     * 值装箱：yi_value = { tag, payload } 共 16 字节；
//     * 内存分配与 memcpy/memset 等原语：mem.y；目标常量：const.y；
//     * 字符串 → string.y，原生数组 → array.y，打印 → print.y，ARC → gc.y，
//       装箱值 → any.y，类型常量与对象模型 → type.y；
//     * 标准输出/标准错误 → os 包的 write_stdout / write_stderr（os/io.y）；
//     * 与系统交互只通过平台层（alloc/write/exit…，见 modules/os/plat_<os>.y）：
//       Windows 走 msvcrt/kernel32 导入，Linux 走 rt_sys_call 系统调用。
//
//   统一对象布局（用固定偏移访问，避免每类一套结构）：
//     24 kind  1=字符串 2=Vector 3=Map 4=Set 5=Buffer 7=File 8=Error 9=Event
//     32 len   40 cap   48 data（数据指针） 56 aux（句柄/描述符/标志） 64 aux2
// ============================================================================

import "os"

/* 模块级状态（顶层全局变量：编译器为每个 var 生成 8 字节 .data 槽） */
export var g_nilbox: int = 0
export var g_err_runtime: int = 0
export var g_err_range: int = 0
export var g_err_type: int = 0
export var g_err_assert: int = 0
export var g_err_io: int = 0
export var g_err_overflow: int = 0
export var g_rand_seeded: int = 0
/* 异常处理链：当前 handler 帧地址 / 最近抛出的值（try/catch/finally 用） */
export var g_exc_top: int = 0
export var g_exc_val: int = 0
/* 有待处理异常：throw 置 1，函数在每个调用点后检查它并立刻返回（栈展开），
 * 同一个函数内的 try 则直接跳到 catch 标签。catch 进入时清 0。 */
export var g_exc_pending: int = 0

/* 未捕获异常：打印并退出（main 的展开路径调用） */
export function rt_exc_uncaught(v: int): void {
    os.write_stderr("uncaught error")
    if v != 0 {
        /* Error 对象的 msg 字段在 +32（见 error.y 的布局注释） */
        var msg = *((Ptr<int>)((int)v + 32))
        if msg != 0 {
            os.write_stderr(": ")
            os.write_stderr(rt_mem_as_string(msg))
        }
    }
    os.write_stderr("\n")
    os.exit(3)
}

/* 内置错误类的类型描述符登记：入口桩把各错误类的描述符写进来
 * （顺序：RuntimeError/RangeError/TypeError/AssertionError/IOError/OverflowError） */
export function rt_set_error_descs(a: int, b: int, c: int, d: int, e: int, f: int): void {
    g_err_runtime = a
    g_err_range = b
    g_err_type = c
    g_err_assert = d
    g_err_io = e
    g_err_overflow = f
}

/* ---------------------------------------------------------------- 启动 */

/* 启动初始化：由 codegen 生成的入口桩调用一次。
 * 具体动作在平台层（Windows 切 UTF-8 控制台代码页，Linux 为空操作）。 */
export function rt_init(): void {
    os.plat_init()
    /* runtime 文件的全局初始化器不参与入口初始化（写成 `var x: int = 0x...` 不生效），
     * 所以带初值的运行时变量必须在这里显式赋值 —— 否则块标记会退化成 0，
     * rt_free / rt_is_obj 的校验形同虚设，会把内部指针当块起点二次释放。
     * 这两个标记在 mem.y。 */
    RT_BLOCK_MAGIC = 0x59494F424C4B
    RT_OBJ_MAGIC = 0x59494F424F424A
    /* 逐点回收始终开启（gc.y）：引用计数归零即销毁对象（归还 data 缓冲、
     * 容器元素与对象块），没有关闭开关。 */
}

/* ---------------------------------------------------------------- 断言 */

export function panic(msg: int): void {
    os.write_stderr("panic: ")
    if msg != 0 {
        os.write_stderr(rt_mem_as_string(msg))
    }
    os.write_stderr("\n")
    os.exit(2)
}

export function assert(cond: int, msg: int): void {
    if cond != 0 {
        return
    }
    os.write_stderr("assertion failed: ")
    if msg != 0 {
        os.write_stderr(rt_mem_as_string(msg))
    }
    os.write_stderr("\n")
    os.exit(1)
}
