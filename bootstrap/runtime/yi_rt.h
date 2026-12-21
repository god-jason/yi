/*
 * YI 运行时库（yirt）公共 ABI
 * 所有函数使用 C ABI（Win64），由编译器生成的代码直接调用。
 */
#ifndef YI_RT_H
#define YI_RT_H

#include <stdint.h>
#include <stddef.h>
#include <stdio.h>

/* ---------------------------------------------------------------- 值装箱 */
enum {
    YI_TAG_NIL = 0,
    YI_TAG_BOOL = 1,
    YI_TAG_INT = 2,
    YI_TAG_UINT = 3,
    YI_TAG_FLOAT = 4,
    YI_TAG_OBJ = 5,
};

typedef struct yi_value {
    int64_t tag;
    int64_t payload;
} yi_value;

/* ---------------------------------------------------------------- 对象头 */
enum { YI_FLAG_STATIC = 1, YI_FLAG_DISPOSED = 2 };

typedef struct yi_header {
    void *type;
    int64_t rc;
    int64_t flags;
} yi_header;

/* 类型描述符（布局必须与编译器生成的数据一致） */
typedef struct yi_type_iface {
    int64_t id;
    void **tab;
} yi_type_iface;

typedef struct yi_type {
    void **vtable;              /* 0  */
    void (*dtor)(void *self);   /* 8  */
    struct yi_type *parent;     /* 16 */
    int64_t size;               /* 24 */
    const char *name;           /* 32 */
    int64_t iface_count;        /* 40 */
    yi_type_iface *ifaces;      /* 48 */
    int64_t kind;               /* 56 */
} yi_type;

/* ---------------------------------------------------------------- 内存/ARC */
void *yi_alloc(int64_t size);
void yi_box_auto(yi_value *box, int64_t payload);
void *yi_new_object(void *type_desc);
void yi_retain(void *obj);
void yi_release(void *obj);
void yi_set_error_descs(void *runtime_err, void *range_err, void *type_err, void *assert_err,
                        void *io_err, void *overflow_err);

/* ---------------------------------------------------------------- 类型 */
int64_t yi_is_instance(void *obj, void *desc);
void *yi_as(void *obj, void *desc);
void **yi_itab(void *obj, int64_t iface_id);

/* ---------------------------------------------------------------- 字符串 */
void *yi_string_new(const char *s);
void *yi_string_new_static(const char *s);
void *yi_string_from_i64(int64_t v);
void *yi_string_from_u64(uint64_t v);
void *yi_string_from_f64(double v);
void *yi_string_from_bool(int64_t v);
void *yi_string_concat(void *a, void *b);
void *yi_to_string(yi_value *v);
int64_t yi_string_len(void *s);
int64_t yi_string_char_code_at(void *s, int64_t idx);
int64_t yi_string_is_empty(void *s);
int64_t yi_string_eq(void *a, void *b);
int64_t yi_string_cmp(void *a, void *b);
int64_t yi_string_contains(void *s, void *sub);
int64_t yi_string_starts_with(void *s, void *pre);
int64_t yi_string_ends_with(void *s, void *suf);
int64_t yi_string_index_of(void *s, void *sub);
void *yi_string_substring(void *s, int64_t start, int64_t len);
void *yi_string_replace(void *s, void *from, void *to);
void *yi_string_split(void *s, void *sep);
void *yi_string_trim(void *s);
void *yi_string_upper(void *s);
void *yi_string_lower(void *s);
void *yi_string_at(void *s, int64_t idx);
void *yi_string_self(void *s);
int64_t yi_string_to_int(void *s);
double yi_string_to_float(void *s);
const char *yi_str_cstr(void *s);

/* ---------------------------------------------------------------- 集合 */
void *yi_array_new(void);
void *yi_array_from(yi_value *v);
void yi_array_add(void *arr, yi_value *v);
void *yi_array_get_box(void *arr, int64_t i);
void yi_array_set(void *arr, int64_t i, yi_value *v);
void yi_array_insert(void *arr, int64_t i, yi_value *v);
void yi_array_remove(void *arr, int64_t i);
void yi_array_clear(void *arr);
int64_t yi_array_len(void *arr);
int64_t yi_array_contains(void *arr, yi_value *v);
int64_t yi_array_index_of(void *arr, yi_value *v);
void *yi_array_first(void *arr);
void *yi_array_last(void *arr);

void *yi_map_new(void);
void *yi_map_get_box(void *m, yi_value *k);
void yi_map_set(void *m, yi_value *k, yi_value *v);
int64_t yi_map_has(void *m, yi_value *k);
void yi_map_delete(void *m, yi_value *k);
void yi_map_clear(void *m);
int64_t yi_map_len(void *m);
void *yi_map_keys(void *m);
void *yi_map_values(void *m);

void *yi_set_new(void);
void *yi_set_from(yi_value *v);
void yi_set_add(void *s, yi_value *v);
void yi_set_remove(void *s, yi_value *v);
int64_t yi_set_has(void *s, yi_value *v);
void yi_set_clear(void *s);
int64_t yi_set_len(void *s);
void *yi_set_values(void *s);

