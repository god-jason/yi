/*
 * 语义分析（一）：类型系统、作用域、内建类型与函数、类/结构体/枚举/接口布局、
 * 泛型单态化（AST 克隆 + 类型替换）
 */
#include "sema.h"

#include <ctype.h>

static void sema_error(Sema *S, Node *n, const char *code, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    char buf[512];
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    diag_error(S->diag, S->sf, n ? n->line : 0, n ? n->col : 0, code, "%s", buf);
}

/* ============================================================ 类型构造 */

Type *ty_new(Sema *S, TypeKind kind) {
    Type *t = (Type *)arena_calloc(S->a, 1, sizeof(Type));
    t->kind = kind;
    return t;
}

Type *ty_prim(Sema *S, TypeKind kind, int32_t width, bool is_unsigned, const char *name) {
    Type *t = ty_new(S, kind);
    t->width = width;
    t->is_unsigned = is_unsigned;
    t->name = name;
    return t;
}

Type *ty_ptr(Sema *S, Type *elem) {
    Type *t = ty_new(S, TY_PTR);
    t->elem = elem;
    char buf[128];
    snprintf(buf, sizeof(buf), "Ptr<%s>", elem ? type_display(elem) : "void");
    t->name = arena_strdup(S->a, buf);
    return t;
}

Type *ty_fixed_array(Sema *S, Type *elem, int64_t count) {
    Type *t = ty_new(S, TY_FIXED_ARRAY);
    t->elem = elem;
    t->count = count;
    char buf[128];
    snprintf(buf, sizeof(buf), "%s[%lld]", elem ? type_display(elem) : "void", (long long)count);
    t->name = arena_strdup(S->a, buf);
    return t;
}

Type *ty_class(Sema *S, ClassInfo *ci) {
    Type *t = ty_new(S, ci->is_struct ? TY_STRUCT : ci->is_iface ? TY_IFACE : TY_CLASS);
    t->cls = ci;
    t->name = ci->name;
    return t;
}

bool type_is_numeric(Type *t) {
    if (!t) return false;
    return t->kind == TY_INT || t->kind == TY_FLOAT || t->kind == TY_ENUM;
}

bool type_is_integer(Type *t) {
    if (!t) return false;
    return t->kind == TY_INT || t->kind == TY_ENUM || t->kind == TY_BOOL;
}

bool type_is_float(Type *t) { return t && t->kind == TY_FLOAT; }

bool type_is_object(Type *t) {
    if (!t) return false;
    switch (t->kind) {
        case TY_STRING:
        case TY_BYTES:
        case TY_CLASS:
        case TY_IFACE: return true;
        default: return false;
    }
}

bool type_is_aggregate(Type *t) {
    if (!t) return false;
    switch (t->kind) {
        case TY_STRUCT:
        case TY_FIXED_ARRAY:
        case TY_ANY: return true;
        default: return false;
    }
}

bool type_is_nilable(Type *t) {
    if (!t) return false;
    switch (t->kind) {
        case TY_CLASS:
        case TY_IFACE:
        case TY_PTR:
        case TY_STRING:
        case TY_BYTES:
        case TY_NIL: return true;
        default: return false;
    }
}

bool type_equal(Type *a, Type *b) {
    if (a == b) return true;
    if (!a || !b) return false;
    if (a->kind != b->kind) return false;
    switch (a->kind) {
        case TY_INT: return a->width == b->width && a->is_unsigned == b->is_unsigned;
        case TY_FLOAT: return a->width == b->width;
        case TY_PTR: return type_equal(a->elem, b->elem);
        case TY_FIXED_ARRAY: return a->count == b->count && type_equal(a->elem, b->elem);
        case TY_STRUCT:
        case TY_CLASS:
        case TY_IFACE:
        case TY_ENUM: return a->cls == b->cls;
        case TY_FUNC: {
            if (a->nparams != b->nparams) return false;
            for (int32_t i = 0; i < a->nparams; i++) {
                if (!type_equal(a->params[i], b->params[i])) return false;
            }
            return type_equal(a->ret, b->ret);
        }
        default: return true;
    }
}

int32_t type_align(Type *t) {
    if (!t) return 1;
    switch (t->kind) {
        case TY_VOID:
        case TY_NIL: return 1;
        case TY_BOOL: return 1;
        case TY_INT: return YI_MAX(1, t->width / 8);
        case TY_FLOAT: return YI_MAX(4, t->width / 8);
        case TY_ENUM: return 4;
        case TY_STRING:
        case TY_BYTES:
        case TY_PTR:
        case TY_CLASS:
        case TY_IFACE:
        case TY_FUNC: return 8;
        case TY_FIXED_ARRAY:
        case TY_STRUCT: {
            int32_t a = 1;
            if (t->kind == TY_STRUCT && t->cls) a = YI_MAX(1, t->cls->align);
            else if (t->elem) a = type_align(t->elem);
            return YI_MAX(1, a);
        }
        case TY_ANY: return 8;
        default: return 8;
    }
}

int32_t type_size(Type *t) {
    if (!t) return 1;
    switch (t->kind) {
        case TY_VOID:
        case TY_NIL: return 1;
        case TY_BOOL: return 1;
        case TY_INT: return YI_MAX(1, t->width / 8);
        case TY_FLOAT: return YI_MAX(4, t->width / 8);
        case TY_ENUM: return t->cls && t->cls->decl && t->cls->decl->b ? 4 : 4;
        case TY_STRING:
        case TY_BYTES:
        case TY_PTR:
        case TY_CLASS:
        case TY_IFACE:
        case TY_FUNC: return 8;
        case TY_ANY: return 16;
        case TY_FIXED_ARRAY: return (int32_t)(type_size(t->elem) * (t->count ? t->count : 0));
        case TY_STRUCT: return t->cls ? t->cls->size : 8;
        default: return 8;
    }
}

const char *type_display(Type *t) {
    if (!t) return "<null>";
    if (t->name) return t->name;
    switch (t->kind) {
        case TY_VOID: return "void";
        case TY_NIL: return "nil";
        case TY_BOOL: return "bool";
        case TY_ANY: return "any";
        case TY_STRING: return "string";
        default: return "?";
    }
}

/* 类型修饰编码：用于函数重载符号 */
static void type_code(Type *t, StrBuf *sb) {
    if (!t) {
        sb_puts(sb, "v");
        return;
    }
    switch (t->kind) {
        case TY_VOID: sb_puts(sb, "v"); break;
        case TY_NIL: sb_puts(sb, "n"); break;
        case TY_BOOL: sb_puts(sb, "b"); break;
        case TY_INT:
            sb_printf(sb, "%c%d", t->is_unsigned ? 'u' : 'i', t->width);
            break;
        case TY_FLOAT: sb_printf(sb, "f%d", t->width); break;
        case TY_STRING: sb_puts(sb, "s"); break;
        case TY_BYTES: sb_puts(sb, "y"); break;
        case TY_ANY: sb_puts(sb, "a"); break;
        case TY_PTR:
            sb_puts(sb, "p");
            type_code(t->elem, sb);
            break;
        case TY_FIXED_ARRAY:
            sb_printf(sb, "A%lld", (long long)t->count);
            type_code(t->elem, sb);
            break;
        case TY_STRUCT:
        case TY_CLASS:
        case TY_IFACE:
        case TY_ENUM:
            sb_printf(sb, "c%s", t->cls ? t->cls->mangled : "?");
            break;
        case TY_FUNC: sb_puts(sb, "fn"); break;
        case TY_TYPE_PARAM: sb_puts(sb, "T"); break;
        default: sb_puts(sb, "x"); break;
    }
}

const char *sema_type_code(Sema *S, Type *t) {
    StrBuf sb;
    sb_init(&sb);
    type_code(t, &sb);
    char *s = sb_take(&sb);
    const char *r = arena_strdup(S->a, s);
    free(s);
    return r;
}

