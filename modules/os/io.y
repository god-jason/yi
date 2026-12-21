// ============================================================================
// YI 标准库 —— os/io：标准输出 / 标准错误
//
// 平台层只提供字节写 `write(fd, buf, n)`（-11 = stdout，-12 = stderr，
// 见 plat_<os>.y）；这里把 YI 字符串按"数据指针 + 字节长度"写出去。
// 运行时与标准库统一用这两个入口，不再各自拼 fd 与裸指针。
// ============================================================================

export function write_stdout(s: string): void {
    if s == nil {
        return
    }
    write(-11, rt_mem_load(s, 48), rt_mem_load(s, 32))
}

export function write_stderr(s: string): void {
    if s == nil {
        return
    }
    write(-12, rt_mem_load(s, 48), rt_mem_load(s, 32))
}
