/*
 * YI 运行时库实现（初代 C 版本）
 */
#include "yi_rt.h"

#include <math.h>
#include <setjmp.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <windows.h>
#include <direct.h>
#include <fcntl.h>
#include <io.h>
#else
#include <unistd.h>
#include <sys/stat.h>
#endif

/* ---------------------------------------------------------------- 平台兼容
 * 自研链接器（compiler/pe.y）只向 msvcrt.dll / kernel32.dll 解析导入符号，
 * 因此运行时避开 MinGW 的 ANSI stdio 包装（__mingw_vfprintf）、
 * __acrt_iob_func 与 strtoll，直接使用 msvcrt 的真实导出：
 * __iob_func 取标准流、fprintf/sprintf 格式化、atof 解析浮点，整数转换自实现。
 */
#undef fprintf
#undef sprintf
#undef printf

/* MinGW 头文件把 sprintf/fprintf 实现为 __mingw_* 包装的静态函数，
 * 这里按汇编符号直接绑定 msvcrt.dll 的导出，避免引入 __mingw_* 依赖。 */
int yi_ms_sprintf(char *buf, const char *fmt, ...) __asm__("sprintf");
int yi_ms_fprintf(FILE *f, const char *fmt, ...) __asm__("fprintf");

#ifdef _WIN32
FILE *__iob_func(void);
#define YI_STDOUT (__iob_func() + 1)
#define YI_STDERR (__iob_func() + 2)
#else
#define YI_STDOUT stdout
#define YI_STDERR stderr
#endif

/* 十进制整数格式化（不依赖 printf 的 %lld 支持） */
static void yi_fmt_u64(char *buf, uint64_t v) {
    char tmp[24];
    int n = 0;
    int i = 0;
    if (v == 0) {
        buf[0] = '0';
        buf[1] = '\0';
        return;
    }
    while (v) {
        tmp[n++] = (char)('0' + (int)(v % 10));
        v /= 10;
    }
    while (n > 0) buf[i++] = tmp[--n];
    buf[i] = '\0';
}

static void yi_fmt_i64(char *buf, int64_t v) {
    if (v < 0) {
        buf[0] = '-';
        yi_fmt_u64(buf + 1, (uint64_t)(-(v + 1)) + 1);
    } else {
        yi_fmt_u64(buf, (uint64_t)v);
    }
}

/* 十进制解析（替代 strtoll，msvcrt 无该导出） */
static int64_t yi_parse_i64(const char *s) {
    int neg = 0;
    int64_t r = 0;
    if (!s) return 0;
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    if (*s == '-') {
        neg = 1;
        s++;
    } else if (*s == '+') {
        s++;
    }
    while (*s >= '0' && *s <= '9') {
        r = r * 10 + (int64_t)(*s - '0');
        s++;
    }
    return neg ? -r : r;
}

/* 运行时构造：统一输出为二进制模式，保证跨平台换行一致 */
__attribute__((constructor)) static void yi_rt_ctor(void) {
#ifdef _WIN32
    _setmode(_fileno(YI_STDOUT), _O_BINARY);
    _setmode(_fileno(YI_STDERR), _O_BINARY);
#endif
}

/* ================================================================ 对象头 */

typedef struct yi_string {
    yi_header h;
    int64_t len;
    char *data;
} yi_string;

typedef struct yi_array {
    yi_header h;
    int64_t len;
    int64_t cap;
    yi_value *items;
} yi_array;

typedef struct yi_entry {
    yi_value key;
    yi_value val;
    int64_t used;
} yi_entry;

typedef struct yi_map {
    yi_header h;
    int64_t len;
    int64_t cap;
    yi_entry *entries;
} yi_map;

typedef struct yi_buffer {
    yi_header h;
    int64_t len;
    int64_t cap;
    unsigned char *data;
} yi_buffer;

typedef struct yi_file {
    yi_header h;
    FILE *fp;
} yi_file;

/* 内建类型描述符 */
static void **yi_empty_vtable[1];
yi_type yi_string_type;
yi_type yi_array_type;
yi_type yi_map_type;
yi_type yi_set_type;
yi_type yi_buffer_type;
yi_type yi_file_type;
yi_type yi_error_type;

/* 内建对象的析构：对象块本身由 yi_release 统一 free，这里负责归还
 * 内部缓冲与元素引用。缺了这些析构，释放时只回收对象头，
 * data/items/entries 全部泄漏（stage-0 自举时内存成倍增长）。 */
static void string_dtor(void *obj);
static void array_dtor(void *obj);
static void map_dtor(void *obj);
static void buffer_dtor(void *obj);

static void init_types(void) {
    yi_string_type.vtable = yi_empty_vtable;
    yi_string_type.name = "string";
    yi_string_type.size = (int64_t)sizeof(yi_string);
    yi_string_type.kind = 1;
    yi_string_type.dtor = string_dtor;
    yi_array_type.vtable = yi_empty_vtable;
    yi_array_type.name = "Vector";
    yi_array_type.size = (int64_t)sizeof(yi_array);
    yi_array_type.kind = 1;
    yi_array_type.dtor = array_dtor;
    yi_map_type.vtable = yi_empty_vtable;
    yi_map_type.name = "Map";
    yi_map_type.size = (int64_t)sizeof(yi_map);
    yi_map_type.kind = 1;
    yi_map_type.dtor = map_dtor;
    yi_set_type = yi_map_type;
    yi_set_type.name = "Set";
    yi_buffer_type.vtable = yi_empty_vtable;
    yi_buffer_type.name = "Buffer";
    yi_buffer_type.size = (int64_t)sizeof(yi_buffer);
    yi_buffer_type.kind = 1;
    yi_buffer_type.dtor = buffer_dtor;
    yi_file_type.vtable = yi_empty_vtable;
    yi_file_type.name = "File";
    yi_file_type.size = (int64_t)sizeof(yi_file);
    yi_file_type.kind = 1;
    yi_error_type.vtable = yi_empty_vtable;
    yi_error_type.name = "Error";
    yi_error_type.size = 48;
    yi_error_type.kind = 1;
}

/* ================================================================ 内存 */

/* 堆地址范围（装箱时判断"值是否为对象指针"用）；0 表示尚未分配 */
static uintptr_t g_heap_lo = 0;
static uintptr_t g_heap_hi = 0;

void *yi_alloc(int64_t size) {
    if (size < 8) size = 8;
    void *p = calloc(1, (size_t)size);
    if (!p) {
        {
            char nb[24];
            yi_fmt_i64(nb, (int64_t)size);
            fputs("yi: out of memory (", YI_STDERR);
            fputs(nb, YI_STDERR);
            fputs(" bytes)\n", YI_STDERR);
        }
        exit(2);
    }
    /* 记录堆地址范围：装箱时用来判断"值是不是对象指针" */
    {
        uintptr_t a = (uintptr_t)p;
        if (a < g_heap_lo) g_heap_lo = a;
        if (a + (uintptr_t)size > g_heap_hi) g_heap_hi = a + (uintptr_t)size;
    }
    return p;
}

/* 装箱：静态类型未知（any）时按指针范围判断标签 */
void yi_box_auto(yi_value *box, int64_t payload) {
    uintptr_t a = (uintptr_t)payload;
    if (payload == 0) {
        box->tag = YI_TAG_NIL;
        box->payload = 0;
        return;
    }
    if (a >= (uintptr_t)g_heap_lo && a < (uintptr_t)g_heap_hi && (a & 7) == 0) {
        box->tag = YI_TAG_OBJ;
    } else {
        box->tag = YI_TAG_INT;
    }
    box->payload = payload;
}

void *yi_new_object(void *type_desc) {
    yi_type *t = (yi_type *)type_desc;
    int64_t size = t ? t->size : 32;
    yi_header *h = (yi_header *)yi_alloc(size);
    h->type = type_desc;
    h->rc = 1;
    h->flags = 0;
    return h;
}

void yi_retain(void *obj) {
    if (!obj) return;
    yi_header *h = (yi_header *)obj;
    if (h->rc < 0 || (h->flags & YI_FLAG_STATIC)) return;
    h->rc++;
}

void yi_release(void *obj) {
    if (!obj) return;
    yi_header *h = (yi_header *)obj;
    if (h->rc < 0 || (h->flags & YI_FLAG_STATIC)) return;
    h->rc--;
    if (h->rc > 0) return;
    yi_type *t = (yi_type *)h->type;
    if (t && t->dtor) t->dtor(obj);
    free(obj);
}

/* ================================================================ 类型 */