/* 符号名净化：把非字母数字替换为下划线 */
static const char *sanitize(Sema *S, const char *s) {
    size_t n = strlen(s);
    char *buf = (char *)arena_alloc(S->a, n + 1);
    for (size_t i = 0; i < n; i++) {
        char c = s[i];
        buf[i] = (isalnum((unsigned char)c) || c == '_') ? c : '_';
    }
    buf[n] = '\0';
    return buf;
}

const char *sema_sym_sanitize(Sema *S, const char *s) { return sanitize(S, s); }

const char *sema_func_symbol(Sema *S, Node *decl) {
    if (decl->str && (decl->flags & NF_EXTERN)) return decl->str;
    if (decl->flags & NF_EXPORT) return decl->name;
    StrBuf sb;
    sb_init(&sb);
    if (decl->flags & NF_INIT) {
        sb_printf(&sb, "_YI_M_%s_init", sanitize(S, S->cur_class ? S->cur_class->name : "?"));
    } else if (S->cur_class) {
        sb_printf(&sb, "_YI_M_%s_%s", sanitize(S, S->cur_class->name), decl->name);
    } else {
        sb_printf(&sb, "_YI_F_%s_%s", sanitize(S, S->module ? S->module : "m"), decl->name);
        /* stage-0 把多个源文件拼成一个编译单元，模块名只有一个；
         * 不同文件里同签名的顶层函数（例如各后端的 init()）会撞符号。
         * 用声明行号做后缀保证唯一（泛型实例名里已含 '$'，保持原样）。 */
        if (!decl->name || !strchr(decl->name, '$')) sb_printf(&sb, "_L%d", decl->line);
        if (decl->flags & NF_EXTERN) {
            /* 外部符号保持原名 */
        } else {
            for (Node *p = decl->a; p; p = p->next) {
                Type *pt = (Type *)p->type;
                sb_putc(&sb, '_');
                type_code(pt, &sb);
            }
        }
    }
    char *raw = sb_take(&sb);
    const char *r = arena_strdup(S->a, raw);
    free(raw);
    return r;
}

const char *sema_method_symbol(Sema *S, ClassInfo *ci, Node *m) {
    if (m->flags & NF_EXPORT) return m->name;
    const char *cls = ci ? ci->mangled : "?";
    if (m->flags & NF_INIT) {
        StrBuf sb;
        sb_init(&sb);
        sb_printf(&sb, "_YI_M_%s_init", cls);
        for (Node *p = m->a; p; p = p->next) {
            sb_putc(&sb, '_');
            Type *pt = (Type *)p->type;
            if (pt) {
                StrBuf t;
                sb_init(&t);
                type_code(pt, &t);
                char *raw = sb_take(&t);
                sb_puts(&sb, raw);
                free(raw);
            }
        }
        char *raw = sb_take(&sb);
        const char *r = arena_strdup(S->a, raw);
        free(raw);
        return r;
    }
    if (m->flags & NF_GET) return arena_printf(S->a, "_YI_M_%s_get_%s", cls, m->name);
    if (m->flags & NF_SET) return arena_printf(S->a, "_YI_M_%s_set_%s", cls, m->name);
    return arena_printf(S->a, "_YI_M_%s_%s", cls, m->name);
}

const char *sema_dtor_symbol(Sema *S, ClassInfo *ci) {
    return arena_printf(S->a, "_YI_D_%s", ci->mangled);
}

/* ============================================================ 作用域 */

static Scope *scope_new(Sema *S, Scope *parent, Node *owner) {
    Scope *sc = (Scope *)arena_calloc(S->a, 1, sizeof(Scope));
    map_init(&sc->names);
    sc->parent = parent;
    sc->owner = owner;
    return sc;
}

void sema_scope_enter(Sema *S, Node *owner) {
    S->cur_scope = scope_new(S, S->cur_scope, owner);
}

void sema_scope_leave(Sema *S) {
    if (S->cur_scope && S->cur_scope->parent) S->cur_scope = S->cur_scope->parent;
}

Sym *sema_lookup(Sema *S, Scope *sc, const char *name) {
    (void)S;
    for (Scope *p = sc ? sc : NULL; p; p = p->parent) {
        Sym *s = (Sym *)map_get(&p->names, name);
        if (s) return s;
    }
    return NULL;
}

static Sym *sym_new(Sema *S, const char *name, SymKind kind) {
    Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
    s->name = name;
    s->kind = kind;
    return s;
}

static void scope_define(Sema *S, Scope *sc, Sym *s) {
    if (!sc) sc = S->global;
    map_set(&sc->names, s->name, s);
}

void sema_define_local(Sema *S, Sym *s) { scope_define(S, S->cur_scope, s); }

/* 为局部变量分配栈槽，返回相对 rbp 的负偏移 */
int32_t sema_alloc_slot(Sema *S, int32_t size, int32_t align) {
    if (align < 1) align = 1;
    if (align > 16) align = 16;
    int32_t off = S->frame_bytes;
    off = (off + align - 1) / align * align;
    off += size;
    S->frame_bytes = off;
    return -off;
}

/* ============================================================ 内建类型 */

static void def_type(Sema *S, const char *name, Type *t) {
    Sym *s = sym_new(S, name, SYM_ALIAS);
    s->type = t;
    s->is_const = true;
    scope_define(S, S->global, s);
}

static ClassInfo *builtin_class(Sema *S, const char *name, BuiltinClass bi) {
    ClassInfo *ci = (ClassInfo *)arena_calloc(S->a, 1, sizeof(ClassInfo));
    ci->name = name;
    ci->mangled = sanitize(S, name);
    ci->is_builtin = true;
    ci->resolved = true;
    ci->builtin = bi;
    ci->size = 24;
    ci->align = 8;
    ci->type = ty_class(S, ci);
    ci->type->name = name;
    vec_init(&ci->fields, sizeof(FieldInfo *));
    vec_init(&ci->methods, sizeof(MethodInfo *));
    vec_init(&ci->statics, sizeof(FieldInfo *));
    vec_init(&ci->ifaces, sizeof(ClassInfo *));
    vec_init(&ci->iface_ids, sizeof(int32_t));
    vec_init(&ci->methods_flat, sizeof(MethodInfo *));
    Sym *s = sym_new(S, name, SYM_CLASS);
    s->type = ci->type;
    s->info = ci;
    scope_define(S, S->global, s);
    *(ClassInfo **)vec_push(&S->classes) = ci;
    return ci;
}

/* 内建函数注册：name -> C 符号 + 签名字符串 */
static void def_builtin_fn(Sema *S, const char *name, const char *cname, Type *ret,
                           const char **param_codes, int32_t nparams) {
    Type *ft = ty_new(S, TY_FUNC);
    ft->params = (Type **)arena_alloc(S->a, sizeof(Type *) * (size_t)(nparams ? nparams : 1));
    ft->nparams = nparams;
    ft->ret = ret;
    for (int32_t i = 0; i < nparams; i++) {
        const char *c = param_codes[i];
        switch (c[0]) {
            case 'i': ft->params[i] = S->t_i64; break;
            case 'I': ft->params[i] = S->t_i32; break;
            case 'u': ft->params[i] = S->t_u64; break;
            case 'f': ft->params[i] = S->t_f64; break;
            case 'b': ft->params[i] = S->t_bool; break;
            case 's': ft->params[i] = S->t_string; break;
            case 'a': ft->params[i] = S->t_any; break;
            case 'p': ft->params[i] = ty_ptr(S, S->t_void); break;
            case 'o': ft->params[i] = S->t_any; break;
            case 'R': {
                Sym *bs = sema_lookup(S, S->global, "Buffer");
                ft->params[i] = bs && bs->type ? bs->type : S->t_any;
                break;
            }
            default: ft->params[i] = S->t_i64; break;
        }
    }
    Sym *s = sym_new(S, name, SYM_BUILTIN);
    s->type = ft;
    BuiltinFn *bf = (BuiltinFn *)arena_calloc(S->a, 1, sizeof(BuiltinFn));
    bf->cname = cname;
    bf->type = ft;
    bf->nparams = nparams;
    s->info = bf;
    scope_define(S, S->global, s);
}

