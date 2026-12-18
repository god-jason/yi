#include "common.h"

#include <ctype.h>
#include <errno.h>
#include <time.h>

#ifdef _WIN32
#include <windows.h>
#include <direct.h>
#else
#include <unistd.h>
#endif

/* ---------------------------------------------------------------- arena */

struct ArenaBlock {
    ArenaBlock *next;
    size_t used;
    size_t cap;
    char data[1];
};

#define ARENA_BLOCK_MIN (64u * 1024u)
#define ARENA_ALIGN 16u

static size_t align_up(size_t n, size_t a) { return (n + a - 1) & ~(a - 1); }

Arena *arena_new(void) {
    Arena *a = (Arena *)yi_xcalloc(1, sizeof(Arena));
    return a;
}

static ArenaBlock *arena_new_block(size_t want) {
    size_t cap = want > ARENA_BLOCK_MIN ? want : ARENA_BLOCK_MIN;
    ArenaBlock *b = (ArenaBlock *)malloc(sizeof(ArenaBlock) + cap);
    if (!b) {
        fprintf(stderr, "fatal: out of memory (arena %llu bytes)\n", (unsigned long long)cap);
        exit(2);
    }
    b->next = NULL;
    b->used = 0;
    b->cap = cap;
    return b;
}

void *arena_alloc(Arena *a, size_t size) {
    if (size == 0) size = 1;
    size = align_up(size, ARENA_ALIGN);
    ArenaBlock *b = a->head;
    if (!b || b->used + size > b->cap) {
        /* 大于半个最小块：单独开一块（cap = max(size, MIN)，必然放得下） */
        if (size > ARENA_BLOCK_MIN / 2) {
            ArenaBlock *nb = arena_new_block(size);
            nb->used = size;
            nb->next = a->head;
            a->head = nb;
            a->total += size;
            return nb->data;
        }
        b = arena_new_block(ARENA_BLOCK_MIN);
        b->next = a->head;
        a->head = b;
    }
    void *p = b->data + b->used;
    b->used += size;
    a->total += size;
    return p;
}

void *arena_calloc(Arena *a, size_t count, size_t size) {
    size_t n = count * size;
    void *p = arena_alloc(a, n);
    memset(p, 0, n);
    return p;
}

char *arena_strdup(Arena *a, const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = (char *)arena_alloc(a, n + 1);
    memcpy(p, s, n + 1);
    return p;
}

char *arena_strndup(Arena *a, const char *s, size_t n) {
    char *p = (char *)arena_alloc(a, n + 1);
    memcpy(p, s, n);
    p[n] = '\0';
    return p;
}

char *arena_printf(Arena *a, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    va_list ap2;
    va_copy(ap2, ap);
    int n = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    char *p = (char *)arena_alloc(a, (size_t)n + 1);
    vsnprintf(p, (size_t)n + 1, fmt, ap2);
    va_end(ap2);
    return p;
}

void arena_free(Arena *a) {
    if (!a) return;
    ArenaBlock *b = a->head;
    while (b) {
        ArenaBlock *n = b->next;
        free(b);
        b = n;
    }
    free(a);
}

size_t arena_bytes(Arena *a) { return a ? a->total : 0; }

/* ------------------------------------------------------------- 动态数组 */

void vec_init(Vec *v, int32_t elem) {
    v->data = NULL;
    v->len = 0;
    v->cap = 0;
    v->elem = elem;
}

static void vec_grow(Vec *v, int32_t need) {
    if (need <= v->cap) return;
    int32_t cap = v->cap ? v->cap * 2 : 8;
    while (cap < need) cap *= 2;
    void *nd = realloc(v->data, (size_t)cap * (size_t)v->elem);
    if (!nd) {
        fprintf(stderr, "fatal: out of memory (vec %d x %d)\n", cap, v->elem);
        exit(2);
    }
    v->data = nd;
    v->cap = cap;
}

void *vec_push(Vec *v) {
    vec_grow(v, v->len + 1);
    void *p = (char *)v->data + (size_t)v->len * (size_t)v->elem;
    v->len++;
    return p;
}

void *vec_push_zero(Vec *v) {
    void *p = vec_push(v);
    memset(p, 0, (size_t)v->elem);
    return p;
}

void *vec_at(Vec *v, int32_t i) {
    if (i < 0 || i >= v->len) return NULL;
    return (char *)v->data + (size_t)i * (size_t)v->elem;
}

void vec_clear(Vec *v) { v->len = 0; }

void vec_free(Vec *v) {
    free(v->data);
    v->data = NULL;
    v->len = 0;
    v->cap = 0;
}