static void yi_init_once(void) {
    static int done = 0;
    if (!done) {
        done = 1;
        init_types();
    }
}

int64_t yi_is_instance(void *obj, void *desc) {
    if (!obj) return 0;
    yi_header *h = (yi_header *)obj;
    yi_type *t = (yi_type *)h->type;
    yi_type *want = (yi_type *)desc;
    if (!want) return 1;
    for (; t; t = t->parent) {
        if (t == want) return 1;
        if (t->name && want->name && strcmp(t->name, want->name) == 0) return 1;
    }
    return 0;
}

static void *g_type_err;
static void *g_range_err;
static void *g_io_err;

void yi_set_error_descs(void *runtime_err, void *range_err, void *type_err, void *assert_err,
                        void *io_err, void *overflow_err) {
    yi_init_once();
    g_type_err = type_err ? type_err : runtime_err;
    g_range_err = range_err ? range_err : runtime_err;
    g_io_err = io_err ? io_err : runtime_err;
    (void)assert_err;
    (void)overflow_err;
}

static void yi_throw_impl(void *err);

void *yi_as(void *obj, void *desc) {
    if (!obj) return NULL;
    if (!yi_is_instance(obj, desc)) {
        yi_throw_impl(yi_error_new(g_type_err, yi_string_new_static("type cast failed")));
    }
    return obj;
}

void **yi_itab(void *obj, int64_t iface_id) {
    if (!obj) return NULL;
    yi_header *h = (yi_header *)obj;
    yi_type *t = (yi_type *)h->type;
    for (; t; t = t->parent) {
        for (int64_t i = 0; i < t->iface_count; i++) {
            if (t->ifaces[i].id == iface_id) return t->ifaces[i].tab;
        }
    }
    return NULL;
}

/* ================================================================ 异常 */

static yi_try_frame *g_try_top;
static void *g_current_error;

static void *g_overflow_err;
static void *g_assert_err;

void yi_try_push(yi_try_frame *fr) {
    fr->prev = g_try_top;
    g_try_top = fr;
}

void yi_try_pop(void) {
    if (g_try_top) g_try_top = (yi_try_frame *)g_try_top->prev;
}

void *yi_error_new(void *desc, void *msg) {
    yi_init_once();
    if (!desc) desc = &yi_error_type;
    yi_header *h = (yi_header *)yi_new_object(desc);
    int64_t *fields = (int64_t *)((char *)h + 24);
    fields[0] = 0;              /* code */
    fields[1] = (int64_t)msg;   /* message */
    fields[2] = 0;              /* cause */
    return h;
}

void *yi_error_message(void *err) {
    if (!err) return NULL;
    int64_t *fields = (int64_t *)((char *)err + 24);
    return (void *)fields[1];
}

static void yi_throw_impl(void *err) {
    if (!err) err = yi_error_new(g_type_err, yi_string_new_static("nil error"));
    g_current_error = err;
    if (!g_try_top) {
        void *msg = yi_error_message(err);
        yi_header *h = (yi_header *)err;
        yi_type *t = (yi_type *)h->type;
        fflush(YI_STDOUT);
        yi_ms_fprintf(YI_STDERR, "uncaught error (%s): %s\n", t && t->name ? t->name : "Error",
                msg ? yi_str_cstr(msg) : "");
        exit(1);
    }
    yi_jump_ctx(g_try_top);
}

void yi_throw(void *err) { yi_throw_impl(err); }

void yi_rethrow(void) { yi_throw_impl(g_current_error); }

void *yi_current_error(void) { return g_current_error; }

void yi_throw_overflow(void) {
    yi_throw_impl(yi_error_new(g_overflow_err ? g_overflow_err : g_range_err,
                              yi_string_new_static("integer overflow")));
}
void yi_throw_div0(void) {
    yi_throw_impl(yi_error_new(g_range_err, yi_string_new_static("division by zero")));
}
void yi_throw_null(void) {
    yi_throw_impl(yi_error_new(g_type_err, yi_string_new_static("nil pointer dereference")));
}
void yi_throw_bounds(void) {
    yi_throw_impl(yi_error_new(g_range_err, yi_string_new_static("index out of bounds")));
}
void yi_throw_cast(void) {
    yi_throw_impl(yi_error_new(g_type_err, yi_string_new_static("invalid cast")));
}

/* ================================================================ 清理栈 */

typedef struct yi_cleanup {
    void (*fn)(void *);
    void *env;
} yi_cleanup;

static yi_cleanup *g_cleanups;
static int64_t g_cleanup_len;
static int64_t g_cleanup_cap;

int64_t yi_cleanup_mark(void) { return g_cleanup_len; }

void yi_cleanup_push(void (*fn)(void *), void *env) {
    if (g_cleanup_len == g_cleanup_cap) {
        g_cleanup_cap = g_cleanup_cap ? g_cleanup_cap * 2 : 32;
        g_cleanups = (yi_cleanup *)realloc(g_cleanups, sizeof(yi_cleanup) * (size_t)g_cleanup_cap);
    }
    g_cleanups[g_cleanup_len].fn = fn;
    g_cleanups[g_cleanup_len].env = env;
    g_cleanup_len++;
}

void yi_cleanup_run(int64_t to) {
    while (g_cleanup_len > to) {
        g_cleanup_len--;
        yi_cleanup c = g_cleanups[g_cleanup_len];
        if (c.fn) c.fn(c.env);
    }
}

/* ================================================================ 字符串 */

static yi_string *str_alloc(int64_t len, int64_t total) {
    yi_init_once();
    yi_string *s = (yi_string *)yi_alloc((int64_t)sizeof(yi_string));
    s->h.type = &yi_string_type;
    s->h.rc = 1;
    s->len = len;
    s->data = (char *)yi_alloc(total + 1);
    s->data[total] = '\0';
    return s;
}

void *yi_string_new(const char *c) {
    if (!c) c = "";
    size_t n = strlen(c);
    yi_string *s = str_alloc((int64_t)n, (int64_t)n);
    memcpy(s->data, c, n);
    return s;
}

void *yi_string_new_static(const char *c) {
    static yi_string *cache[64];
    static const char *keys[64];
    static int count = 0;
    yi_init_once();
    for (int i = 0; i < count; i++) {
        if (strcmp(keys[i], c ? c : "") == 0) return cache[i];
    }
    yi_string *s = str_alloc(c ? (int64_t)strlen(c) : 0, c ? (int64_t)strlen(c) : 0);
    if (c) memcpy(s->data, c, strlen(c));
    s->h.flags |= YI_FLAG_STATIC;
    s->h.rc = -1;
    if (count < 64) {
        keys[count] = c ? c : "";
        cache[count] = s;
        count++;
    }
    return s;
}

const char *yi_str_cstr(void *sv) {
    if (!sv) return "";
    yi_string *s = (yi_string *)sv;
    return s->data ? s->data : "";
}

void *yi_string_from_i64(int64_t v) {
    char buf[32];
    yi_fmt_i64(buf, v);
    return yi_string_new(buf);
}

void *yi_string_from_u64(uint64_t v) {
    char buf[32];
    yi_fmt_u64(buf, v);
    return yi_string_new(buf);
}

void *yi_string_from_f64(double v) {
    char buf[64];
    yi_ms_sprintf(buf, "%g", v);
    return yi_string_new(buf);
}

void *yi_string_from_bool(int64_t v) { return yi_string_new_static(v ? "true" : "false"); }

void *yi_string_concat(void *a, void *b) {
    if (!a) a = yi_string_new_static("");
    if (!b) b = yi_string_new_static("");
    yi_string *x = (yi_string *)a;
    yi_string *y = (yi_string *)b;
    yi_string *r = str_alloc(x->len + y->len, x->len + y->len);
    if (x->len) memcpy(r->data, x->data, (size_t)x->len);
    if (y->len) memcpy(r->data + x->len, y->data, (size_t)y->len);
    return r;
}

void *yi_to_string(yi_value *v) {
    if (!v) return yi_string_new_static("nil");
    switch (v->tag) {
        case YI_TAG_NIL: return yi_string_new_static("nil");
        case YI_TAG_BOOL: return yi_string_from_bool(v->payload);
        case YI_TAG_INT: return yi_string_from_i64(v->payload);
        case YI_TAG_UINT: return yi_string_from_u64((uint64_t)v->payload);
        case YI_TAG_FLOAT: {
            double d;
            memcpy(&d, &v->payload, sizeof(d));
            return yi_string_from_f64(d);
        }
        case YI_TAG_OBJ: {
            void *obj = (void *)v->payload;
            if (!obj) return yi_string_new_static("nil");
            yi_header *h = (yi_header *)obj;
            if (h->type == &yi_string_type) return obj;
            yi_type *t = (yi_type *)h->type;
            char buf[160];
            yi_ms_sprintf(buf, "<%s>", t && t->name ? t->name : "object");
            return yi_string_new(buf);
        }
        default: return yi_string_new_static("?");
    }
}