/* 内建方法表 */
typedef struct BMethod {
    BuiltinClass recv;
    const char *name;
    const char *cname;
    const char *ret;     /* 返回类型码 */
    const char *p0, *p1, *p2;
    int32_t nparams;
} BMethod;

static Type *type_from_code(Sema *S, const char *c) {
    if (!c) return S->t_void;
    switch (c[0]) {
        case 'i': return S->t_i64;
        case 'I': return S->t_i32;
        case 'u': return S->t_u64;
        case 'U': return S->t_u8;
        case 'f': return S->t_f64;
        case 'b': return S->t_bool;
        case 's': return S->t_string;
        case 'a': return S->t_any;
        case 'v': return S->t_void;
        case 'p': return ty_ptr(S, S->t_void);
        case 'A': return S->t_any;   /* 数组实参（any 视图） */
        case 'B': return S->t_any;
        /* 'V' = byte[]（新型语言的原生字节数组）：stage-0 用 Vector<uint8> 表示 */
        case 'V': return sema_array_type(S, S->t_u8);
        /* 'R' = Buffer 内建类：不装箱，按原始对象指针传递 */
        case 'R': {
            Sym *bs = sema_lookup(S, S->global, "Buffer");
            return bs && bs->type ? bs->type : S->t_any;
        }
        default: return S->t_i64;
    }
}

static const BMethod kBMethods[] = {
    /* Vector */
    {BI_ARRAY, "add", "yi_array_add", "v", "a", NULL, NULL, 1},
    {BI_ARRAY, "get", "yi_array_get_box", "a", "i", NULL, NULL, 1},
    {BI_ARRAY, "set", "yi_array_set", "v", "i", "a", NULL, 2},
    {BI_ARRAY, "remove", "yi_array_remove", "v", "i", NULL, NULL, 1},
    {BI_ARRAY, "insert", "yi_array_insert", "v", "i", "a", NULL, 2},
    {BI_ARRAY, "clear", "yi_array_clear", "v", NULL, NULL, NULL, 0},
    {BI_ARRAY, "contains", "yi_array_contains", "b", "a", NULL, NULL, 1},
    {BI_ARRAY, "indexOf", "yi_array_index_of", "i", "a", NULL, NULL, 1},
    {BI_ARRAY, "length", "yi_array_len", "i", NULL, NULL, NULL, 0},
    {BI_ARRAY, "capacity", "yi_array_len", "i", NULL, NULL, NULL, 0},
    {BI_ARRAY, "releaseAll", "yi_array_release_all", "v", NULL, NULL, NULL, 0},
    /* Map */
    {BI_MAP, "get", "yi_map_get_box", "a", "a", NULL, NULL, 1},
    {BI_MAP, "set", "yi_map_set", "v", "a", "a", NULL, 2},
    {BI_MAP, "has", "yi_map_has", "b", "a", NULL, NULL, 1},
    {BI_MAP, "delete", "yi_map_delete", "v", "a", NULL, NULL, 1},
    {BI_MAP, "clear", "yi_map_clear", "v", NULL, NULL, NULL, 0},
    {BI_MAP, "size", "yi_map_len", "i", NULL, NULL, NULL, 0},
    {BI_MAP, "keys", "yi_map_keys", "a", NULL, NULL, NULL, 0},
    {BI_MAP, "values", "yi_map_values", "a", NULL, NULL, NULL, 0},
    {BI_MAP, "releaseAll", "yi_map_release_all", "v", NULL, NULL, NULL, 0},
    /* List */
    {BI_LIST, "add", "yi_array_add", "v", "a", NULL, NULL, 1},
    {BI_LIST, "get", "yi_array_get_box", "a", "i", NULL, NULL, 1},
    {BI_LIST, "insert", "yi_array_insert", "v", "i", "a", NULL, 2},
    {BI_LIST, "remove", "yi_array_remove", "v", "i", NULL, NULL, 1},
    {BI_LIST, "first", "yi_array_first", "a", NULL, NULL, NULL, 0},
    {BI_LIST, "last", "yi_array_last", "a", NULL, NULL, NULL, 0},
    {BI_LIST, "contains", "yi_array_contains", "b", "a", NULL, NULL, 1},
    {BI_LIST, "clear", "yi_array_clear", "v", NULL, NULL, NULL, 0},
    {BI_LIST, "size", "yi_array_len", "i", NULL, NULL, NULL, 0},
    /* Set */
    {BI_SET, "add", "yi_set_add", "v", "a", NULL, NULL, 1},
    {BI_SET, "remove", "yi_set_remove", "v", "a", NULL, NULL, 1},
    {BI_SET, "has", "yi_set_has", "b", "a", NULL, NULL, 1},
    {BI_SET, "clear", "yi_set_clear", "v", NULL, NULL, NULL, 0},
    {BI_SET, "size", "yi_set_len", "i", NULL, NULL, NULL, 0},
    {BI_SET, "values", "yi_set_values", "a", NULL, NULL, NULL, 0},
    /* Buffer */
    {BI_BUFFER, "writeUint8", "yi_buffer_write_u8", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "writeUint16", "yi_buffer_write_u16", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "writeUint32", "yi_buffer_write_u32", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "readUint8", "yi_buffer_read_u8", "i", NULL, NULL, NULL, 0},
    {BI_BUFFER, "readUint16", "yi_buffer_read_u16", "i", NULL, NULL, NULL, 0},
    {BI_BUFFER, "readUint32", "yi_buffer_read_u32", "i", NULL, NULL, NULL, 0},
    {BI_BUFFER, "getUint8", "yi_buffer_get_u8", "i", "i", NULL, NULL, 1},
    {BI_BUFFER, "setUint8", "yi_buffer_set_u8", "v", "i", "i", NULL, 2},
    {BI_BUFFER, "getUint16", "yi_buffer_get_u16", "i", "i", NULL, NULL, 1},
    {BI_BUFFER, "setUint16", "yi_buffer_set_u16", "v", "i", "i", NULL, 2},
    {BI_BUFFER, "getUint32", "yi_buffer_get_u32", "i", "i", NULL, NULL, 1},
    {BI_BUFFER, "setUint32", "yi_buffer_set_u32", "v", "i", "i", NULL, 2},
    {BI_BUFFER, "clear", "yi_buffer_clear", "v", NULL, NULL, NULL, 0},
    {BI_BUFFER, "resize", "yi_buffer_resize", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "length", "yi_buffer_len", "i", NULL, NULL, NULL, 0},
    {BI_BUFFER, "capacity", "yi_buffer_len", "i", NULL, NULL, NULL, 0},
    /* 64 位与块操作：自研汇编器 / 链接器写 COFF、PE 用 */
    {BI_BUFFER, "writeUint64", "yi_buffer_write_u64", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "writeUint16LE", "yi_buffer_write_u16le", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "writeUint32LE", "yi_buffer_write_u32le", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "writeUint64LE", "yi_buffer_write_u64le", "v", "i", NULL, NULL, 1},
    {BI_BUFFER, "getUint64", "yi_buffer_get_u64", "i", "i", NULL, NULL, 1},
    {BI_BUFFER, "setUint64", "yi_buffer_set_u64", "v", "i", "i", NULL, 2},
    {BI_BUFFER, "appendBytes", "yi_buffer_append_bytes", "v", "R", "i", "i", 3},
    {BI_BUFFER, "textAt", "yi_buffer_text_at", "s", "i", "i", NULL, 2},
    /* 文本/字节级追加与整体取出（TextSink、后端合并代码段用） */
    {BI_BUFFER, "text", "yi_buffer_text", "s", NULL, NULL, NULL, 0},
    {BI_BUFFER, "writeString", "yi_buffer_write_string", "v", "s", NULL, NULL, 1},
    {BI_BUFFER, "writeBytes", "yi_buffer_write_bytes", "v", "V", NULL, NULL, 1},
    {BI_BUFFER, "bytes", "yi_buffer_bytes", "V", NULL, NULL, NULL, 0},
    /* File */
    {BI_FILE, "readAll", "yi_file_read_all", "s", NULL, NULL, NULL, 0},
    {BI_FILE, "writeAll", "yi_file_write_all", "v", "s", NULL, NULL, 1},
    {BI_FILE, "close", "yi_file_close", "v", NULL, NULL, NULL, 0},
    /* 新一代编译器的 fs.File 实例接口（source_file / text_sink 使用） */
    {BI_FILE, "readText", "yi_file_read_all", "s", NULL, NULL, NULL, 0},
    {BI_FILE, "writeText", "yi_file_write_all", "v", "s", NULL, NULL, 1},
    {BI_FILE, "isOpen", "yi_file_is_open", "b", NULL, NULL, NULL, 0},
    /* 内建方法结束 */
    {BI_NONE, NULL, NULL, NULL, NULL, NULL, NULL, 0},
};