/* ------------------------------------------------------------ 字符串缓冲 */

void sb_init(StrBuf *sb) {
    sb->data = NULL;
    sb->len = 0;
    sb->cap = 0;
}

void sb_free(StrBuf *sb) {
    free(sb->data);
    sb->data = NULL;
    sb->len = 0;
    sb->cap = 0;
}

static void sb_reserve(StrBuf *sb, int32_t extra) {
    int32_t need = sb->len + extra + 1;
    if (need <= sb->cap) return;
    int32_t cap = sb->cap ? sb->cap * 2 : 64;
    while (cap < need) cap *= 2;
    char *nd = (char *)realloc(sb->data, (size_t)cap);
    if (!nd) {
        fprintf(stderr, "fatal: out of memory (strbuf)\n");
        exit(2);
    }
    sb->data = nd;
    sb->cap = cap;
}

void sb_putc(StrBuf *sb, char c) {
    sb_reserve(sb, 1);
    sb->data[sb->len++] = c;
    sb->data[sb->len] = '\0';
}

void sb_puts(StrBuf *sb, const char *s) {
    if (!s) return;
    size_t n = strlen(s);
    sb_reserve(sb, (int32_t)n);
    memcpy(sb->data + sb->len, s, n);
    sb->len += (int32_t)n;
    sb->data[sb->len] = '\0';
}

void sb_printf(StrBuf *sb, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    va_list ap2;
    va_copy(ap2, ap);
    int n = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (n <= 0) {
        va_end(ap2);
        return;
    }
    sb_reserve(sb, n);
    vsnprintf(sb->data + sb->len, (size_t)n + 1, fmt, ap2);
    sb->len += n;
    va_end(ap2);
}

char *sb_take(StrBuf *sb) {
    char *p = sb->data ? sb->data : yi_xstrdup("");
    sb->data = NULL;
    sb->len = 0;
    sb->cap = 0;
    return p;
}

/* ------------------------------------------------------- 字符串哈希表 */

static uint32_t hash_str(const char *s) {
    uint32_t h = 2166136261u;
    while (*s) {
        h ^= (uint32_t)(unsigned char)*s++;
        h *= 16777619u;
    }
    return h;
}

void map_init(Map *m) {
    m->entries = NULL;
    m->cap = 0;
    m->count = 0;
}

void map_free(Map *m) {
    free(m->entries);
    m->entries = NULL;
    m->cap = 0;
    m->count = 0;
}

static void map_grow(Map *m, int32_t want) {
    int32_t cap = m->cap ? m->cap : 16;
    while (cap * 3 / 4 < want) cap *= 2;
    if (cap == m->cap) return;
    MapEntry *ne = (MapEntry *)calloc((size_t)cap, sizeof(MapEntry));
    if (!ne) {
        fprintf(stderr, "fatal: out of memory (map)\n");
        exit(2);
    }
    MapEntry *oe = m->entries;
    int32_t oc = m->cap;
    m->entries = ne;
    m->cap = cap;
    m->count = 0;
    for (int32_t i = 0; i < oc; i++) {
        if (oe[i].used) map_set(m, oe[i].key, oe[i].value);
    }
    free(oe);
}

void map_set(Map *m, const char *key, void *value) {
    if (!key) return;
    if (!m->cap || (m->count + 1) * 4 >= m->cap * 3) map_grow(m, m->count + 1);
    uint32_t h = hash_str(key);
    int32_t mask = m->cap - 1;
    int32_t i = (int32_t)(h & (uint32_t)mask);
    for (;;) {
        MapEntry *e = &m->entries[i];
        if (!e->used) {
            e->used = true;
            e->key = key;
            e->value = value;
            e->hash = h;
            m->count++;
            return;
        }
        if (e->hash == h && strcmp(e->key, key) == 0) {
            e->value = value;
            return;
        }
        i = (i + 1) & mask;
    }
}

void *map_get(Map *m, const char *key) {
    if (!m->cap || !key) return NULL;
    uint32_t h = hash_str(key);
    int32_t mask = m->cap - 1;
    int32_t i = (int32_t)(h & (uint32_t)mask);
    for (;;) {
        MapEntry *e = &m->entries[i];
        if (!e->used) return NULL;
        if (e->hash == h && strcmp(e->key, key) == 0) return e->value;
        i = (i + 1) & mask;
    }
}

bool map_has(Map *m, const char *key) {
    if (!m->cap || !key) return false;
    uint32_t h = hash_str(key);
    int32_t mask = m->cap - 1;
    int32_t i = (int32_t)(h & (uint32_t)mask);
    for (;;) {
        MapEntry *e = &m->entries[i];
        if (!e->used) return false;
        if (e->hash == h && strcmp(e->key, key) == 0) return true;
        i = (i + 1) & mask;
    }
}