int64_t yi_string_len(void *s) { return s ? ((yi_string *)s)->len : 0; }
int64_t yi_string_is_empty(void *s) { return yi_string_len(s) == 0; }

int64_t yi_string_char_code_at(void *s, int64_t idx) {
    if (!s) return -1;
    yi_string *x = (yi_string *)s;
    if (idx < 0 || idx >= x->len) return -1;
    return (int64_t)(unsigned char)x->data[idx];
}

int64_t yi_string_eq(void *a, void *b) {
    if (a == b) return 1;
    if (!a || !b) return 0;
    yi_string *x = (yi_string *)a;
    yi_string *y = (yi_string *)b;
    if (x->len != y->len) return 0;
    return memcmp(x->data, y->data, (size_t)x->len) == 0;
}

int64_t yi_string_cmp(void *a, void *b) {
    if (!a) a = "";
    if (!b) b = "";
    return strcmp(yi_str_cstr(a), yi_str_cstr(b));
}

int64_t yi_string_contains(void *s, void *sub) {
    if (!s || !sub) return 0;
    return strstr(yi_str_cstr(s), yi_str_cstr(sub)) != NULL;
}

int64_t yi_string_starts_with(void *s, void *pre) {
    if (!s || !pre) return 0;
    const char *a = yi_str_cstr(s);
    const char *b = yi_str_cstr(pre);
    size_t nb = strlen(b);
    return strncmp(a, b, nb) == 0;
}

int64_t yi_string_ends_with(void *s, void *suf) {
    if (!s || !suf) return 0;
    const char *a = yi_str_cstr(s);
    const char *b = yi_str_cstr(suf);
    size_t la = strlen(a), lb = strlen(b);
    if (lb > la) return 0;
    return strcmp(a + la - lb, b) == 0;
}

int64_t yi_string_index_of(void *s, void *sub) {
    if (!s || !sub) return -1;
    const char *p = strstr(yi_str_cstr(s), yi_str_cstr(sub));
    if (!p) return -1;
    return (int64_t)(p - yi_str_cstr(s));
}

void *yi_string_substring(void *s, int64_t start, int64_t len) {
    if (!s) return yi_string_new_static("");
    yi_string *x = (yi_string *)s;
    if (start < 0) start = 0;
    if (start > x->len) start = x->len;
    if (len < 0 || start + len > x->len) len = x->len - start;
    yi_string *r = str_alloc(len, len);
    memcpy(r->data, x->data + start, (size_t)len);
    return r;
}

void *yi_string_at(void *s, int64_t idx) {
    if (!s) return yi_string_new_static("");
    yi_string *x = (yi_string *)s;
    if (idx < 0 || idx >= x->len) {
        yi_throw_bounds();
        return NULL;
    }
    return yi_string_substring(s, idx, 1);
}

void *yi_string_replace(void *s, void *from, void *to) {
    if (!s) return yi_string_new_static("");
    const char *src = yi_str_cstr(s);
    const char *pat = yi_str_cstr(from);
    const char *rep = yi_str_cstr(to);
    size_t pl = strlen(pat);
    if (pl == 0) return s;
    size_t cap = strlen(src) + 1;
    char *buf = (char *)yi_alloc((int64_t)cap);
    size_t used = 0;
    const char *p = src;
    while (*p) {
        if (strncmp(p, pat, pl) == 0) {
            size_t rl = strlen(rep);
            if (used + rl + 1 > cap) {
                cap = (used + rl + 1) * 2;
                buf = (char *)realloc(buf, cap);
            }
            memcpy(buf + used, rep, rl);
            used += rl;
            p += pl;
        } else {
            if (used + 2 > cap) {
                cap *= 2;
                buf = (char *)realloc(buf, cap);
            }
            buf[used++] = *p++;
        }
    }
    buf[used] = '\0';
    void *r = yi_string_new(buf);
    free(buf);
    return r;
}

void *yi_string_split(void *s, void *sep) {
    void *arr = yi_array_new();
    if (!s) return arr;
    const char *src = yi_str_cstr(s);
    const char *sp = yi_str_cstr(sep);
    size_t sl = strlen(sp);
    if (sl == 0) {
        yi_value v;
        v.tag = YI_TAG_OBJ;
        v.payload = (int64_t)yi_string_new(src);
        yi_array_add(arr, &v);
        return arr;
    }
    const char *p = src;
    for (;;) {
        const char *q = strstr(p, sp);
        size_t n = q ? (size_t)(q - p) : strlen(p);
        void *part = yi_string_substring((void *)s, (int64_t)(p - src), (int64_t)n);
        yi_value v;
        v.tag = YI_TAG_OBJ;
        v.payload = (int64_t)part;
        yi_array_add(arr, &v);
        if (!q) break;
        p = q + sl;
    }
    return arr;
}

void *yi_string_trim(void *s) {
    if (!s) return yi_string_new_static("");
    const char *a = yi_str_cstr(s);
    while (*a == ' ' || *a == '\t' || *a == '\r' || *a == '\n') a++;
    size_t n = strlen(a);
    while (n > 0 && (a[n - 1] == ' ' || a[n - 1] == '\t' || a[n - 1] == '\r' || a[n - 1] == '\n'))
        n--;
    yi_string *r = str_alloc((int64_t)n, (int64_t)n);
    memcpy(r->data, a, n);
    return r;
}

void *yi_string_upper(void *s) {
    if (!s) return yi_string_new_static("");
    yi_string *x = (yi_string *)s;
    yi_string *r = str_alloc(x->len, x->len);
    for (int64_t i = 0; i < x->len; i++) {
        char c = x->data[i];
        r->data[i] = (c >= 'a' && c <= 'z') ? (char)(c - 32) : c;
    }
    return r;
}