BuiltinFn *sema_find_builtin_method(Sema *S, Type *recv, const char *name) {
    BuiltinClass bi = BI_NONE;
    if (recv && recv->cls) bi = recv->cls->builtin;
    if (bi == BI_NONE) return NULL;
    for (int32_t i = 0; kBMethods[i].name; i++) {
        const BMethod *m = &kBMethods[i];
        if (m->recv != bi || strcmp(m->name, name) != 0) continue;
        BuiltinFn *bf = (BuiltinFn *)arena_calloc(S->a, 1, sizeof(BuiltinFn));
        bf->cname = m->cname;
        bf->nparams = m->nparams;
        bf->self = recv;
        Type *ft = ty_new(S, TY_FUNC);
        ft->nparams = m->nparams + 1;
        ft->params = (Type **)arena_alloc(S->a, sizeof(Type *) * (size_t)ft->nparams);
        ft->params[0] = recv;
        const char *codes[3] = {m->p0, m->p1, m->p2};
        for (int32_t k = 0; k < m->nparams; k++) {
            ft->params[k + 1] = type_from_code(S, codes[k]);
        }
        ft->ret = type_from_code(S, m->ret);
        bf->type = ft;
        return bf;
    }
    return NULL;
}

/* string 方法（不通过 BuiltinClass，直接用 TY_STRING） */
static BuiltinFn *make_string_method(Sema *S, const char *name, const char *cname, const char *ret,
                                     Type **params, int32_t np) {
    BuiltinFn *bf = (BuiltinFn *)arena_calloc(S->a, 1, sizeof(BuiltinFn));
    bf->cname = cname;
    bf->nparams = np;
    bf->self = S->t_string;
    Type *ft = ty_new(S, TY_FUNC);
    ft->nparams = np + 1;
    ft->params = (Type **)arena_alloc(S->a, sizeof(Type *) * (size_t)ft->nparams);
    ft->params[0] = S->t_string;
    for (int32_t k = 0; k < np; k++) ft->params[k + 1] = params[k];
    bf->type = ft;
    if (strcmp(cname, "yi_string_split") == 0) ft->ret = S->t_any;
    else ft->ret = type_from_code(S, ret);
    (void)name;
    return bf;
}

BuiltinFn *sema_find_string_method(Sema *S, const char *name) {
    Type *one_s[1];
    Type *two_i[2];
    Type *one_i[1];
    one_s[0] = S->t_string;
    two_i[0] = S->t_i64;
    two_i[1] = S->t_i64;
    one_i[0] = S->t_i64;
    if (strcmp(name, "length") == 0) return make_string_method(S, name, "yi_string_len", "i", NULL, 0);
    if (strcmp(name, "isEmpty") == 0)
        return make_string_method(S, name, "yi_string_is_empty", "b", NULL, 0);
    if (strcmp(name, "toString") == 0)
        return make_string_method(S, name, "yi_string_self", "s", NULL, 0);
    if (strcmp(name, "trim") == 0) return make_string_method(S, name, "yi_string_trim", "s", NULL, 0);
    if (strcmp(name, "toUpperCase") == 0)
        return make_string_method(S, name, "yi_string_upper", "s", NULL, 0);
    if (strcmp(name, "toLowerCase") == 0)
        return make_string_method(S, name, "yi_string_lower", "s", NULL, 0);
    if (strcmp(name, "toInt") == 0)
        return make_string_method(S, name, "yi_string_to_int", "i", NULL, 0);
    if (strcmp(name, "toFloat") == 0)
        return make_string_method(S, name, "yi_string_to_float", "f", NULL, 0);
    if (strcmp(name, "contains") == 0)
        return make_string_method(S, name, "yi_string_contains", "b", one_s, 1);
    if (strcmp(name, "startsWith") == 0)
        return make_string_method(S, name, "yi_string_starts_with", "b", one_s, 1);
    if (strcmp(name, "endsWith") == 0)
        return make_string_method(S, name, "yi_string_ends_with", "b", one_s, 1);
    if (strcmp(name, "indexOf") == 0)
        return make_string_method(S, name, "yi_string_index_of", "i", one_s, 1);
    if (strcmp(name, "split") == 0)
        return make_string_method(S, name, "yi_string_split", "a", one_s, 1);
    if (strcmp(name, "substring") == 0)
        return make_string_method(S, name, "yi_string_substring", "s", two_i, 2);
    if (strcmp(name, "replace") == 0) {
        Type *p[2] = {S->t_string, S->t_string};
        return make_string_method(S, name, "yi_string_replace", "s", p, 2);
    }
    if (strcmp(name, "charAt") == 0)
        return make_string_method(S, name, "yi_string_at", "s", one_i, 1);
    if (strcmp(name, "charCodeAt") == 0)
        return make_string_method(S, name, "yi_string_char_code_at", "i", one_i, 1);
    if (strcmp(name, "compareTo") == 0)
        return make_string_method(S, name, "yi_string_cmp", "i", one_s, 1);
    (void)one_i;
    return NULL;
}

/* ============================================================ sema_new */

/* 注册 Error 体系：作为普通类参与布局与描述符生成 */
static ClassInfo *def_error_class(Sema *S, const char *name, ClassInfo *parent) {
    ClassInfo *ci = (ClassInfo *)arena_calloc(S->a, 1, sizeof(ClassInfo));
    ci->name = name;
    ci->mangled = sanitize(S, name);
    ci->resolved = true;
    ci->parent = parent;
    ci->size = 48;
    ci->align = 8;
    vec_init(&ci->fields, sizeof(FieldInfo *));
    vec_init(&ci->methods, sizeof(MethodInfo *));
    vec_init(&ci->statics, sizeof(FieldInfo *));
    vec_init(&ci->ifaces, sizeof(ClassInfo *));
    vec_init(&ci->iface_ids, sizeof(int32_t));
    vec_init(&ci->methods_flat, sizeof(MethodInfo *));
    ci->type = ty_new(S, TY_CLASS);
    ci->type->cls = ci;
    ci->type->name = name;
    if (!parent) {
        struct {
            const char *name;
            int32_t offset;
            int32_t kind;   /* 0=int32 1=string 2=Error */
        } flds[3] = {{"code", 24, 0}, {"message", 32, 1}, {"cause", 40, 2}};
        for (int32_t i = 0; i < 3; i++) {
            FieldInfo *f = (FieldInfo *)arena_calloc(S->a, 1, sizeof(FieldInfo));
            f->name = flds[i].name;
            f->offset = flds[i].offset;
            f->type = flds[i].kind == 0 ? S->t_i32 : (flds[i].kind == 1 ? S->t_string : ci->type);
            *(FieldInfo **)vec_push(&ci->fields) = f;
        }
    } else {
        for (int32_t i = 0; i < parent->fields.len; i++) {
            *(FieldInfo **)vec_push(&ci->fields) = *(FieldInfo **)vec_at(&parent->fields, i);
        }
    }
    Sym *s = sym_new(S, name, SYM_CLASS);
    s->type = ci->type;
    s->info = ci;
    scope_define(S, S->global, s);
    *(ClassInfo **)vec_push(&S->classes) = ci;
    return ci;
}