int32_t map_next(Map *m, int32_t idx) {
    for (int32_t i = idx; i < m->cap; i++) {
        if (m->entries[i].used) return i;
    }
    return -1;
}

/* ---------------------------------------------------------------- 诊断 */

SourceFile *source_from_mem(Arena *a, const char *path, const char *src) {
    SourceFile *sf = (SourceFile *)arena_calloc(a, 1, sizeof(SourceFile));
    sf->path = arena_strdup(a, path ? path : "<input>");
    size_t n = strlen(src);
    char *copy = (char *)arena_alloc(a, n + 1);
    memcpy(copy, src, n + 1);
    sf->src = copy;

    Vec lines;
    vec_init(&lines, sizeof(const char *));
    *(const char **)vec_push(&lines) = copy;
    for (size_t i = 0; i < n; i++) {
        if (copy[i] == '\n') {
            *(const char **)vec_push(&lines) = copy + i + 1;
        }
    }
    sf->line_count = lines.len;
    sf->lines = (const char **)arena_alloc(a, (size_t)lines.len * sizeof(char *));
    memcpy(sf->lines, lines.data, (size_t)lines.len * sizeof(char *));
    vec_free(&lines);
    return sf;
}

SourceFile *source_load(Arena *a, const char *path) {
    size_t n = 0;
    char *src = yi_read_file_all(path, &n);
    if (!src) return NULL;
    SourceFile *sf = source_from_mem(a, path, src);
    free(src);
    return sf;
}

/* 多文件合并：每个文件前插入一行注释作为分隔，记录起始行便于诊断定位 */
SourceFile *source_load_multi(Arena *a, const char *const *paths, int32_t count) {
    if (count <= 0) return NULL;
    if (count == 1) return source_load(a, paths[0]);

    StrBuf sb;
    sb_init(&sb);
    SourceSeg *segs = (SourceSeg *)yi_xcalloc((size_t)count, sizeof(SourceSeg));
    int32_t line = 1;
    bool missing = false;
    for (int32_t i = 0; i < count; i++) {
        size_t n = 0;
        char *text = yi_read_file_all(paths[i], &n);
        if (!text) {
            missing = true;
            continue;
        }
        sb_printf(&sb, "// >>> %s\n", paths[i]);
        line++;
        segs[i].start_line = line;
        segs[i].path = arena_strdup(a, paths[i]);
        sb_puts(&sb, text);
        for (size_t k = 0; k < n; k++) {
            if (text[k] == '\n') line++;
        }
        if (n == 0 || text[n - 1] != '\n') {
            sb_putc(&sb, '\n');
            line++;
        }
        free(text);
    }
    if (missing) {
        sb_free(&sb);
        free(segs);
        return NULL;
    }
    char *joined = sb_take(&sb);
    SourceFile *sf = source_from_mem(a, paths[0], joined);
    free(joined);
    sf->segs = segs;
    sf->seg_count = count;
    return sf;
}

/* 把合并单元中的行号映射回原始文件；返回 NULL 表示无映射 */
const char *source_line_origin(SourceFile *sf, int32_t line, int32_t *local_line) {
    if (!sf || !sf->segs || sf->seg_count <= 0) return NULL;
    int32_t best = -1;
    for (int32_t i = 0; i < sf->seg_count; i++) {
        if (sf->segs[i].start_line <= line) best = i;
        else break;
    }
    if (best < 0) return NULL;
    if (local_line) *local_line = line - sf->segs[best].start_line + 1;
    return sf->segs[best].path;
}