void *yi_string_lower(void *s) {
    if (!s) return yi_string_new_static("");
    yi_string *x = (yi_string *)s;
    yi_string *r = str_alloc(x->len, x->len);
    for (int64_t i = 0; i < x->len; i++) {
        char c = x->data[i];
        r->data[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
    }
    return r;
}

void *yi_string_self(void *s) { return s; }

int64_t yi_string_to_int(void *s) { return s ? yi_parse_i64(yi_str_cstr(s)) : 0; }

double yi_string_to_float(void *s) { return s ? atof(yi_str_cstr(s)) : 0; }

/* ================================================================ 装箱辅助 */

static int64_t val_hash(yi_value *v) {
    switch (v->tag) {
        case YI_TAG_NIL: return 0;
        case YI_TAG_BOOL:
        case YI_TAG_INT:
        case YI_TAG_UINT: return (int64_t)v->payload * 1099511628211LL;
        case YI_TAG_FLOAT: return (int64_t)(v->payload >> 3);
        case YI_TAG_OBJ: {
            void *o = (void *)v->payload;
            if (!o) return 0;
            yi_header *h = (yi_header *)o;
            if (h->type == &yi_string_type) {
                const char *s = yi_str_cstr(o);
                int64_t hv = 2166136261LL;
                while (*s) {
                    hv ^= (int64_t)(unsigned char)*s++;
                    hv *= 16777619LL;
                }
                return hv;
            }
            return (int64_t)((uintptr_t)o >> 4);
        }
        default: return 0;
    }
}

static int64_t val_eq(yi_value *a, yi_value *b) {
    if (a->tag == YI_TAG_OBJ && b->tag == YI_TAG_OBJ) {
        void *x = (void *)a->payload;
        void *y = (void *)b->payload;
        if (x == y) return 1;
        if (!x || !y) return 0;
        yi_header *hx = (yi_header *)x;
        yi_header *hy = (yi_header *)y;
        if (hx->type == &yi_string_type && hy->type == &yi_string_type)
            return yi_string_eq(x, y);
        return 0;
    }
    if (a->tag != b->tag) {
        if ((a->tag == YI_TAG_INT && b->tag == YI_TAG_UINT) ||
            (a->tag == YI_TAG_UINT && b->tag == YI_TAG_INT))
            return a->payload == b->payload;
        return 0;
    }
    return a->payload == b->payload;
}

/* ================================================================ Vector */

void *yi_array_new(void) {
    yi_init_once();
    yi_array *a = (yi_array *)yi_new_object(&yi_array_type);
    a->len = 0;
    a->cap = 0;
    a->items = NULL;
    return a;
}

static void array_reserve(yi_array *a, int64_t need) {
    if (need <= a->cap) return;
    int64_t cap = a->cap ? a->cap * 2 : 8;
    while (cap < need) cap *= 2;
    a->items = (yi_value *)realloc(a->items, (size_t)cap * sizeof(yi_value));
    a->cap = cap;
}

/* 容器元素的引用计数所有权：
 * 集合存储的是 yi_value 副本，其中对象载荷必须自持一份引用，
 * 否则调用方释放临时对象后集合内即为悬垂指针。 */
static void box_retain(yi_value *v) {
    if (v && v->tag == YI_TAG_OBJ && v->payload) yi_retain((void *)(intptr_t)v->payload);
}

static void box_release(yi_value *v) {
    if (v && v->tag == YI_TAG_OBJ && v->payload) yi_release((void *)(intptr_t)v->payload);
}

/* ---------------------------------------------------------------- 析构实现 */

static void string_dtor(void *obj) {
    yi_string *s = (yi_string *)obj;
    free(s->data);
    s->data = NULL;
}

static void array_dtor(void *obj) {
    yi_array *a = (yi_array *)obj;
    for (int64_t i = 0; i < a->len; i++) box_release(&a->items[i]);
    free(a->items);
    a->items = NULL;
}

static void map_dtor(void *obj) {
    yi_map *m = (yi_map *)obj;
    for (int64_t i = 0; i < m->cap; i++) {
        if (!m->entries[i].used) continue;
        box_release(&m->entries[i].key);
        box_release(&m->entries[i].val);
    }
    free(m->entries);
    m->entries = NULL;
}

static void buffer_dtor(void *obj) {
    yi_buffer *b = (yi_buffer *)obj;
    free(b->data);
    b->data = NULL;
}

void yi_array_add(void *arr, yi_value *v) {
    if (!arr) return;
    yi_array *a = (yi_array *)arr;
    array_reserve(a, a->len + 1);
    a->items[a->len] = *v;
    box_retain(&a->items[a->len]);
    a->len++;
}

void *yi_array_from(yi_value *v) {
    void *arr = yi_array_new();
    if (v && v->tag == YI_TAG_OBJ && v->payload) {
        yi_header *h = (yi_header *)v->payload;
        if (h->type && yi_array_type.name && h->type != &yi_array_type) {
            /* 拷贝数组元素 */
        }
        yi_array *src = (yi_array *)v->payload;
        for (int64_t i = 0; i < src->len; i++) yi_array_add(arr, &src->items[i]);
    }
    return arr;
}

void *yi_array_get_box(void *arr, int64_t i) {
    if (!arr) return NULL;
    yi_array *a = (yi_array *)arr;
    if (i < 0 || i >= a->len) return NULL;
    return &a->items[i];
}

void yi_array_set(void *arr, int64_t i, yi_value *v) {    if (!arr) return;
    yi_array *a = (yi_array *)arr;
    if (i < 0 || i >= a->len) {
        if (i == a->len) {
            yi_array_add(arr, v);
            return;
        }
        yi_throw_bounds();
        return;
    }
    box_release(&a->items[i]);
    a->items[i] = *v;
    box_retain(&a->items[i]);
}

void yi_array_insert(void *arr, int64_t i, yi_value *v) {
    if (!arr) return;
    yi_array *a = (yi_array *)arr;
    if (i < 0) i = 0;
    if (i > a->len) i = a->len;
    array_reserve(a, a->len + 1);
    for (int64_t k = a->len; k > i; k--) a->items[k] = a->items[k - 1];
    a->items[i] = *v;
    box_retain(&a->items[i]);
    a->len++;
}

void yi_array_remove(void *arr, int64_t i) {
    if (!arr) return;
    yi_array *a = (yi_array *)arr;
    if (i < 0 || i >= a->len) return;
    box_release(&a->items[i]);
    for (int64_t k = i; k + 1 < a->len; k++) a->items[k] = a->items[k + 1];
    a->len--;
}

void yi_array_clear(void *arr) {
    if (!arr) return;
    yi_array *a = (yi_array *)arr;
    for (int64_t k = 0; k < a->len; k++) box_release(&a->items[k]);
    a->len = 0;
}

int64_t yi_array_len(void *arr) { return arr ? ((yi_array *)arr)->len : 0; }

/* releaseAll()：逐个释放元素引用后把长度归零（与 modules/runtime/vector.y 一致） */
void yi_array_release_all(void *arr) {
    if (!arr) return;
    yi_array *a = (yi_array *)arr;
    for (int64_t i = 0; i < a->len; i++) {
        box_release(&a->items[i]);
        a->items[i].tag = YI_TAG_NIL;
        a->items[i].payload = 0;
    }
    a->len = 0;
}

void yi_map_release_all(void *mv) {
    if (!mv) return;
    yi_map *m = (yi_map *)mv;
    for (int64_t i = 0; i < m->cap; i++) {
        if (!m->entries[i].used) continue;
        box_release(&m->entries[i].key);
        box_release(&m->entries[i].val);
        m->entries[i].used = 0;
    }
    m->len = 0;
}

int64_t yi_array_contains(void *arr, yi_value *v) {
    if (!arr) return 0;
    yi_array *a = (yi_array *)arr;
    for (int64_t i = 0; i < a->len; i++)
        if (val_eq(&a->items[i], v)) return 1;
    return 0;
}

int64_t yi_array_index_of(void *arr, yi_value *v) {
    if (!arr) return -1;
    yi_array *a = (yi_array *)arr;
    for (int64_t i = 0; i < a->len; i++)
        if (val_eq(&a->items[i], v)) return i;
    return -1;
}

void *yi_array_first(void *arr) {
    if (!arr) return NULL;
    yi_array *a = (yi_array *)arr;
    return a->len > 0 ? &a->items[0] : NULL;
}

void *yi_array_last(void *arr) {
    if (!arr) return NULL;
    yi_array *a = (yi_array *)arr;
    return a->len > 0 ? &a->items[a->len - 1] : NULL;
}

/* ================================================================ Map */

void *yi_map_new(void) {
    yi_init_once();
    yi_map *m = (yi_map *)yi_new_object(&yi_map_type);
    m->len = 0;
    m->cap = 0;
    m->entries = NULL;
    return m;
}

static yi_entry *map_find_slot(yi_map *m, yi_value *k) {
    if (m->cap == 0) return NULL;
    int64_t mask = m->cap - 1;
    int64_t i = val_hash(k) & mask;
    for (;;) {
        yi_entry *e = &m->entries[i];
        if (!e->used) return e;
        if (val_eq(&e->key, k)) return e;
        i = (i + 1) & mask;
    }
}

static void map_grow(yi_map *m) {
    int64_t oldcap = m->cap;
    yi_entry *old = m->entries;
    int64_t cap = oldcap ? oldcap * 2 : 16;
    yi_entry *ne = (yi_entry *)yi_alloc((int64_t)sizeof(yi_entry) * cap);
    m->entries = ne;
    m->cap = cap;
    m->len = 0;
    for (int64_t i = 0; i < oldcap; i++) {
        if (!old[i].used) continue;
        yi_value k = old[i].key;
        yi_value v = old[i].val;
        yi_entry *slot = map_find_slot(m, &k);
        if (slot) {
            slot->used = 1;
            slot->key = k;
            slot->val = v;
            m->len++;
        }
    }
    free(old);
}

void yi_map_set(void *mv, yi_value *k, yi_value *v) {
    if (!mv) return;
    yi_map *m = (yi_map *)mv;
    if (!m->cap || (m->len + 1) * 4 >= m->cap * 3) map_grow(m);
    yi_entry *e = map_find_slot(m, k);
    if (!e) return;
    if (e->used) {
        if (val_eq(&e->val, v)) return;
        box_release(&e->val);
        e->val = *v;
        box_retain(&e->val);
        return;
    }
    e->used = 1;
    m->len++;
    e->key = *k;
    box_retain(&e->key);
    e->val = *v;
    box_retain(&e->val);
}

void *yi_map_get_box(void *mv, yi_value *k) {
    /* 缺键时返回"永久 nil 盒子"而不是 NULL：新一代语言里 map[k] 缺键就是 nil，
     * 生成的代码会直接解引用这个盒子做拆箱，返回 NULL 会直接崩。 */
    static yi_value nil_box;
    nil_box.tag = YI_TAG_NIL;
    nil_box.payload = 0;
    if (!mv) return &nil_box;
    yi_map *m = (yi_map *)mv;
    yi_entry *e = map_find_slot(m, k);
    if (!e || !e->used) return &nil_box;
    return &e->val;
}

int64_t yi_map_has(void *mv, yi_value *k) {
    if (!mv) return 0;
    yi_map *m = (yi_map *)mv;
    yi_entry *e = map_find_slot(m, k);
    return e && e->used;
}

void yi_map_delete(void *mv, yi_value *k) {
    if (!mv) return;
    yi_map *m = (yi_map *)mv;
    yi_entry *e = map_find_slot(m, k);
    if (!e || !e->used) return;
    box_release(&e->key);
    box_release(&e->val);
    e->used = 0;
    m->len--;
}

void yi_map_clear(void *mv) {
    if (!mv) return;
    yi_map *m = (yi_map *)mv;
    for (int64_t i = 0; i < m->cap; i++) {
        if (!m->entries[i].used) continue;
        box_release(&m->entries[i].key);
        box_release(&m->entries[i].val);
    }
    memset(m->entries, 0, (size_t)(m->cap * (int64_t)sizeof(yi_entry)));
    m->len = 0;
}

int64_t yi_map_len(void *mv) { return mv ? ((yi_map *)mv)->len : 0; }

void *yi_map_keys(void *mv) {
    void *arr = yi_array_new();
    if (!mv) return arr;
    yi_map *m = (yi_map *)mv;
    for (int64_t i = 0; i < m->cap; i++) {
        if (m->entries[i].used) yi_array_add(arr, &m->entries[i].key);
    }
    return arr;
}

void *yi_map_values(void *mv) {
    void *arr = yi_array_new();
    if (!mv) return arr;
    yi_map *m = (yi_map *)mv;
    for (int64_t i = 0; i < m->cap; i++) {
        if (m->entries[i].used) yi_array_add(arr, &m->entries[i].val);
    }
    return arr;
}

/* ================================================================ Set */

void *yi_set_new(void) { return yi_map_new(); }

void *yi_set_from(yi_value *v) {
    void *s = yi_set_new();
    if (v && v->tag == YI_TAG_OBJ && v->payload) {
        yi_array *src = (yi_array *)v->payload;
        for (int64_t i = 0; i < src->len; i++) {
            yi_value one;
            one.tag = YI_TAG_BOOL;
            one.payload = 1;
            yi_map_set(s, &src->items[i], &one);
        }
    }
    return s;
}

void yi_set_add(void *s, yi_value *v) {
    yi_value one;
    one.tag = YI_TAG_BOOL;
    one.payload = 1;
    yi_map_set(s, v, &one);
}

void yi_set_remove(void *s, yi_value *v) { yi_map_delete(s, v); }

int64_t yi_set_has(void *s, yi_value *v) { return yi_map_has(s, v); }

void yi_set_clear(void *s) { yi_map_clear(s); }

int64_t yi_set_len(void *s) { return yi_map_len(s); }

void *yi_set_values(void *s) { return yi_map_keys(s); }

/* ================================================================ Buffer */

void *yi_buffer_new(void) {
    yi_init_once();
    yi_buffer *b = (yi_buffer *)yi_new_object(&yi_buffer_type);
    b->len = 0;
    b->cap = 0;
    b->data = NULL;
    return b;
}

static void buf_reserve(yi_buffer *b, int64_t need) {
    if (need <= b->cap) return;
    int64_t cap = b->cap ? b->cap * 2 : 64;
    while (cap < need) cap *= 2;
    b->data = (unsigned char *)realloc(b->data, (size_t)cap);
    b->cap = cap;
}

void yi_buffer_write_u8(void *bv, int64_t v) {
    yi_buffer *b = (yi_buffer *)bv;
    buf_reserve(b, b->len + 1);
    b->data[b->len++] = (unsigned char)v;
}

void yi_buffer_write_u16(void *bv, int64_t v) {
    yi_buffer_write_u8(bv, v & 0xFF);
    yi_buffer_write_u8(bv, (v >> 8) & 0xFF);
}

void yi_buffer_write_u32(void *bv, int64_t v) {
    yi_buffer_write_u16(bv, v & 0xFFFF);
    yi_buffer_write_u16(bv, (v >> 16) & 0xFFFF);
}

/* 小端变体（COFF/ELF/PE 等二进制写出用） */
void yi_buffer_write_u16le(void *bv, int64_t v) {
    yi_buffer_write_u8(bv, v & 0xFF);
    yi_buffer_write_u8(bv, (v >> 8) & 0xFF);
}

void yi_buffer_write_u32le(void *bv, int64_t v) {
    yi_buffer_write_u16le(bv, v & 0xFFFF);
    yi_buffer_write_u16le(bv, (v >> 16) & 0xFFFF);
}

void yi_buffer_write_u64le(void *bv, int64_t v) {
    yi_buffer_write_u32le(bv, v & 0xFFFFFFFF);
    yi_buffer_write_u32le(bv, (int64_t)((uint64_t)v >> 32));
}

static int64_t g_read_pos;

int64_t yi_buffer_read_u8(void *bv) {
    yi_buffer *b = (yi_buffer *)bv;
    if (g_read_pos >= b->len) return 0;
    return b->data[g_read_pos++];
}

int64_t yi_buffer_read_u16(void *bv) {
    int64_t a = yi_buffer_read_u8(bv);
    int64_t c = yi_buffer_read_u8(bv);
    return a | (c << 8);
}

int64_t yi_buffer_read_u32(void *bv) {
    int64_t a = yi_buffer_read_u16(bv);
    int64_t c = yi_buffer_read_u16(bv);
    return a | (c << 16);
}

int64_t yi_buffer_get_u8(void *bv, int64_t off) {
    yi_buffer *b = (yi_buffer *)bv;
    if (off < 0 || off >= b->len) return 0;
    return b->data[off];
}

void yi_buffer_set_u8(void *bv, int64_t off, int64_t v) {
    yi_buffer *b = (yi_buffer *)bv;
    if (off < 0) return;
    if (off >= b->len) {
        buf_reserve(b, off + 1);
        while (b->len <= off) b->data[b->len++] = 0;
    }
    b->data[off] = (unsigned char)v;
}

int64_t yi_buffer_get_u16(void *bv, int64_t off) {
    return yi_buffer_get_u8(bv, off) | (yi_buffer_get_u8(bv, off + 1) << 8);
}

void yi_buffer_set_u16(void *bv, int64_t off, int64_t v) {
    yi_buffer_set_u8(bv, off, v & 0xFF);
    yi_buffer_set_u8(bv, off + 1, (v >> 8) & 0xFF);
}

int64_t yi_buffer_get_u32(void *bv, int64_t off) {
    return yi_buffer_get_u16(bv, off) | (yi_buffer_get_u16(bv, off + 2) << 16);
}

void yi_buffer_set_u32(void *bv, int64_t off, int64_t v) {
    yi_buffer_set_u16(bv, off, v & 0xFFFF);
    yi_buffer_set_u16(bv, off + 2, (v >> 16) & 0xFFFF);
}

void yi_buffer_clear(void *bv) {
    yi_buffer *b = (yi_buffer *)bv;
    b->len = 0;
    g_read_pos = 0;
}

void yi_buffer_resize(void *bv, int64_t n) {
    yi_buffer *b = (yi_buffer *)bv;
    if (n < 0) n = 0;
    buf_reserve(b, n);
    if (n > b->len) memset(b->data + b->len, 0, (size_t)(n - b->len));
    b->len = n;
}

int64_t yi_buffer_len(void *bv) { return bv ? ((yi_buffer *)bv)->len : 0; }

/* 64 位整数读写：编译器生成 COFF/PE 需要 64 位字段 */
void yi_buffer_write_u64(void *bv, int64_t v) {
    yi_buffer_write_u32(bv, v & 0xFFFFFFFF);
    yi_buffer_write_u32(bv, (int64_t)((uint64_t)v >> 32));
}

int64_t yi_buffer_get_u64(void *bv, int64_t off) {
    uint64_t lo = (uint64_t)yi_buffer_get_u32(bv, off);
    uint64_t hi = (uint64_t)yi_buffer_get_u32(bv, off + 4);
    return (int64_t)(lo | (hi << 32));
}

void yi_buffer_set_u64(void *bv, int64_t off, int64_t v) {
    yi_buffer_set_u32(bv, off, v & 0xFFFFFFFF);
    yi_buffer_set_u32(bv, off + 4, (int64_t)((uint64_t)v >> 32));
}

/* 从 src 的 srcOff 起拷 len 字节，追加到 dst 末尾 */
void yi_buffer_append_bytes(void *dstv, void *srcv, int64_t srcOff, int64_t len) {
    yi_buffer *dst = (yi_buffer *)dstv;
    yi_buffer *src = (yi_buffer *)srcv;
    if (!dst || !src || len <= 0) return;
    if (srcOff < 0) srcOff = 0;
    if (srcOff + len > src->len) len = src->len - srcOff;
    if (len <= 0) return;
    buf_reserve(dst, dst->len + len);
    memcpy(dst->data + dst->len, src->data + srcOff, (size_t)len);
    dst->len += len;
}

/* 把 src 的 srcOff 起 len 字节写到 dst 的 dstOff 处（不改变 dst 长度） */
void yi_buffer_set_bytes(void *dstv, int64_t dstOff, void *srcv, int64_t srcOff, int64_t len) {
    yi_buffer *dst = (yi_buffer *)dstv;
    yi_buffer *src = (yi_buffer *)srcv;
    if (!dst || !src || len <= 0) return;
    if (dstOff < 0 || dstOff + len > dst->len) return;
    if (srcOff < 0) srcOff = 0;
    if (srcOff + len > src->len) len = src->len - srcOff;
    if (len <= 0) return;
    memcpy(dst->data + dstOff, src->data + srcOff, (size_t)len);
}

/* 从 Buffer 的一段字节构造字符串（编译器读取 COFF 符号名/归档名用） */
void *yi_buffer_text_at(void *bv, int64_t off, int64_t len) {
    yi_buffer *b = (yi_buffer *)bv;
    if (!b || off < 0 || len <= 0 || off >= b->len) return yi_string_new_static("");
    if (off + len > b->len) len = b->len - off;
    yi_string *s = str_alloc(len, len);
    memcpy(s->data, b->data + off, (size_t)len);
    s->data[len] = '\0';
    return s;
}

/* 整个 Buffer 的内容转字符串（TextSink 合并片段时用） */
void *yi_buffer_text(void *bv) {
    yi_buffer *b = (yi_buffer *)bv;
    return yi_buffer_text_at(bv, 0, b ? b->len : 0);
}

/* 追加一个字符串的字节（不写入结尾的 '\0'） */
void yi_buffer_write_string(void *bv, void *sv) {
    yi_buffer *b = (yi_buffer *)bv;
    if (!b || !sv) return;
    const char *s = yi_str_cstr(sv);
    if (!s) return;
    int64_t n = (int64_t)strlen(s);
    if (n <= 0) return;
    buf_reserve(b, b->len + n);
    memcpy(b->data + b->len, s, (size_t)n);
    b->len += n;
}

/* 逐字节追加一个字节数组（stage-0 里 byte[] 用 Vector<uint8> 表示） */
void yi_buffer_write_bytes(void *bv, void *srcv) {
    yi_buffer *b = (yi_buffer *)bv;
    yi_array *src = (yi_array *)srcv;
    if (!b || !src || src->len <= 0) return;
    buf_reserve(b, b->len + src->len);
    for (int64_t i = 0; i < src->len; i++) {
        b->data[b->len++] = (unsigned char)(src->items[i].payload & 0xFF);
    }
}

/* 取出全部字节（拷贝成 Vector<uint8>；Numer/后端合并代码段用） */
void *yi_buffer_bytes(void *bv) {
    yi_buffer *b = (yi_buffer *)bv;
    void *arr = yi_array_new();
    if (!b) return arr;
    for (int64_t i = 0; i < b->len; i++) {
        yi_value v;
        v.tag = YI_TAG_INT;
        v.payload = (int64_t)b->data[i];
        yi_array_add(arr, &v);
    }
    return arr;
}

/* ================================================================ File */

void *yi_file_open(void *path) {
    yi_init_once();
    FILE *fp = fopen(yi_str_cstr(path), "rb");
    if (!fp) {
        yi_throw_impl(yi_error_new(g_type_err, yi_string_concat(yi_string_new_static("open failed: "),
                                                               path)));
        return NULL;
    }
    yi_file *f = (yi_file *)yi_new_object(&yi_file_type);
    f->fp = fp;
    return f;
}

void *yi_file_read_all(void *fv) {
    yi_file *f = (yi_file *)fv;
    if (!f || !f->fp) return yi_string_new_static("");
    fseek(f->fp, 0, SEEK_END);
    long n = ftell(f->fp);
    fseek(f->fp, 0, SEEK_SET);
    if (n < 0) n = 0;
    char *buf = (char *)yi_alloc(n + 1);
    size_t got = fread(buf, 1, (size_t)n, f->fp);
    buf[got] = '\0';
    void *s = yi_string_new(buf);
    free(buf);
    return s;
}

void yi_file_write_all(void *fv, void *sv) {
    yi_file *f = (yi_file *)fv;
    if (!f || !f->fp) return;
    const char *s = yi_str_cstr(sv);
    fwrite(s, 1, strlen(s), f->fp);
    fflush(f->fp);
}

void yi_file_close(void *fv) {
    yi_file *f = (yi_file *)fv;
    if (f && f->fp) {
        fclose(f->fp);
        f->fp = NULL;
    }
}

/* 以写方式创建（截断已有文件） */
void *yi_file_create(void *path) {
    yi_init_once();
    FILE *fp = fopen(path ? yi_str_cstr(path) : "", "wb");
    if (!fp) return NULL;
    yi_file *f = (yi_file *)yi_new_object(&yi_file_type);
    f->fp = fp;
    return f;
}

int64_t yi_file_is_open(void *fv) {
    yi_file *f = (yi_file *)fv;
    return f && f->fp ? 1 : 0;
}

int64_t yi_file_exists(void *path) {
    FILE *fp = fopen(yi_str_cstr(path), "rb");
    if (fp) {
        fclose(fp);
        return 1;
    }
    return 0;
}

void *yi_file_read_all_path(void *path) {
    FILE *fp = fopen(yi_str_cstr(path), "rb");
    if (!fp) return yi_string_new_static("");
    fseek(fp, 0, SEEK_END);
    long n = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    char *buf = (char *)yi_alloc((n > 0 ? n : 0) + 1);
    size_t got = fread(buf, 1, (size_t)(n > 0 ? n : 0), fp);
    buf[got] = '\0';
    fclose(fp);
    void *s = yi_string_new(buf);
    free(buf);
    return s;
}

void yi_file_write_all_path(void *path) { (void)path; }

void yi_file_write_text(void *path, void *text) {
    FILE *fp = fopen(yi_str_cstr(path), "wb");
    if (!fp) {
        yi_throw(yi_error_new(g_io_err, yi_string_new_static("文件写入失败")));
        return;
    }
    const char *s = yi_str_cstr(text);
    fwrite(s, 1, strlen(s), fp);
    fclose(fp);
}

void yi_file_append_text(void *path, void *text) {
    FILE *fp = fopen(yi_str_cstr(path), "ab");
    if (!fp) {
        yi_throw(yi_error_new(g_io_err, yi_string_new_static("文件写入失败")));
        return;
    }
    const char *s = yi_str_cstr(text);
    fwrite(s, 1, strlen(s), fp);
    fclose(fp);
}

/* 二进制文件读写：绕过字符串的 NUL 截断，直接与 Buffer 交换 */
void *yi_file_read_bytes(void *path) {
    yi_init_once();
    yi_buffer *b = (yi_buffer *)yi_buffer_new();
    FILE *fp = fopen(yi_str_cstr(path), "rb");
    if (!fp) return b;
    fseek(fp, 0, SEEK_END);
    long n = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (n > 0) {
        buf_reserve(b, n);
        size_t got = fread(b->data, 1, (size_t)n, fp);
        b->len = (int64_t)got;
    }
    fclose(fp);
    return b;
}

void yi_file_write_bytes(void *path, void *bufv) {
    yi_buffer *b = (yi_buffer *)bufv;
    FILE *fp = fopen(yi_str_cstr(path), "wb");
    if (!fp) {
        yi_throw(yi_error_new(g_io_err, yi_string_new_static("文件写入失败")));
        return;
    }
    if (b && b->len > 0) fwrite(b->data, 1, (size_t)b->len, fp);
    fclose(fp);
}

/* 在文件末尾追加二进制内容 */
void yi_file_append_bytes(void *path, void *bufv) {
    yi_buffer *b = (yi_buffer *)bufv;
    FILE *fp = fopen(yi_str_cstr(path), "ab");
    if (!fp) return;
    if (b && b->len > 0) fwrite(b->data, 1, (size_t)b->len, fp);
    fclose(fp);
}

int64_t yi_file_remove(void *path) { return remove(yi_str_cstr(path)) == 0; }

/* 列目录（File.listDir）：名字以 '\n' 分隔，跳过 "." 与 ".."。
   Windows 用 FindFirstFileA，其它平台暂不支持（返回空串）。 */
void *yi_file_list(void *pathv) {
#ifdef _WIN32
    const char *dir = yi_str_cstr(pathv);
    size_t dl = strlen(dir);
    char *pat = (char *)malloc(dl + 3);
    if (!pat) return yi_string_new_static("");
    memcpy(pat, dir, dl);
    pat[dl] = '\\';
    pat[dl + 1] = '*';
    pat[dl + 2] = '\0';
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA(pat, &fd);
    free(pat);
    if (h == INVALID_HANDLE_VALUE) return yi_string_new_static("");
    size_t cap = 256, len = 0;
    char *out = (char *)malloc(cap);
    if (!out) {
        FindClose(h);
        return yi_string_new_static("");
    }
    int first = 1;
    for (;;) {
        const char *nm = fd.cFileName;
        if (strcmp(nm, ".") != 0 && strcmp(nm, "..") != 0) {
            size_t nl = strlen(nm);
            if (len + nl + 2 > cap) {
                while (len + nl + 2 > cap) cap *= 2;
                char *np = (char *)realloc(out, cap);
                if (!np) break;
                out = np;
            }
            if (!first) out[len++] = '\n';
            memcpy(out + len, nm, nl);
            len += nl;
            first = 0;
        }
        if (!FindNextFileA(h, &fd)) break;
    }
    FindClose(h);
    out[len] = '\0';
    void *s = yi_string_new(out);
    free(out);
    return s;
#else
    (void)pathv;
    return yi_string_new_static("");
#endif
}

int64_t yi_file_size(void *path) {
    FILE *fp = fopen(yi_str_cstr(path), "rb");
    if (!fp) return -1;
    fseek(fp, 0, SEEK_END);
    long n = ftell(fp);
    fclose(fp);
    return (int64_t)n;
}

/* ================================================================ 输出 */

static void print_indent(int64_t depth) {
    for (int64_t i = 0; i < depth; i++) fputs("  ", YI_STDOUT);
}

static void print_value_rec(yi_value *v, int64_t depth) {
    if (!v) {
        fputs("nil", YI_STDOUT);
        return;
    }
    switch (v->tag) {
        case YI_TAG_NIL: fputs("nil", YI_STDOUT); break;
        case YI_TAG_BOOL: fputs(v->payload ? "true" : "false", YI_STDOUT); break;
        case YI_TAG_INT: {
            char nb[24];
            yi_fmt_i64(nb, v->payload);
            fputs(nb, YI_STDOUT);
            break;
        }
        case YI_TAG_UINT: {
            char nb[24];
            yi_fmt_u64(nb, (uint64_t)v->payload);
            fputs(nb, YI_STDOUT);
            break;
        }
        case YI_TAG_FLOAT: {
            double d;
            char nb2[64];
            memcpy(&d, &v->payload, sizeof(d));
            yi_ms_sprintf(nb2, "%g", d);
            fputs(nb2, YI_STDOUT);
            break;
        }
        case YI_TAG_OBJ: {
            void *obj = (void *)v->payload;
            if (!obj) {
                fputs("nil", YI_STDOUT);
                break;
            }
            yi_header *h = (yi_header *)obj;
            if (h->type == &yi_string_type) {
                fputs(yi_str_cstr(obj), YI_STDOUT);
                break;
            }
            if (h->type == &yi_array_type) {
                yi_array *a = (yi_array *)obj;
                fputc('[', YI_STDOUT);
                for (int64_t i = 0; i < a->len; i++) {
                    if (i) fputs(", ", YI_STDOUT);
                    print_value_rec(&a->items[i], depth + 1);
                }
                fputc(']', YI_STDOUT);
                break;
            }
            if (h->type == &yi_map_type || h->type == &yi_set_type) {
                yi_map *m = (yi_map *)obj;
                int is_set = h->type == &yi_set_type;
                fputc('{', YI_STDOUT);
                int first = 1;
                for (int64_t i = 0; i < m->cap; i++) {
                    if (!m->entries[i].used) continue;
                    if (!first) fputs(", ", YI_STDOUT);
                    first = 0;
                    print_value_rec(&m->entries[i].key, depth + 1);
                    if (!is_set) {
                        fputs(": ", YI_STDOUT);
                        print_value_rec(&m->entries[i].val, depth + 1);
                    }
                }
                fputc('}', YI_STDOUT);
                break;
            }
            if (h->type == &yi_buffer_type) {
                yi_buffer *b = (yi_buffer *)obj;
                char nb[24];
                yi_fmt_i64(nb, b->len);
                fputs("<Buffer len=", YI_STDOUT);
                fputs(nb, YI_STDOUT);
                fputs(">", YI_STDOUT);
                break;
            }
            if (h->type == &yi_file_type) {
                fputs("<File>", YI_STDOUT);
                break;
            }
            /* Error 及用户类 */
            yi_type *t = (yi_type *)h->type;
            if (t && t->size == 48 && t->name &&
                (strstr(t->name, "Error") || strcmp(t->name, "Error") == 0)) {
                void *msg = yi_error_message(obj);
                fputs(t->name, YI_STDOUT);
                fputs("(", YI_STDOUT);
                fputs(msg ? yi_str_cstr(msg) : "", YI_STDOUT);
                fputs(")", YI_STDOUT);
                break;
            }
            fputs("<", YI_STDOUT);
            fputs(t && t->name ? t->name : "object", YI_STDOUT);
            fputs(">", YI_STDOUT);
            break;
        }
        default: fputs("?", YI_STDOUT); break;
    }
}

/* ================================================================ 测试运行器 */

static int64_t g_test_total;
static int64_t g_test_done;

void yi_test_begin(int64_t total) {
    char nb[24];
    g_test_total = total;
    g_test_done = 0;
    yi_fmt_i64(nb, total);
    fputs("运行测试 ", YI_STDOUT);
    fputs(nb, YI_STDOUT);
    fputs(" 个\n", YI_STDOUT);
    fflush(YI_STDOUT);
}

void yi_test_step(void) {
    g_test_done++;
    fputs(".", YI_STDOUT);
    fflush(YI_STDOUT);
}

void yi_test_end(void) {
    char nb[24];
    yi_fmt_i64(nb, g_test_done);
    fputs("\n通过 ", YI_STDOUT);
    fputs(nb, YI_STDOUT);
    fputs(" 个测试\n", YI_STDOUT);
    fflush(YI_STDOUT);
}

void yi_print_value(yi_value *v) { print_value_rec(v, 0); }
void yi_print_nl(void) {
    fputc('\n', YI_STDOUT);
    fflush(YI_STDOUT);
}
void yi_print_str(void *s) { fputs(yi_str_cstr(s), YI_STDOUT); }

/* os.write_stdout / os.write_stderr：编译器用它输出诊断与 --mem 报告 */
void yi_os_write_stdout(void *s) {
    if (!s) return;
    fputs(yi_str_cstr(s), YI_STDOUT);
    fflush(YI_STDOUT);
}

void yi_os_write_stderr(void *s) {
    if (!s) return;
    fflush(YI_STDOUT);
    fputs(yi_str_cstr(s), YI_STDERR);
    fflush(YI_STDERR);
}

/* os.args()：命令行参数（不含程序名），返回 Vector<string> */
void *yi_os_args(void) {
    void *arr = yi_array_new();
    int64_t total = yi_os_argc();
    for (int64_t i = 1; i < total; i++) {
        void *s = yi_os_argv(i);
        if (!s) continue;
        yi_value v;
        v.tag = YI_TAG_OBJ;
        v.payload = (int64_t)(intptr_t)s;
        yi_array_add(arr, &v);
    }
    return arr;
}

/* stage-0 的线程是同步执行（见 yi_thread_start），堆锁因此是空操作 */
void yi_os_heap_lock(void) {}
void yi_os_heap_unlock(void) {}

/* thread.Thread.start(fn) / join(handle)：
 * 自举阶段没有真正的并发，立即在当前线程调用一次，join 直接返回。 */
int64_t yi_thread_start(void *fn) {
    if (fn) {
        void (*f)(void) = (void (*)(void))fn;
        f();
    }
    return 0;
}

void yi_thread_join(int64_t handle) { (void)handle; }

/* --------------------------------------------------- 内存统计（自举阶段为占位）
 * 新一代编译器用 --mem 打印运行时内存曲线；stage-0 的分配器没有做同样粒度的
 * 记账，这里返回 0 并忽略全部开关，保证源码可编译、行为无副作用。 */
int64_t rt_mem_live_kb(void) { return 0; }
int64_t rt_mem_chunk_mb(void) { return 0; }
int64_t rt_mem_calls(void) { return 0; }
void rt_mem_hist(void) {}
void rt_mem_diag(void) {}
void rt_mem_report(void) {}
void rt_enable_leak_tracking(int64_t on) { (void)on; }
void rt_enable_field_release(int64_t on) { (void)on; }
void rt_disable_field_release(void) {}
void *rt_mem_as_string(int64_t value) { return yi_string_from_i64(value); }
void *rt_mem_fnaddr(void *fn) { return fn; }

void yi_assert(int64_t cond, void *msg) {
    if (!cond) {
        yi_init_once();
        void *m = msg ? msg : yi_string_new_static("assertion failed");
        if (g_assert_err) yi_throw_impl(yi_error_new(g_assert_err, m));
        fflush(YI_STDOUT);
        yi_ms_fprintf(YI_STDERR, "assertion failed: %s\n", yi_str_cstr(m));
        exit(1);
    }
}

void yi_panic(void *msg) {
    fflush(YI_STDOUT);
    yi_ms_fprintf(YI_STDERR, "panic: %s\n", msg ? yi_str_cstr(msg) : "");
    exit(1);
}

void yi_panic_cstr(const char *msg) {
    fflush(YI_STDOUT);
    yi_ms_fprintf(YI_STDERR, "panic: %s\n", msg ? msg : "");
    exit(1);
}

/* ================================================================ 数学 */

int64_t yi_math_abs(int64_t v) { return v < 0 ? -v : v; }
int64_t yi_math_min(int64_t a, int64_t b) { return a < b ? a : b; }
int64_t yi_math_max(int64_t a, int64_t b) { return a > b ? a : b; }
double yi_math_floor(double v) { return floor(v); }
double yi_math_ceil(double v) { return ceil(v); }
double yi_math_round(double v) { return floor(v + 0.5); }
double yi_math_sqrt(double v) { return sqrt(v); }
double yi_math_pow(double a, double b) { return pow(a, b); }
double yi_math_sin(double v) { return sin(v); }
double yi_math_cos(double v) { return cos(v); }
double yi_math_tan(double v) { return tan(v); }
double yi_math_log(double v) { return log(v); }
double yi_math_log10(double v) { return log10(v); }
double yi_math_exp(double v) { return exp(v); }

double yi_math_random(void) {
    static int seeded = 0;
    if (!seeded) {
        seeded = 1;
        srand((unsigned)time(NULL));
    }
    return (double)rand() / (double)RAND_MAX;
}

double yi_math_clamp(double v, double lo, double hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

/* 浮点数的 IEEE-754 位模式（汇编器写 .double 数据用） */
int64_t yi_f64_bits(double v) {
    int64_t r;
    memcpy(&r, &v, sizeof(r));
    return r;
}

int64_t yi_number_parse_int(void *s) { return yi_string_to_int(s); }
double yi_number_parse_float(void *s) { return yi_string_to_float(s); }

int64_t yi_number_is_nan(double v) { return v != v; }
void *yi_number_to_string(int64_t v) { return yi_string_from_i64(v); }

int64_t yi_number_to_int(yi_value *v) {
    if (!v) return 0;
    if (v->tag == YI_TAG_INT || v->tag == YI_TAG_UINT || v->tag == YI_TAG_BOOL) return v->payload;
    if (v->tag == YI_TAG_FLOAT) {
        double d;
        memcpy(&d, &v->payload, sizeof(d));
        return (int64_t)d;
    }
    if (v->tag == YI_TAG_OBJ) return yi_string_to_int((void *)v->payload);
    return 0;
}

double yi_number_to_float(yi_value *v) {
    if (!v) return 0;
    if (v->tag == YI_TAG_FLOAT) {
        double d;
        memcpy(&d, &v->payload, sizeof(d));
        return d;
    }
    if (v->tag == YI_TAG_INT || v->tag == YI_TAG_UINT || v->tag == YI_TAG_BOOL)
        return (double)v->payload;
    if (v->tag == YI_TAG_OBJ) return yi_string_to_float((void *)v->payload);
    return 0;
}

/* ================================================================ 时间/系统 */

int64_t yi_time_now(void) {
    /* 返回 Unix 毫秒时间戳 */
    return (int64_t)time(NULL) * 1000;
}

void *yi_time_format(int64_t ts, void *fmt) {
    time_t t = (time_t)(ts / 1000);
    struct tm *tmv = localtime(&t);
    char buf[256];
    if (!tmv) return yi_string_new_static("");
    strftime(buf, sizeof(buf), yi_str_cstr(fmt), tmv);
    return yi_string_new(buf);
}

int64_t yi_timer_sleep(int64_t ms) {
#ifdef _WIN32
    Sleep((DWORD)ms);
#else
    struct timespec req;
    req.tv_sec = ms / 1000;
    req.tv_nsec = (ms % 1000) * 1000000L;
    nanosleep(&req, NULL);
#endif
    return 0;
}

void *yi_os_getcwd(void) {
    char buf[1024];
#ifdef _WIN32
    if (!_getcwd(buf, sizeof(buf))) return yi_string_new_static("");
#else
    if (!getcwd(buf, sizeof(buf))) return yi_string_new_static("");
#endif
    return yi_string_new(buf);
}

void *yi_os_getenv(void *name) {
    const char *v = getenv(yi_str_cstr(name));
    return v ? yi_string_new(v) : yi_string_new_static("");
}

int64_t yi_os_getpid(void) {
#ifdef _WIN32
    return (int64_t)GetCurrentProcessId();
#else
    return (int64_t)getpid();
#endif
}

void yi_os_exit(int64_t code) { exit((int)code); }

int64_t yi_os_run(void *cmd) { return (int64_t)system(yi_str_cstr(cmd)); }

int64_t yi_os_setenv(void *name, void *value) {
#ifdef _WIN32
    return _putenv_s(yi_str_cstr(name), yi_str_cstr(value)) == 0;
#else
    return setenv(yi_str_cstr(name), yi_str_cstr(value), 1) == 0;
#endif
}

int64_t yi_os_mkdir(void *path) {
#ifdef _WIN32
    return _mkdir(yi_str_cstr(path)) == 0;
#else
    return mkdir(yi_str_cstr(path), 0777) == 0;
#endif
}

/* ------------------------------------------------------- 进程参数 */
static int64_t g_argc;
static char **g_argv;

void yi_rt_set_args(int64_t argc, char **argv) {
    g_argc = argc;
    g_argv = argv;
}

/* 自研链接器生成的入口桩不走 C 运行时，命令行由本函数从 GetCommandLineA 解析。
 * 返回指向 {argc, argv} 的静态结构，供入口桩装入 rcx/rdx 后调用 main。 */
#ifdef _WIN32
void *yi_rt_args(void) {
    static int64_t pair[2];
    static char buf[4096];
    static char *argv[64];
    static int ready = 0;
    if (ready) {
        return pair;
    }
    ready = 1;
    const char *cmd = GetCommandLineA();
    int64_t n = 0;
    int64_t i = 0;
    int64_t k = 0;
    if (cmd) {
        while (cmd[i] && k < 4095) {
            buf[k++] = cmd[i++];
        }
        buf[k] = '\0';
        i = 0;
        while (buf[i] && n < 63) {
            while (buf[i] == ' ' || buf[i] == '\t') i++;
            if (!buf[i]) break;
            if (buf[i] == '"') {
                i++;
                argv[n++] = buf + i;
                while (buf[i] && buf[i] != '"') i++;
            } else {
                argv[n++] = buf + i;
                while (buf[i] && buf[i] != ' ' && buf[i] != '\t') i++;
            }
            if (buf[i]) buf[i++] = '\0';
        }
    }
    argv[n] = NULL;
    pair[0] = n;
    pair[1] = (int64_t)argv;
    yi_rt_set_args(n, argv);
    return pair;
}
#else
void *yi_rt_args(void) {
    static int64_t pair[2];
    pair[0] = 0;
    pair[1] = 0;
    return pair;
}
#endif

int64_t yi_os_argc(void) { return g_argc; }

void *yi_os_argv(int64_t i) {
    if (i < 0 || i >= g_argc || !g_argv[i]) return yi_string_new_static("");
    return yi_string_new(g_argv[i]);
}