bool sema_is_error_class(ClassInfo *ci) {
    for (ClassInfo *c = ci; c; c = c->parent) {
        if (c->name && strcmp(c->name, "Error") == 0) return true;
    }
    return false;
}

const char *sema_type_desc_label(Sema *S, ClassInfo *ci) {
    if (ci->is_builtin) {
        if (ci->builtin == BI_ARRAY || ci->builtin == BI_LIST || ci->builtin == BI_TASK)
            return "yi_array_type";
        if (ci->builtin == BI_MAP) return "yi_map_type";
        if (ci->builtin == BI_SET) return "yi_set_type";
        if (ci->builtin == BI_BUFFER) return "yi_buffer_type";
        if (ci->builtin == BI_FILE) return "yi_file_type";
    }
    return arena_printf(S->a, "_YI_T_%s", ci->mangled);
}

Sema *sema_new(Arena *a, SourceFile *sf, bool color) {
    Sema *S = (Sema *)arena_calloc(a, 1, sizeof(Sema));
    S->a = a;
    S->sf = sf;
    S->diag = (Diag *)yi_xcalloc(1, sizeof(Diag));
    S->diag->color = color;
    S->cur_scope = NULL;
    S->global = scope_new(S, NULL, NULL);
    vec_init(&S->classes, sizeof(ClassInfo *));
    vec_init(&S->funcs, sizeof(Node *));
    vec_init(&S->globals, sizeof(Node *));
    vec_init(&S->tests, sizeof(Node *));
    vec_init(&S->instanced, sizeof(Node *));
    vec_init(&S->tmp_strings, sizeof(const char *));
    map_init(&S->generic_cache);
    map_init(&S->iface_tabs);

    /* 模块名：源文件基名 */
    const char *base = sf->path ? sf->path : "main";
    const char *slash = strrchr(base, '/');
    if (!slash) slash = strrchr(base, '\\');
    if (slash) base = slash + 1;
    char buf[128];
    snprintf(buf, sizeof(buf), "%s", base);
    char *dot = strrchr(buf, '.');
    if (dot) *dot = '\0';
    S->module = arena_strdup(a, buf);

    S->t_err = ty_new(S, TY_ERR);
    S->t_err->name = "<error>";
    S->t_void = ty_prim(S, TY_VOID, 0, false, "void");
    S->t_nil = ty_new(S, TY_NIL);
    S->t_nil->name = "nil";
    S->t_bool = ty_prim(S, TY_BOOL, 8, true, "bool");
    S->t_string = ty_new(S, TY_STRING);
    S->t_string->name = "string";
    S->t_bytes = ty_new(S, TY_BYTES);
    S->t_bytes->name = "bytes";
    S->t_any = ty_new(S, TY_ANY);
    S->t_any->name = "any";
    S->t_i8 = ty_prim(S, TY_INT, 8, false, "int8");
    S->t_i16 = ty_prim(S, TY_INT, 16, false, "int16");
    S->t_i32 = ty_prim(S, TY_INT, 32, false, "int32");
    S->t_i64 = ty_prim(S, TY_INT, 64, false, "int64");
    S->t_u8 = ty_prim(S, TY_INT, 8, true, "uint8");
    S->t_u16 = ty_prim(S, TY_INT, 16, true, "uint16");
    S->t_u32 = ty_prim(S, TY_INT, 32, true, "uint32");
    S->t_u64 = ty_prim(S, TY_INT, 64, true, "uint64");
    S->t_f32 = ty_prim(S, TY_FLOAT, 32, false, "float32");
    S->t_f64 = ty_prim(S, TY_FLOAT, 64, false, "float64");
    S->t_isize = S->t_i64;
    /* int/uint 为目标字长（x86_64 -> 64 位） */
    S->t_int = ty_prim(S, TY_INT, 64, false, "int");
    S->t_uint = ty_prim(S, TY_INT, 64, true, "uint");

    def_type(S, "void", S->t_void);
    def_type(S, "nil", S->t_nil);
    def_type(S, "bool", S->t_bool);
    def_type(S, "string", S->t_string);
    def_type(S, "bytes", S->t_bytes);
    def_type(S, "any", S->t_any);
    def_type(S, "int8", S->t_i8);
    def_type(S, "int16", S->t_i16);
    def_type(S, "int32", S->t_i32);
    def_type(S, "int64", S->t_i64);
    def_type(S, "uint8", S->t_u8);
    def_type(S, "uint16", S->t_u16);
    def_type(S, "uint32", S->t_u32);
    def_type(S, "uint64", S->t_u64);
    def_type(S, "float32", S->t_f32);
    def_type(S, "float64", S->t_f64);
    def_type(S, "float", S->t_f64);
    def_type(S, "double", S->t_f64);
    def_type(S, "int", S->t_int);
    def_type(S, "uint", S->t_uint);
    def_type(S, "size_t", S->t_uint);
    /* 宽度别名：新一代编译器源码直接用 byte / isize 标注（与 modules/runtime 一致） */
    def_type(S, "byte", S->t_u8);
    def_type(S, "isize", S->t_i64);
    def_type(S, "intptr", S->t_i64);
    def_type(S, "uintptr", S->t_u64);

    /* 内建类 */
    builtin_class(S, "Vector", BI_ARRAY);
    builtin_class(S, "Map", BI_MAP);
    builtin_class(S, "List", BI_LIST);
    builtin_class(S, "Set", BI_SET);
    builtin_class(S, "Buffer", BI_BUFFER);
    builtin_class(S, "Task", BI_TASK);
    builtin_class(S, "File", BI_FILE);

    /* Error 体系（普通类，参与描述符与 is/as/catch 检查） */
    {
        ClassInfo *err = def_error_class(S, "Error", NULL);
        def_error_class(S, "RuntimeError", err);
        def_error_class(S, "TypeError", err);
        def_error_class(S, "RangeError", err);
        def_error_class(S, "OverflowError", err);
        def_error_class(S, "AssertionError", err);
        def_error_class(S, "IOError", err);
        def_error_class(S, "ParseError", err);
        def_error_class(S, "NetworkError", err);
        def_error_class(S, "TimeoutError", err);
        def_error_class(S, "CancelError", err);
        def_error_class(S, "OutOfMemoryError", err);
    }

    /* 内建综合函数 */
    {
        const char *p[] = {"b", "s"};
        def_builtin_fn(S, "assert", "yi_assert", S->t_void, p, 2);
        const char *p2[] = {"s"};
        def_builtin_fn(S, "panic", "yi_panic", S->t_void, p2, 1);
    }
    /* 标准库命名空间（成员通过 "<前缀>.<名字>" 注册的内建符号解析） */
    {
        const char *mods[] = {"Math", "Number", "Date", "Timer", "os", "log", "json",
                              "crypto", "net", "http", "mqtt", "io", "time", "file",
                              "device", "sync", "event", "flag"};
        for (size_t i = 0; i < sizeof(mods) / sizeof(mods[0]); i++) {
            Sym *ms = sym_new(S, mods[i], SYM_MODULE);
            scope_define(S, S->global, ms);
        }
    }

    /* Math / Number / Date / Timer / os 静态命名空间 */
    {
        const char *pa[] = {"f"};
        const char *pf2[] = {"f", "f"};
        const char *pf3[] = {"f", "f", "f"};
        const char *pi[] = {"i"};
        def_builtin_fn(S, "Math.abs", "yi_math_abs", S->t_i64, pi, 1);
        def_builtin_fn(S, "Math.min", "yi_math_min", S->t_i64, (const char *[]){"i", "i"}, 2);
        def_builtin_fn(S, "Math.max", "yi_math_max", S->t_i64, (const char *[]){"i", "i"}, 2);
        def_builtin_fn(S, "Math.floor", "yi_math_floor", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.ceil", "yi_math_ceil", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.round", "yi_math_round", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.sqrt", "yi_math_sqrt", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.pow", "yi_math_pow", S->t_f64, pf2, 2);
        def_builtin_fn(S, "Math.sin", "yi_math_sin", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.cos", "yi_math_cos", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.tan", "yi_math_tan", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.log", "yi_math_log", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.log10", "yi_math_log10", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.exp", "yi_math_exp", S->t_f64, pa, 1);
        def_builtin_fn(S, "Math.random", "yi_math_random", S->t_f64, NULL, 0);
        def_builtin_fn(S, "Math.f64Bits", "yi_f64_bits", S->t_i64, pa, 1);
        def_builtin_fn(S, "Math.clamp", "yi_math_clamp", S->t_f64, pf3, 3);

        const char *ps[] = {"s"};
        def_builtin_fn(S, "Number.parseInt", "yi_number_parse_int", S->t_i64, ps, 1);
        def_builtin_fn(S, "Number.parseFloat", "yi_number_parse_float", S->t_f64, ps, 1);
        def_builtin_fn(S, "Number.isNaN", "yi_number_is_nan", S->t_bool, pa, 1);
        def_builtin_fn(S, "Number.toString", "yi_number_to_string", S->t_string, pi, 1);
        def_builtin_fn(S, "Number.toInt", "yi_number_to_int", S->t_i64, pa, 1);
        def_builtin_fn(S, "Number.toFloat", "yi_number_to_float", S->t_f64, pa, 1);

        def_builtin_fn(S, "Date.now", "yi_time_now", S->t_i64, NULL, 0);
        def_builtin_fn(S, "Date.timestamp", "yi_time_now", S->t_i64, NULL, 0);
        const char *pts2[] = {"i", "s"};
        def_builtin_fn(S, "Date.format", "yi_time_format", S->t_string, pts2, 2);
        def_builtin_fn(S, "Timer.sleep", "yi_timer_sleep", S->t_i64, pi, 1);

        def_builtin_fn(S, "os.getcwd", "yi_os_getcwd", S->t_string, NULL, 0);
        def_builtin_fn(S, "os.getenv", "yi_os_getenv", S->t_string, ps, 1);
        def_builtin_fn(S, "os.getpid", "yi_os_getpid", S->t_i32, NULL, 0);
        def_builtin_fn(S, "os.exit", "yi_os_exit", S->t_void, pi, 1);
        def_builtin_fn(S, "File.open", "yi_file_open", S->t_any, ps, 1);
        def_builtin_fn(S, "File.exists", "yi_file_exists", S->t_bool, ps, 1);
        def_builtin_fn(S, "File.readAll", "yi_file_read_all_path", S->t_string, ps, 1);
        def_builtin_fn(S, "File.writeAll2", "yi_file_write_all_path", S->t_void, ps, 1);
        const char *pss[] = {"s", "s"};
        def_builtin_fn(S, "File.writeText", "yi_file_write_text", S->t_void, pss, 2);
        def_builtin_fn(S, "File.appendText", "yi_file_append_text", S->t_void, pss, 2);
        def_builtin_fn(S, "File.remove", "yi_file_remove", S->t_bool, ps, 1);
        def_builtin_fn(S, "File.size", "yi_file_size", S->t_i64, ps, 1);
        def_builtin_fn(S, "File.listDir", "yi_file_list", S->t_string, ps, 1);
        /* 二进制文件接口（自研汇编器 / 链接器） */
        def_builtin_fn(S, "File.readBytes", "yi_file_read_bytes", type_from_code(S, "R"), ps, 1);
        {
            const char *psr[] = {"s", "R"};
            def_builtin_fn(S, "File.writeBytes", "yi_file_write_bytes", S->t_void, psr, 2);
            def_builtin_fn(S, "File.appendBytes", "yi_file_append_bytes", S->t_void, psr, 2);
        }

        /* 进程参数与外部命令（供自举桥接与标准库使用） */
        def_builtin_fn(S, "os.argc", "yi_os_argc", S->t_i64, NULL, 0);
        def_builtin_fn(S, "os.argv", "yi_os_argv", S->t_string, pi, 1);
        def_builtin_fn(S, "os.exec", "yi_os_run", S->t_i64, ps, 1);
        def_builtin_fn(S, "os.setenv", "yi_os_setenv", S->t_bool, pss, 2);
        def_builtin_fn(S, "os.mkdir", "yi_os_mkdir", S->t_bool, ps, 1);

        /* 泛型集合构造辅助 */
        def_builtin_fn(S, "Set.from", "yi_set_from", S->t_any, (const char *[]){"a"}, 1);
        def_builtin_fn(S, "Vector.from", "yi_array_from", S->t_any, (const char *[]){"a"}, 1);
    }

    /* 运行时函数名的兼容别名
     * 正式编译器源码已改用运行时函数名（rt_os_* / rt_mem_*），
     * 初代编译器按名字解析内建，这里把新名字映射到同一 C 符号。 */
    {
        const char *anps[] = {"s"};
        const char *anpss[] = {"s", "s"};
        const char *anpi[] = {"i"};
        const char *anpf[] = {"f"};
        def_builtin_fn(S, "rt_os_argc", "yi_os_argc", S->t_i64, NULL, 0);
        def_builtin_fn(S, "rt_os_argv", "yi_os_argv", S->t_string, anpi, 1);
        def_builtin_fn(S, "rt_os_getenv", "yi_os_getenv", S->t_string, anps, 1);
        def_builtin_fn(S, "rt_os_getcwd", "yi_os_getcwd", S->t_string, NULL, 0);
        def_builtin_fn(S, "rt_os_getpid", "yi_os_getpid", S->t_i32, NULL, 0);
        def_builtin_fn(S, "rt_os_exit", "yi_os_exit", S->t_void, anpi, 1);
        def_builtin_fn(S, "rt_os_run", "yi_os_run", S->t_i64, anps, 1);
        def_builtin_fn(S, "rt_os_setenv", "yi_os_setenv", S->t_bool, anpss, 2);
        def_builtin_fn(S, "rt_os_mkdir", "yi_os_mkdir", S->t_bool, anps, 1);
        def_builtin_fn(S, "rt_mem_f64_bits", "yi_f64_bits", S->t_i64, anpf, 1);
        def_builtin_fn(S, "rt_file_exists", "yi_file_exists", S->t_i64, anps, 1);
        def_builtin_fn(S, "rt_file_read_all_path", "yi_file_read_all_path", S->t_string, anps, 1);
        def_builtin_fn(S, "rt_file_write_text", "yi_file_write_text", S->t_void, anpss, 2);
        def_builtin_fn(S, "rt_file_append_text", "yi_file_append_text", S->t_void, anpss, 2);
        def_builtin_fn(S, "rt_file_remove", "yi_file_remove", S->t_i64, anps, 1);
        def_builtin_fn(S, "rt_file_size", "yi_file_size", S->t_i64, anps, 1);
        def_builtin_fn(S, "rt_file_list", "yi_file_list", S->t_string, anps, 1);
        def_builtin_fn(S, "rt_file_read_bytes", "yi_file_read_bytes", type_from_code(S, "R"), anps, 1);
        def_builtin_fn(S, "rt_file_write_bytes", "yi_file_write_bytes", S->t_void,
                       (const char *[]){"s", "R"}, 2);
        def_builtin_fn(S, "rt_file_append_bytes", "yi_file_append_bytes", S->t_void,
                       (const char *[]){"s", "R"}, 2);
        /* fs / os 包的正式接口名（modules/fs/fs.y、modules/os/sys_<os>.y）：
         * 编译器源码直接调用这些名字，stage-0 把它们映射到同一套 C 运行时。
         * fs 包的函数名不带 file_ / fs_ 前缀（调用方写 fs.exists、fs.read_text）。 */
        def_builtin_fn(S, "exists", "yi_file_exists", S->t_bool, anps, 1);
        def_builtin_fn(S, "read_text", "yi_file_read_all_path", S->t_string, anps, 1);
        def_builtin_fn(S, "read_bytes", "yi_file_read_bytes", type_from_code(S, "R"), anps, 1);
        def_builtin_fn(S, "write_text", "yi_file_write_text", S->t_void, anpss, 2);
        def_builtin_fn(S, "append_text", "yi_file_append_text", S->t_void, anpss, 2);
        def_builtin_fn(S, "write_bytes", "yi_file_write_bytes", S->t_void,
                       (const char *[]){"s", "R"}, 2);
        def_builtin_fn(S, "append_bytes", "yi_file_append_bytes", S->t_void,
                       (const char *[]){"s", "R"}, 2);
        def_builtin_fn(S, "remove", "yi_file_remove", S->t_bool, anps, 1);
        def_builtin_fn(S, "size", "yi_file_size", S->t_i64, anps, 1);
        def_builtin_fn(S, "list", "yi_file_list", S->t_string, anps, 1);
        def_builtin_fn(S, "mkdir", "yi_os_mkdir", S->t_bool, anps, 1);
        def_builtin_fn(S, "os_getenv", "yi_os_getenv", S->t_string, anps, 1);
        def_builtin_fn(S, "os_run", "yi_os_run", S->t_i64, anps, 1);
        def_builtin_fn(S, "exit", "yi_os_exit", S->t_void, anpi, 1);
        def_builtin_fn(S, "getenv", "yi_os_getenv", S->t_string, anps, 1);
        def_builtin_fn(S, "exec", "yi_os_run", S->t_i64, anps, 1);
        def_builtin_fn(S, "argc", "yi_os_argc", S->t_i64, NULL, 0);
        def_builtin_fn(S, "argv", "yi_os_argv", S->t_string, anpi, 1);
        /* 数值/布尔与文本互转在 strconv 包（String 不再提供 toInt/toFloat）：
         * stage-0 编译编译器源码时映射到 C 运行时的同名实现 */
        def_builtin_fn(S, "atoi", "yi_string_to_int", S->t_i64, anps, 1);
        def_builtin_fn(S, "parse_float", "yi_string_to_float", S->t_f64, anps, 1);

        /* 新一代编译器直接以"包.成员"书写的入口（与 modules 下各包的正式接口同名） */
        def_builtin_fn(S, "os.write_stdout", "yi_os_write_stdout", S->t_void, anps, 1);
        def_builtin_fn(S, "os.write_stderr", "yi_os_write_stderr", S->t_void, anps, 1);
        def_builtin_fn(S, "os.args", "yi_os_args", sema_array_type(S, S->t_string), NULL, 0);
        def_builtin_fn(S, "os.heap_lock", "yi_os_heap_lock", S->t_void, NULL, 0);
        def_builtin_fn(S, "os.heap_unlock", "yi_os_heap_unlock", S->t_void, NULL, 0);
        def_builtin_fn(S, "os.plat_args", "yi_rt_args", S->t_any, NULL, 0);
        def_builtin_fn(S, "strconv.f64_bits", "yi_f64_bits", S->t_i64, anpf, 1);
        def_builtin_fn(S, "strconv.atoi", "yi_string_to_int", S->t_i64, anps, 1);
        def_builtin_fn(S, "strconv.parse_float", "yi_string_to_float", S->t_f64, anps, 1);
        def_builtin_fn(S, "time.now", "yi_time_now", S->t_i64, NULL, 0);
        def_builtin_fn(S, "File.create", "yi_file_create", S->t_any, anps, 1);
        /* thread：stage-0 同步执行（见 runtime 的 yi_thread_start） */
        def_builtin_fn(S, "thread.Thread.start", "yi_thread_start", S->t_i64,
                       (const char *[]){"a"}, 1);
        def_builtin_fn(S, "thread.Thread.join", "yi_thread_join", S->t_void, anpi, 1);
        /* 运行时内存统计：stage-0 只保留接口（实现见 runtime/yi_rt.c 的占位） */
        def_builtin_fn(S, "rt_mem_live_kb", "rt_mem_live_kb", S->t_i64, NULL, 0);
        def_builtin_fn(S, "rt_mem_chunk_mb", "rt_mem_chunk_mb", S->t_i64, NULL, 0);
        def_builtin_fn(S, "rt_mem_calls", "rt_mem_calls", S->t_i64, NULL, 0);
        def_builtin_fn(S, "rt_mem_hist", "rt_mem_hist", S->t_void, NULL, 0);
        def_builtin_fn(S, "rt_mem_diag", "rt_mem_diag", S->t_void, NULL, 0);
        def_builtin_fn(S, "rt_mem_report", "rt_mem_report", S->t_void, NULL, 0);
        def_builtin_fn(S, "rt_enable_leak_tracking", "rt_enable_leak_tracking", S->t_void, NULL, 0);
        def_builtin_fn(S, "rt_enable_field_release", "rt_enable_field_release", S->t_void, NULL, 0);
        def_builtin_fn(S, "rt_disable_field_release", "rt_disable_field_release", S->t_void,
                       NULL, 0);
    }
    return S;
}

ClassInfo *sema_find_class(Sema *S, const char *name) {
    Sym *s = sema_lookup(S, S->global, name);
    if (!s) return NULL;
    if (s->kind == SYM_CLASS || s->kind == SYM_STRUCT || s->kind == SYM_ENUM ||
        s->kind == SYM_IFACE) {
        return (ClassInfo *)s->info;
    }
    if (s->kind == SYM_ALIAS && s->type && s->type->cls) return s->type->cls;
    return NULL;
}

/* ============================================================ 类型解析 */

static Type *instantiate_class(Sema *S, Node *decl, Type **args, int32_t nargs);
static Node *clone_node(Sema *S, Node *n, Map *subst);

Type *sema_resolve_type_node(Sema *S, Node *n) {
    if (!n) return S->t_void;
    if (n->info) return (Type *)n->info;
    switch (n->kind) {
        case N_TYPE_NAME: {
            Sym *s = sema_lookup(S, S->global, n->name);
            if (!s) {
                sema_error(S, n, "E3001", "未知类型 '%s'", n->name);
                return S->t_err;
            }
            if (s->kind == SYM_ALIAS) {
                if (!s->type && s->decl) {
                    s->type = sema_resolve_type_node(S, s->decl->a);
                }
                n->info = s->type;
                return s->type;
            }
            if (s->type) {
                n->info = s->type;
                return s->type;
            }
            sema_error(S, n, "E3002", "'%s' 不是类型", n->name);
            return S->t_err;
        }
        case N_TYPE_ARRAY: {
            Type *elem = sema_resolve_type_node(S, n->a);
            /* T[]（未给长度）在新一代语言里是运行期长度的原生数组；
             * stage-0 用 Vector<T> 承载，方法集与索引语义都一致。 */
            if (n->ival <= 0) {
                Type *t = sema_array_type(S, elem);
                n->info = t;
                return t;
            }
            Type *t = ty_fixed_array(S, elem, n->ival);
            n->info = t;
            return t;
        }
        case N_TYPE_PTR: {
            Type *elem = sema_resolve_type_node(S, n->a);
            Type *t = ty_ptr(S, elem);
            n->info = t;
            return t;
        }
        case N_TYPE_FUNC: {
            Type *t = ty_new(S, TY_FUNC);
            int32_t np = node_list_len(n->a);
            t->nparams = np;
            t->params = (Type **)arena_alloc(S->a, sizeof(Type *) * (size_t)(np ? np : 1));
            int32_t i = 0;
            for (Node *p = n->a; p; p = p->next) t->params[i++] = sema_resolve_type_node(S, p);
            t->ret = n->b ? sema_resolve_type_node(S, n->b) : S->t_void;
            StrBuf sb;
            sb_init(&sb);
            sb_puts(&sb, "function(");
            for (int32_t k = 0; k < np; k++) {
                if (k) sb_puts(&sb, ", ");
                sb_puts(&sb, type_display(t->params[k]));
            }
            sb_printf(&sb, "): %s", type_display(t->ret));
            char *raw = sb_take(&sb);
            t->name = arena_strdup(S->a, raw);
            free(raw);
            n->info = t;
            return t;
        }
        case N_TYPE_GENERIC: {
            Type *arg0 = NULL, *arg1 = NULL;
            int32_t nargs = 0;
            Node *an = n->a;
            if (an) {
                arg0 = sema_resolve_type_node(S, an);
                nargs = 1;
                if (an->next) {
                    arg1 = sema_resolve_type_node(S, an->next);
                    nargs = 2;
                }
            }
            if (strcmp(n->name, "Ptr") == 0) {
                Type *t = ty_ptr(S, arg0 ? arg0 : S->t_void);
                n->info = t;
                return t;
            }
            ClassInfo *bi = sema_find_class(S, n->name);
            if (!bi) {
                sema_error(S, n, "E3003", "未知泛型类型 '%s'", n->name);
                return S->t_err;
            }
            if (bi->is_builtin) {
                Type *t = ty_new(S, TY_CLASS);
                t->cls = bi;
                t->elem = arg0;
                t->elem2 = arg1;
                StrBuf sb;
                sb_init(&sb);
                sb_puts(&sb, n->name);
                sb_putc(&sb, '<');
                if (arg0) sb_puts(&sb, type_display(arg0));
                if (arg1) {
                    sb_puts(&sb, ", ");
                    sb_puts(&sb, type_display(arg1));
                }
                sb_putc(&sb, '>');
                char *raw = sb_take(&sb);
                t->name = arena_strdup(S->a, raw);
                free(raw);
                n->info = t;
                return t;
            }
            /* 用户泛型类 */
            Type **args = (Type **)arena_alloc(S->a, sizeof(Type *) * (size_t)(nargs ? nargs : 1));
            if (nargs > 0) args[0] = arg0;
            if (nargs > 1) args[1] = arg1;
            Type *t = instantiate_class(S, bi->decl, args, nargs);
            n->info = t;
            return t;
        }
        default:
            sema_error(S, n, "E3004", "非法类型表达式");
            return S->t_err;
    }
}

/* ============================================================ 泛型实例化 */

const char *sema_type_mangle(Sema *S, Type *t) {
    StrBuf sb;
    sb_init(&sb);
    type_code(t, &sb);
    char *raw = sb_take(&sb);
    /* 净化：只保留可作符号的字符 */
    size_t n = strlen(raw);
    for (size_t i = 0; i < n; i++) {
        char c = raw[i];
        if (!(isalnum((unsigned char)c) || c == '_')) raw[i] = '_';
    }
    const char *r = arena_strdup(S->a, raw);
    free(raw);
    return r;
}

static Node *clone_node(Sema *S, Node *n, Map *subst) {
    if (!n) return NULL;
    Node *c = (Node *)arena_calloc(S->a, 1, sizeof(Node));
    *c = *n;
    c->next = NULL;
    c->type = NULL;
    c->sym = NULL;
    c->info2 = NULL;
    if (n->kind == N_TYPE_NAME && subst) {
        Type *t = (Type *)map_get(subst, n->name);
        if (t) c->info = t;
    }
    c->a = clone_node(S, n->a, subst);
    c->b = clone_node(S, n->b, subst);
    c->c = clone_node(S, n->c, subst);
    c->d = clone_node(S, n->d, subst);
    c->next = clone_node(S, n->next, subst);
    return c;
}

static Type *instantiate_class(Sema *S, Node *decl, Type **args, int32_t nargs) {
    if (!decl) return S->t_err;
    /* 构造修饰名 */
    StrBuf sb;
    sb_init(&sb);
    sb_printf(&sb, "%s$", decl->name);
    for (int32_t i = 0; i < nargs; i++) {
        if (i) sb_putc(&sb, '$');
        sb_puts(&sb, sema_type_mangle(S, args[i]));
    }
    char *raw = sb_take(&sb);
    const char *mangled = arena_strdup(S->a, raw);
    free(raw);

    Sym *exist = (Sym *)map_get(&S->global->names, mangled);
    if (exist && exist->type) return exist->type;

    /* 建立替换表 */
    Map subst;
    map_init(&subst);
    int32_t i = 0;
    for (Node *tp = decl->c; tp && i < nargs; tp = tp->next, i++) {
        map_set(&subst, tp->name, args[i]);
    }
    Node *clone = clone_node(S, decl, &subst);

    ClassInfo *ci = (ClassInfo *)arena_calloc(S->a, 1, sizeof(ClassInfo));
    ci->name = mangled;
    clone->c = NULL;   /* 已实例化：类型参数不再保留 */
    ci->mangled = sanitize(S, mangled);
    ci->decl = clone;
    ci->is_struct = clone->kind == N_STRUCT_DECL;
    ci->is_iface = clone->kind == N_IFACE_DECL;
    ci->type = ty_class(S, ci);
    ci->type->name = mangled;
    vec_init(&ci->fields, sizeof(FieldInfo *));
    vec_init(&ci->methods, sizeof(MethodInfo *));
    vec_init(&ci->statics, sizeof(FieldInfo *));
    vec_init(&ci->ifaces, sizeof(ClassInfo *));
    vec_init(&ci->iface_ids, sizeof(int32_t));
    vec_init(&ci->methods_flat, sizeof(MethodInfo *));
    if (ci->is_iface) {
        ci->iface_id = S->next_iface_id++;
        /* 接口 id 0 保留 */
        if (ci->iface_id == 0) ci->iface_id = S->next_iface_id++;
    }
    *(ClassInfo **)vec_push(&S->classes) = ci;

    Sym *s = sym_new(S, mangled, ci->is_iface ? SYM_IFACE : (ci->is_struct ? SYM_STRUCT : SYM_CLASS));
    s->type = ci->type;
    s->decl = clone;
    s->info = ci;
    scope_define(S, S->global, s);
    return ci->type;
}

/* 实例化泛型函数：返回克隆后的声明节点 */
Node *sema_instantiate_func(Sema *S, Node *decl, Type **args, int32_t nargs) {
    StrBuf sb;
    sb_init(&sb);
    sb_printf(&sb, "%s$%s", decl->name, S->module ? S->module : "m");
    for (int32_t i = 0; i < nargs; i++) {
        sb_putc(&sb, '$');
        sb_puts(&sb, sema_type_mangle(S, args[i]));
    }
    char *raw = sb_take(&sb);
    const char *mangled = arena_strdup(S->a, raw);
    free(raw);
    Node *exist = (Node *)map_get(&S->generic_cache, mangled);
    if (exist) return exist;

    Map subst;
    map_init(&subst);
    int32_t i = 0;
    for (Node *tp = decl->d; tp && i < nargs; tp = tp->next, i++) map_set(&subst, tp->name, args[i]);
    Node *clone = clone_node(S, decl, &subst);
    clone->name = mangled;
    clone->d = NULL;   /* 已实例化 */
    clone->flags &= ~NF_EXPORT;   /* 泛型实例不外导出 */
    map_set(&S->generic_cache, mangled, clone);
    *(Node **)vec_push(&S->funcs) = clone;
    return clone;
}