static void diag_vprint(Diag *d, SourceFile *sf, int32_t line, int32_t col, const char *kind,
                        const char *code, const char *fmt, va_list ap) {
    fflush(stdout);
    const char *c_kind = "";
    const char *c_off = "";
    if (d->color) {
        c_kind = strcmp(kind, "error") == 0 ? "\x1b[1;31m" : "\x1b[1;33m";
        c_off = "\x1b[0m";
    }
    const char *shown_path = sf ? sf->path : NULL;
    int32_t shown_line = line;
    if (sf) {
        int32_t local = line;
        const char *origin = source_line_origin(sf, line, &local);
        if (origin) {
            shown_path = origin;
            shown_line = local;
        }
    }
    if (sf) {
        fprintf(stderr, "%s:%d:%d: %s%s%s[%s]%s: ", shown_path, shown_line, col, c_kind, kind,
                c_off, code, c_off);
    } else {
        fprintf(stderr, "%s%s%s[%s]%s: ", c_kind, kind, c_off, code, c_off);
    }
    vfprintf(stderr, fmt, ap);
    fprintf(stderr, "\n");
    if (sf && line >= 1 && line <= sf->line_count) {
        const char *text = sf->lines[line - 1];
        int32_t tlen = 0;
        while (text[tlen] && text[tlen] != '\n') tlen++;
        fprintf(stderr, "  %4d | %.*s\n", shown_line, tlen, text);
        fprintf(stderr, "       | ");
        for (int32_t i = 1; i < col && i - 1 < tlen; i++) {
            fputc(text[i - 1] == '\t' ? '\t' : ' ', stderr);
        }
        fprintf(stderr, "%s^\n", d->color ? "\x1b[1;32m" : "");
        if (d->color) fprintf(stderr, "\x1b[0m");
    }
}

void diag_error(Diag *d, SourceFile *sf, int32_t line, int32_t col, const char *code,
                const char *fmt, ...) {
    d->errors++;
    va_list ap;
    va_start(ap, fmt);
    diag_vprint(d, sf, line, col, "error", code, fmt, ap);
    va_end(ap);
}

void diag_warn(Diag *d, SourceFile *sf, int32_t line, int32_t col, const char *code,
               const char *fmt, ...) {
    d->warnings++;
    va_list ap;
    va_start(ap, fmt);
    diag_vprint(d, sf, line, col, "warning", code, fmt, ap);
    va_end(ap);
}

void diag_error_nosrc(Diag *d, const char *code, const char *fmt, ...) {
    d->errors++;
    va_list ap;
    va_start(ap, fmt);
    diag_vprint(d, NULL, 0, 0, "error", code, fmt, ap);
    va_end(ap);
}

/* ---------------------------------------------------------------- 工具 */

void *yi_xmalloc(size_t n) {
    void *p = malloc(n ? n : 1);
    if (!p) {
        fprintf(stderr, "fatal: out of memory (%llu bytes)\n", (unsigned long long)n);
        exit(2);
    }
    return p;
}

void *yi_xcalloc(size_t c, size_t n) {
    void *p = calloc(c ? c : 1, n ? n : 1);
    if (!p) {
        fprintf(stderr, "fatal: out of memory\n");
        exit(2);
    }
    return p;
}

char *yi_xstrdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = (char *)yi_xmalloc(n + 1);
    memcpy(p, s, n + 1);
    return p;
}

bool yi_path_exists(const char *path) {
    FILE *f = fopen(path, "rb");
    if (f) {
        fclose(f);
        return true;
    }
    return false;
}

char *yi_read_file_all(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long n = ftell(f);
    if (n < 0) {
        fclose(f);
        return NULL;
    }
    if (fseek(f, 0, SEEK_SET) != 0) {
        fclose(f);
        return NULL;
    }
    char *buf = (char *)yi_xmalloc((size_t)n + 1);
    size_t got = fread(buf, 1, (size_t)n, f);
    fclose(f);
    buf[got] = '\0';
    if (out_len) *out_len = got;
    return buf;
}

char *yi_path_dir(const char *path) {
    const char *p1 = strrchr(path, '/');
    const char *p2 = strrchr(path, '\\');
    const char *p = p1 > p2 ? p1 : p2;
    size_t n = p ? (size_t)(p - path) : 0;
    char *out = (char *)yi_xmalloc(n + 1);
    memcpy(out, path, n);
    out[n] = '\0';
    return out;
}

char *yi_path_join(const char *a, const char *b) {
    size_t na = strlen(a);
    size_t nb = strlen(b);
    bool need_sep = na > 0 && a[na - 1] != '/' && a[na - 1] != '\\';
    char *out = (char *)yi_xmalloc(na + nb + 2);
    memcpy(out, a, na);
    size_t k = na;
    if (need_sep) out[k++] = '/';
    memcpy(out + k, b, nb);
    out[k + nb] = '\0';
    return out;
}

int64_t yi_now_ms(void) {
#ifdef _WIN32
    return (int64_t)GetTickCount();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

char *yi_exe_dir(void) {
#ifdef _WIN32
    char buf[MAX_PATH];
    DWORD n = GetModuleFileNameA(NULL, buf, MAX_PATH);
    if (n == 0) return yi_xstrdup(".");
    buf[n] = '\0';
    return yi_path_dir(buf);
#else
    char buf[4096];
    ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
    if (n <= 0) return yi_xstrdup(".");
    buf[n] = '\0';
    return yi_path_dir(buf);
#endif
}
