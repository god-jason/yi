/*
 * YI 编译器公共基础设施
 * 包含：arena 分配器、源码位置与诊断、字符串缓冲、动态数组、字符串哈希表、文件读取
 */
#ifndef YI_COMMON_H
#define YI_COMMON_H

#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>

#define YI_MAX(a, b) ((a) > (b) ? (a) : (b))
#define YI_MIN(a, b) ((a) < (b) ? (a) : (b))

/* ---------------------------------------------------------------- arena */
typedef struct ArenaBlock ArenaBlock;
typedef struct Arena {
    ArenaBlock *head;
    size_t total;
} Arena;

Arena *arena_new(void);
void *arena_alloc(Arena *a, size_t size);
void *arena_calloc(Arena *a, size_t count, size_t size);
char *arena_strdup(Arena *a, const char *s);
char *arena_strndup(Arena *a, const char *s, size_t n);
char *arena_printf(Arena *a, const char *fmt, ...);
void arena_free(Arena *a);
size_t arena_bytes(Arena *a);

/* ------------------------------------------------------------- 动态数组 */
/* 通用动态数组：元素按字节存储，容量按 2 倍增长 */
typedef struct Vec {
    void *data;
    int32_t len;
    int32_t cap;
    int32_t elem;   /* 元素字节数 */
} Vec;

void vec_init(Vec *v, int32_t elem);
void *vec_push(Vec *v);                 /* 返回新元素地址，内容未初始化 */
void *vec_push_zero(Vec *v);
void *vec_at(Vec *v, int32_t i);
void vec_clear(Vec *v);
void vec_free(Vec *v);

/* ------------------------------------------------------------ 字符串缓冲 */
typedef struct StrBuf {
    char *data;
    int32_t len;
    int32_t cap;
} StrBuf;

void sb_init(StrBuf *sb);
void sb_free(StrBuf *sb);
void sb_putc(StrBuf *sb, char c);
void sb_puts(StrBuf *sb, const char *s);
void sb_printf(StrBuf *sb, const char *fmt, ...);
char *sb_take(StrBuf *sb);   /* 交给调用方 free；sb 置空 */

/* ------------------------------------------------------- 字符串哈希表 */
typedef struct MapEntry {
    const char *key;
    void *value;
    uint32_t hash;
    bool used;
} MapEntry;

typedef struct Map {
    MapEntry *entries;
    int32_t cap;      /* 2 的幂 */
    int32_t count;
} Map;

void map_init(Map *m);
void map_free(Map *m);
void *map_get(Map *m, const char *key);
bool map_has(Map *m, const char *key);
void map_set(Map *m, const char *key, void *value);
void map_remove(Map *m, const char *key);
/* 遍历：idx 从 0 开始，返回下一个已用槽位下标，-1 结束 */
int32_t map_next(Map *m, int32_t idx);

/* ---------------------------------------------------------------- 诊断 */
typedef struct SourceSeg {
    int32_t start_line; /* 该文件在合并单元中的起始行（1 基） */
    const char *path;   /* 源文件路径 */
} SourceSeg;

typedef struct SourceFile {
    const char *path;   /* 文件路径（arena 持有） */
    const char *src;    /* 源码全文 */
    const char **lines; /* 每行起始指针 */
    int32_t line_count;
    SourceSeg *segs;    /* 多文件合并时的行号映射 */
    int32_t seg_count;
} SourceFile;

typedef struct Diag {
    int32_t errors;
    int32_t warnings;
    bool color;
} Diag;

SourceFile *source_load(Arena *a, const char *path);
SourceFile *source_from_mem(Arena *a, const char *path, const char *src);
/* 多文件合并为一个编译单元（按给定顺序拼接），保留行号到文件的映射 */
SourceFile *source_load_multi(Arena *a, const char *const *paths, int32_t count);
/* 合并单元行号 → 原始文件路径；local_line 为文件内行号 */
const char *source_line_origin(SourceFile *sf, int32_t line, int32_t *local_line);

void diag_error(Diag *d, SourceFile *sf, int32_t line, int32_t col, const char *code,
                const char *fmt, ...);
void diag_warn(Diag *d, SourceFile *sf, int32_t line, int32_t col, const char *code,
               const char *fmt, ...);
void diag_error_nosrc(Diag *d, const char *code, const char *fmt, ...);

/* ---------------------------------------------------------------- 工具 */
int64_t yi_now_ms(void);
void *yi_xmalloc(size_t n);
void *yi_xcalloc(size_t c, size_t n);
char *yi_xstrdup(const char *s);
bool yi_path_exists(const char *path);
char *yi_path_dir(const char *path);         /* 返回目录部分（malloc） */
char *yi_path_join(const char *a, const char *b);
char *yi_read_file_all(const char *path, size_t *out_len);
char *yi_exe_dir(void);                      /* 可执行文件所在目录（malloc） */

#endif /* YI_COMMON_H */