void *yi_buffer_new(void);
void yi_buffer_write_u8(void *b, int64_t v);
void yi_buffer_write_u16(void *b, int64_t v);
void yi_buffer_write_u32(void *b, int64_t v);
void yi_buffer_write_u16le(void *b, int64_t v);
void yi_buffer_write_u32le(void *b, int64_t v);
int64_t yi_buffer_read_u8(void *b);
int64_t yi_buffer_read_u16(void *b);
int64_t yi_buffer_read_u32(void *b);
int64_t yi_buffer_get_u8(void *b, int64_t off);
void yi_buffer_set_u8(void *b, int64_t off, int64_t v);
int64_t yi_buffer_get_u16(void *b, int64_t off);
void yi_buffer_set_u16(void *b, int64_t off, int64_t v);
int64_t yi_buffer_get_u32(void *b, int64_t off);
void yi_buffer_set_u32(void *b, int64_t off, int64_t v);
void yi_buffer_clear(void *b);
void yi_buffer_resize(void *b, int64_t n);
int64_t yi_buffer_len(void *b);

/* ---------------------------------------------------------------- 文件 */
void *yi_file_open(void *path);
void *yi_file_read_all(void *f);
void yi_file_write_all(void *f, void *s);
void yi_file_close(void *f);
int64_t yi_file_exists(void *path);
void *yi_file_read_all_path(void *path);
void yi_file_write_all_path(void *path);

/* ---------------------------------------------------------------- 输出 */
void yi_print_value(yi_value *v);
void yi_print_nl(void);
void yi_print_str(void *s);
/* 测试运行器（--test 时由测试入口调用） */
void yi_test_begin(int64_t total);
void yi_test_step(void);
void yi_test_end(void);
void yi_assert(int64_t cond, void *msg);
void yi_panic(void *msg);
void yi_panic_cstr(const char *msg);

/* ---------------------------------------------------------------- 异常 */
typedef struct yi_try_frame {
    void *prev;
    void *rsp;
    void *rbp;
    void *rip;
} yi_try_frame;

void yi_try_push(yi_try_frame *fr);
void yi_try_pop(void);
void yi_throw(void *err);
void *yi_current_error(void);
void yi_rethrow(void);
void yi_throw_overflow(void);
void yi_throw_div0(void);
void yi_throw_null(void);
void yi_throw_bounds(void);
void yi_throw_cast(void);
void *yi_error_new(void *desc, void *msg);
void *yi_error_message(void *err);

int64_t yi_cleanup_mark(void);
void yi_cleanup_push(void (*fn)(void *), void *env);
void yi_cleanup_run(int64_t to);

/* ---------------------------------------------------------------- 数学/系统 */
int64_t yi_math_abs(int64_t v);
int64_t yi_math_min(int64_t a, int64_t b);
int64_t yi_math_max(int64_t a, int64_t b);
double yi_math_floor(double v);
double yi_math_ceil(double v);
double yi_math_round(double v);
double yi_math_sqrt(double v);
double yi_math_pow(double a, double b);
double yi_math_sin(double v);
double yi_math_cos(double v);
double yi_math_tan(double v);
double yi_math_log(double v);
double yi_math_log10(double v);
double yi_math_exp(double v);
double yi_math_random(void);
double yi_math_clamp(double v, double lo, double hi);

int64_t yi_number_parse_int(void *s);
double yi_number_parse_float(void *s);
int64_t yi_number_is_nan(double v);
void *yi_number_to_string(int64_t v);
int64_t yi_number_to_int(yi_value *v);
double yi_number_to_float(yi_value *v);

int64_t yi_time_now(void);
void *yi_time_format(int64_t ts, void *fmt);
int64_t yi_timer_sleep(int64_t ms);

void *yi_os_getcwd(void);
void *yi_os_getenv(void *name);
int64_t yi_os_getpid(void);
void yi_os_exit(int64_t code);
int64_t yi_os_run(void *cmd);
int64_t yi_os_setenv(void *name, void *value);
int64_t yi_os_mkdir(void *path);

/* 进程参数：由 main 包装器在启动时注入 */
void yi_rt_set_args(int64_t argc, char **argv);
void *yi_rt_args(void);
int64_t yi_os_argc(void);
void *yi_os_argv(int64_t i);

/* 文本文件便捷接口 */
void yi_file_write_text(void *path, void *text);
void yi_file_append_text(void *path, void *text);
int64_t yi_file_remove(void *path);
int64_t yi_file_size(void *path);
void *yi_file_list(void *path);          /* 目录项，'\n' 分隔 */

/* 二进制文件接口（编译器自研汇编器/链接器使用） */
void *yi_file_read_bytes(void *path);
void yi_file_write_bytes(void *path, void *buf);
void yi_file_append_bytes(void *path, void *buf);

/* Buffer 的 64 位与块操作 */
void yi_buffer_write_u64(void *b, int64_t v);
void yi_buffer_write_u64le(void *b, int64_t v);
int64_t yi_buffer_get_u64(void *b, int64_t off);
void yi_buffer_set_u64(void *b, int64_t off, int64_t v);
void yi_buffer_append_bytes(void *dst, void *src, int64_t srcOff, int64_t len);
void yi_buffer_set_bytes(void *dst, int64_t dstOff, void *src, int64_t srcOff, int64_t len);
void *yi_buffer_text_at(void *b, int64_t off, int64_t len);
int64_t yi_f64_bits(double v);

/* 供生成代码调用的辅助 */
void *yi_jump_ctx(void *ctx);   /* runtime/yi_jump.c 实现，不返回 */

#endif /* YI_RT_H */
