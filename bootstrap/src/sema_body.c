/*
 * 语义分析（三）：表达式与语句检查、隐式转换、重载解析、调用绑定
 */
#include "sema.h"

#include <ctype.h>

static void terr(Sema *S, Node *n, const char *code, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    char buf[512];
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    diag_error(S->diag, S->sf, n ? n->line : 0, n ? n->col : 0, code, "%s", buf);
}

Type *sema_array_type(Sema *S, Type *elem);
Type *sema_map_type(Sema *S, Type *k, Type *v);
Type *sema_build_func_type(Sema *S, Node *decl);

/* ============================================================ 类型兼容 */

static ClassInfo *builtin_ci(Sema *S, const char *name) {
    Sym *s = sema_lookup(S, S->global, name);
    return (s && s->info) ? (ClassInfo *)s->info : NULL;
}

Type *sema_array_type(Sema *S, Type *elem) {
    ClassInfo *ci = builtin_ci(S, "Vector");
    Type *t = ty_new(S, TY_CLASS);
    t->cls = ci;
    t->elem = elem;
    t->name = arena_printf(S->a, "Vector<%s>", type_display(elem));
    return t;
}

Type *sema_map_type(Sema *S, Type *k, Type *v) {
    ClassInfo *ci = builtin_ci(S, "Map");
    Type *t = ty_new(S, TY_CLASS);
    t->cls = ci;
    t->elem = k;
    t->elem2 = v;
    t->name = arena_printf(S->a, "Map<%s, %s>", type_display(k), type_display(v));
    return t;
}

static Type *builtin_instance(Sema *S, const char *name, Type *elem) {
    ClassInfo *ci = builtin_ci(S, name);
    Type *t = ty_new(S, TY_CLASS);
    t->cls = ci;
    t->elem = elem;
    t->name = elem ? arena_printf(S->a, "%s<%s>", name, type_display(elem)) : arena_strdup(S->a, name);
    return t;
}

bool type_assignable(Sema *S, Type *dst, Type *src) {
    if (!dst || !src) return true;
    if (dst->kind == TY_ERR || src->kind == TY_ERR) return true;
    if (type_equal(dst, src)) return true;
    if (dst->kind == TY_ANY) return true;
    if (src->kind == TY_ANY) return true;
    if (src->kind == TY_NIL) return type_is_nilable(dst);
    if (dst->kind == TY_NIL) return false;
    if (type_is_numeric(dst) && type_is_numeric(src)) {
        if (dst->kind == TY_FLOAT && src->kind == TY_FLOAT) return dst->width >= src->width;
        if (dst->kind == TY_FLOAT && type_is_integer(src)) return true;
        if (dst->kind == TY_INT && src->kind == TY_FLOAT) return false;   /* 需显式 */
        if (dst->kind == TY_INT && type_is_integer(src)) {
            int32_t dw = dst->width, sw = src->width;
            if (dst->is_unsigned == src->is_unsigned) return dw >= sw;
            if (!dst->is_unsigned && dw > sw) return true;   /* 无符号窄 -> 有符号宽 */
            return false;
        }
        return false;
    }
    if (dst->kind == TY_PTR && src->kind == TY_PTR) {
        if (!dst->elem || !src->elem) return true;
        if (dst->elem->kind == TY_VOID || src->elem->kind == TY_VOID) return true;
        return type_equal(dst->elem, src->elem);
    }
    if (dst->kind == TY_CLASS && src->kind == TY_CLASS) {
        for (ClassInfo *c = src->cls; c; c = c->parent) {
            if (c == dst->cls) return true;
        }
        return false;
    }
    if (dst->kind == TY_IFACE && src->kind == TY_CLASS) {
        ClassInfo *iface = dst->cls;
        if (!iface) return true;
        Node here = {0};
        return sema_class_implements(S, src->cls, iface, &here);
    }
    if (dst->kind == TY_IFACE && src->kind == TY_IFACE) {
        return dst->cls == src->cls;
    }
    if (dst->kind == TY_STRUCT && src->kind == TY_STRUCT) return dst->cls == src->cls;
    if (dst->kind == TY_FIXED_ARRAY && src->kind == TY_FIXED_ARRAY) return type_equal(dst, src);
    if (dst->kind == TY_FUNC && src->kind == TY_FUNC) return type_equal(dst, src);
    return false;
}

/* 整数常量是否适配目标类型（字面量自动收窄） */
static bool int_fits(int64_t v, Type *dst) {
    if (dst->kind == TY_BOOL) return v == 0 || v == 1;
    if (dst->kind != TY_INT && dst->kind != TY_ENUM) return false;
    int32_t w = dst->kind == TY_ENUM ? 32 : dst->width;
    if (dst->kind == TY_ENUM || !dst->is_unsigned) {
        int64_t minv = (w >= 64) ? INT64_MIN : -(1LL << (w - 1));
        int64_t maxv = (w >= 64) ? INT64_MAX : ((1LL << (w - 1)) - 1);
        return v >= minv && v <= maxv;
    }
    uint64_t maxv = (w >= 64) ? UINT64_MAX : ((1ULL << w) - 1);
    return v >= 0 && (uint64_t)v <= maxv;
}

bool sema_assignable_node(Sema *S, Type *dst, Node *src, Type *st) {
    if (type_assignable(S, dst, st)) return true;
    if (!src || !dst) return false;
    if (src->kind == N_BOOL) return false;
    if (dst->kind == TY_INT || dst->kind == TY_BOOL || dst->kind == TY_ENUM) {
        bool ok = false;
        int64_t v = sema_const_int(S, src, &ok);
        if (ok && int_fits(v, dst)) return true;
    }
    if (dst->kind == TY_FLOAT &&
        (src->kind == N_INT || src->kind == N_FLOAT || src->kind == N_UNARY ||
         src->kind == N_GROUP))
        return true;
    return false;
}

/* ============================================================ 表达式辅助 */

static bool is_lvalue(Node *n) {
    if (!n) return false;
    if (n->kind == N_IDENT) return true;
    if (n->kind == N_MEMBER) return true;
    if (n->kind == N_INDEX) return true;
    if (n->kind == N_PTR_MEMBER) return true;
    if (n->kind == N_UNARY && n->str && strcmp(n->str, "*") == 0) return true;
    if (n->kind == N_GROUP) return is_lvalue(n->a);
    return false;
}

static Type *arith_common(Sema *S, Type *a, Type *b, Node *at) {
    if (!a || !b) return S->t_err;
    if (a->kind == TY_ERR || b->kind == TY_ERR) return S->t_err;
    if (a->kind == TY_ANY || b->kind == TY_ANY) return S->t_any;
    if (!type_is_numeric(a) || !type_is_numeric(b)) {
        terr(S, at, "E3030", "运算符两侧必须是数值类型，实际是 '%s' 与 '%s'",
             type_display(a), type_display(b));
        return S->t_err;
    }
    if (a->kind == TY_FLOAT || b->kind == TY_FLOAT) {
        int32_t w = YI_MAX(a->kind == TY_FLOAT ? a->width : 64, b->kind == TY_FLOAT ? b->width : 64);
        return w >= 64 ? S->t_f64 : S->t_f32;
    }
    int32_t aw = a->kind == TY_ENUM ? 32 : a->width;
    int32_t bw = b->kind == TY_ENUM ? 32 : b->width;
    bool as = a->kind == TY_ENUM ? true : a->is_unsigned;
    bool bs = b->kind == TY_ENUM ? true : b->is_unsigned;
    if (aw == bw && as == bs) {
        if (a->kind == TY_ENUM) return a;
        return a;
    }
    int32_t w = YI_MAX(aw, bw);
    bool sign = (aw == bw) ? (as && bs) : (aw > bw ? as : bs);
    if (w == 8) return sign ? S->t_u8 : S->t_i8;
    if (w == 16) return sign ? S->t_u16 : S->t_i16;
    if (w == 32) return sign ? S->t_u32 : S->t_i32;
    return sign ? S->t_u64 : S->t_i64;
}

static Type *check_expr_to(Sema *S, Node *n, Type *dst, const char *what) {
    Type *t = sema_expr(S, n);
    if (!t) return S->t_err;
    if (!sema_assignable_node(S, dst, n, t)) {
        terr(S, n, "E3031", "%s 类型不匹配：期望 '%s'，实际 '%s'", what, type_display(dst),
             type_display(t));
        return S->t_err;
    }
    return t;
}

/* 枚举类型成员：DeviceStatus.RUNNING */
static Type *enum_member(Sema *S, Node *obj, Node *n) {
    if (!obj || obj->kind != N_IDENT) return NULL;
    Sym *ts = sema_lookup(S, S->cur_scope ? S->cur_scope : S->global, obj->name);
    if (!ts) ts = sema_lookup(S, S->global, obj->name);
    if (!ts || ts->kind != SYM_ENUM) return NULL;
    char buf[256];
    snprintf(buf, sizeof(buf), "%s.%s", ts->name, n->name);
    Sym *item = (Sym *)map_get(&S->global->names, buf);
    if (!item) {
        terr(S, n, "E3032", "枚举 '%s' 没有成员 '%s'", ts->name, n->name);
        return S->t_err;
    }
    n->sym = item;
    obj->type = ts->type;
    return item->type;
}

/* ============================================================ 成员访问 */

static Type *member_access(Sema *S, Node *n) {
    Node *obj = n->a;
    /* 枚举成员 */
    {
        Type *et = enum_member(S, obj, n);
        if (et) return et;
    }
    /* 模块限定的枚举常量：pkg.Enum.Item */
    if (obj->kind == N_MEMBER && obj->a != NULL && obj->a->kind == N_IDENT) {
        Sym *ms = (Sym *)map_get(&S->global->names, obj->a->name);
        if (ms && ms->kind == SYM_MODULE) {
            char buf[256];
            snprintf(buf, sizeof(buf), "%s.%s", obj->name, n->name);
            Sym *item = (Sym *)map_get(&S->global->names, buf);
            if (item && item->kind == SYM_ENUM_ITEM) {
                n->sym = item;
                n->type = item->type;
                return item->type;
            }
        }
    }
    Type *ot = sema_expr(S, obj);
    if (!ot) return S->t_err;

    /* 模块成员：math.floor / os.getcwd ... */
    if (obj->kind == N_IDENT && obj->sym && ((Sym *)obj->sym)->kind == SYM_MODULE) {
        char buf[256];
        const char *prefix = NULL;
        Sym *ms = (Sym *)obj->sym;
        const char *mod = ms->name;
        if (strcmp(mod, "math") == 0) prefix = "Math";
        else if (strcmp(mod, "os") == 0) prefix = "os";
        else if (strcmp(mod, "file") == 0) prefix = "File";
        else if (strcmp(mod, "time") == 0) prefix = "Date";
        else prefix = mod;
        snprintf(buf, sizeof(buf), "%s.%s", prefix, n->name);
        Sym *fn = (Sym *)map_get(&S->global->names, buf);
        if (!fn) {
            /* 别名.成员：内建命名空间里没有时，回退到同名全局符号
             * （modules/<包>/ 里定义的 YI 函数/变量，stage-0 不区分包） */
            fn = (Sym *)map_get(&S->global->names, n->name);
        }
        if (!fn) {
            terr(S, n, "E3033", "模块 '%s' 没有成员 '%s'", mod, n->name);
            return S->t_err;
        }
        n->sym = fn;
        n->type = fn->type;
        return fn->type;
    }

    /* 类静态成员 */
    if (obj->kind == N_IDENT && obj->sym && ((Sym *)obj->sym)->kind == SYM_CLASS) {
        ClassInfo *ci = (ClassInfo *)((Sym *)obj->sym)->info;
        sema_analyze_class(S, ci);
        for (int32_t i = 0; i < ci->statics.len; i++) {
            FieldInfo *f = *(FieldInfo **)vec_at(&ci->statics, i);
            if (strcmp(f->name, n->name) == 0) {
                n->info = f;
                return f->type;
            }
        }
        for (int32_t i = 0; i < ci->methods.len; i++) {
            MethodInfo *m = *(MethodInfo **)vec_at(&ci->methods, i);
            if (m->is_static && strcmp(m->name, n->name) == 0) {
                n->info2 = m;
                return m->fn_type;
            }
        }
        /* 静态属性访问 */
        MethodInfo *prop = sema_class_find_property(ci, n->name, false);
        if (prop && prop->is_static) {
            n->info2 = prop;
            return prop->fn_type->ret;
        }
        terr(S, n, "E3034", "类 '%s' 没有静态成员 '%s'", ci->name, n->name);
        return S->t_err;
    }

    /* 实例字段 / 属性 */
    if (ot->kind == TY_CLASS || ot->kind == TY_STRUCT) {
        ClassInfo *ci = ot->cls;
        /* 内建集合属性：length / size / capacity */
        if (ci && ci->is_builtin) {
            BuiltinFn *bf = sema_find_builtin_method(S, ot, n->name);
            if (bf && bf->nparams == 0) {
                n->info2 = bf;
                return S->t_i64;
            }
            terr(S, n, "E3038", "类型 '%s' 没有属性 '%s'", type_display(ot), n->name);
            return S->t_err;
        }
        sema_analyze_class(S, ci);
        FieldInfo *f = sema_class_find_field(ci, n->name);
        if (f && !f->is_static) {
            n->info = f;
            return f->type;
        }
        MethodInfo *prop = sema_class_find_property(ci, n->name, false);
        if (prop) {
            n->info2 = prop;
            return prop->fn_type->ret;
        }
        terr(S, n, "E3035", "类型 '%s' 没有成员 '%s'", type_display(ot), n->name);
        return S->t_err;
    }

    /* 接口方法以属性形式访问（少见） */
    if (ot->kind == TY_IFACE) {
        terr(S, n, "E3036", "接口成员必须以方法调用形式使用");
        return S->t_err;
    }

    /* string / 内建集合属性 */
    if (ot->kind == TY_STRING) {
        BuiltinFn *bf = sema_find_string_method(S, n->name);
        if (bf && bf->nparams == 0) {
            n->info2 = bf;
            return bf->type->ret;
        }
        terr(S, n, "E3037", "string 没有属性 '%s'", n->name);
        return S->t_err;
    }
    if (ot->kind == TY_CLASS && ot->cls && ot->cls->is_builtin) {
        BuiltinFn *bf = sema_find_builtin_method(S, ot, n->name);
        if (bf && bf->nparams == 0) {
            /* 属性式访问：length / size / capacity */
            n->info2 = bf;
            Type *ret = bf->type->ret;
            if (strcmp(n->name, "length") == 0 || strcmp(n->name, "size") == 0) ret = S->t_i64;
            return ret;
        }
        terr(S, n, "E3038", "类型 '%s' 没有属性 '%s'", type_display(ot), n->name);
        return S->t_err;
    }
    if (ot->kind == TY_ANY) return S->t_any;

    terr(S, n, "E3039", "类型 '%s' 不支持成员访问", type_display(ot));
    return S->t_err;
}

/* ============================================================ 调用 */

static int32_t func_min_args(Type *ft) {
    int32_t n = 0;
    Node *decl = NULL;
    (void)decl;
    n = ft->nparams;
    if (ft->varargs) n -= 1;
    /* 默认参数在 decl 上，最小参数由调用点单独计算 */
    return n;
}

static bool func_match(Sema *S, Node *decl, Node *args, int32_t nargs) {
    int32_t i = 0;
    Node *p = decl->a;
    Node *a = args;
    for (; p && i < nargs; p = p->next, a = a ? a->next : NULL, i++) {
        Type *pt = (Type *)p->type;
        Type *at = a ? (Type *)a->type : NULL;
        if (p->flags & NF_VARARGS) return true;
        if (!type_assignable(S, pt, at)) return false;
    }
    /* 余下参数必须有默认值或变参 */
    for (; p; p = p->next) {
        if (!(p->b) && !(p->flags & NF_VARARGS)) return false;
    }
    return true;
}

static Sym *pick_overload(Sema *S, Sym *sym, Node *args, int32_t nargs) {
    int32_t best = -1;
    Sym *best_sym = NULL;
    for (Sym *s = sym; s; s = s->overload_next) {
        if (s->kind != SYM_FUNC) continue;
        Node *decl = s->decl;
        int32_t score = 0;
        if (!func_match(S, decl, args, nargs)) continue;
        /* 精确匹配加分 */
        int32_t i = 0;
        for (Node *p = decl->a, *a = args; p && a && i < nargs; p = p->next, a = a->next, i++) {
            if (type_equal((Type *)p->type, (Type *)a->type)) score += 2;
        }
        if (score > best) {
            best = score;
            best_sym = s;
        }
    }
    return best_sym;
}

/* 泛型函数实例化：从实参推导类型参数 */
static Node *maybe_instantiate_generic(Sema *S, Node *callee, Node *fn_decl, Node *args) {
    if (!fn_decl->d) return fn_decl;   /* 非泛型 */
    Type *targs[8];
    int32_t n = 0;
    int32_t want = node_list_len(fn_decl->d);
    if (want > 8) return fn_decl;
    if (callee->a) {
        for (Node *tn = callee->a; tn && n < want; tn = tn->next) {
            targs[n++] = sema_resolve_type_node(S, tn);
        }
    }
    if (n < want) {
        /* 从形参推导 */
        int32_t ti = 0;
        for (Node *tp = fn_decl->d; tp && ti < want; tp = tp->next, ti++) {
            if (ti < n) continue;
            Type *found = NULL;
            Node *a = args;
            for (Node *p = fn_decl->a; p && a; p = p->next, a = a->next) {
                if (p->a && p->a->kind == N_TYPE_NAME && p->a->name &&
                    strcmp(p->a->name, tp->name) == 0) {
                    found = (Type *)a->type;
                    break;
                }
                /* Vector<T> 形式的推导 */
                if (p->a && p->a->kind == N_TYPE_GENERIC && p->a->a &&
                    p->a->a->kind == N_TYPE_NAME && p->a->a->name &&
                    strcmp(p->a->a->name, tp->name) == 0) {
                    Type *at = (Type *)a->type;
                    if (at && at->elem) found = at->elem;
                    break;
                }
            }
            if (!found) return NULL;
            targs[n++] = found;
        }
    }
    if (n < want) return NULL;
    return sema_instantiate_func(S, fn_decl, targs, n);
}

static Type *adjust_builtin_ret(Sema *S, BuiltinFn *bf, Type *recv, const char *name) {
    Type *ret = bf->type->ret;
    if (!recv || !recv->cls || !recv->cls->is_builtin) return ret;
    BuiltinClass bi = recv->cls->builtin;
    if (strcmp(name, "get") == 0 || strcmp(name, "first") == 0 || strcmp(name, "last") == 0) {
        if (bi == BI_ARRAY || bi == BI_LIST) return recv->elem ? recv->elem : ret;
        if (bi == BI_MAP) return recv->elem2 ? recv->elem2 : ret;
    }
    if (strcmp(name, "keys") == 0) return sema_array_type(S, recv->elem ? recv->elem : S->t_any);
    if (strcmp(name, "values") == 0) {
        if (bi == BI_MAP) return sema_array_type(S, recv->elem2 ? recv->elem2 : S->t_any);
        return sema_array_type(S, recv->elem ? recv->elem : S->t_any);
    }
    return ret;
}

static Type *check_args_against(Sema *S, Node *call, Type *ft, const char *what) {
    int32_t nargs = node_list_len(call->b);
    if (!ft) return S->t_err;
    if (nargs > ft->nparams) {
        terr(S, call, "E3040", "%s 参数数量不匹配：期望 %d，实际 %d", what, ft->nparams, nargs);
    }
    int32_t i = 0;
    Node *a = call->b;
    for (; a && i < ft->nparams; a = a->next, i++) {
        Type *pt = ft->varargs && i == ft->nparams - 1 ? ft->params[i]->elem : ft->params[i];
        check_expr_to(S, a, pt, "实参");
    }
    for (; a; a = a->next) sema_expr(S, a);
    /* 命名参数 */
    for (Node *nm = call->c; nm; nm = nm->next) {
        Type *at = sema_expr(S, nm->a);
        (void)at;
    }
    return ft->ret;
}

/* 内建方法：ft 的首个参数是 self，实参整体右移一位 */
static Type *check_args_shift(Sema *S, Node *call, Type *ft, const char *what, int32_t shift) {
    int32_t nargs = node_list_len(call->b);
    if (!ft) return S->t_err;
    if (nargs != ft->nparams - shift) {
        terr(S, call, "E3040", "%s 参数数量不匹配：期望 %d，实际 %d", what, ft->nparams - shift,
             nargs);
    }
    int32_t i = 0;
    for (Node *a = call->b; a; a = a->next, i++) {
        int32_t pi = i + shift;
        if (pi >= ft->nparams) {
            sema_expr(S, a);
            continue;
        }
        check_expr_to(S, a, ft->params[pi], "实参");
    }
    return ft->ret;
}

/* 把 a.b.c 形式的成员链拍平成 "a.b.c"（只接受整条链都是标识符）。 */
static bool flatten_member_name(Node *n, char *out, int32_t cap) {
    if (!n || n->kind != N_MEMBER || !n->name) return false;
    if (n->a && n->a->kind == N_IDENT && n->a->name) {
        int32_t need = (int32_t)strlen(n->a->name) + 1 + (int32_t)strlen(n->name) + 1;
        if (need > cap) return false;
        snprintf(out, (size_t)cap, "%s.%s", n->a->name, n->name);
        return true;
    }
    if (n->a && n->a->kind == N_MEMBER) {
        char prefix[192];
        if (!flatten_member_name(n->a, prefix, (int32_t)sizeof(prefix))) return false;
        int32_t need = (int32_t)strlen(prefix) + 1 + (int32_t)strlen(n->name) + 1;
        if (need > cap) return false;
        snprintf(out, (size_t)cap, "%s.%s", prefix, n->name);
        return true;
    }
    return false;
}

static Type *call_expr(Sema *S, Node *call) {
    Node *callee = call->a;
    int32_t nargs = node_list_len(call->b);

    /* 内建 print：任意参数 */
    if (callee->kind == N_IDENT && strcmp(callee->name, "print") == 0) {
        for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
        for (Node *a = call->c; a; a = a->next) sema_expr(S, a->a);
        return S->t_void;
    }

    /* super(args)：直接调用父类构造函数（新一代语言的父类构造链） */
    if (callee->kind == N_SUPER) {
        if (!S->cur_class || !S->cur_class->parent) {
            terr(S, callee, "E3055", "'super' 只能在有父类的类中使用");
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            return S->t_err;
        }
        ClassInfo *parent = S->cur_class->parent;
        sema_analyze_class(S, parent);
        MethodInfo *init = NULL;
        for (int32_t i = 0; i < parent->methods.len; i++) {
            MethodInfo *m = *(MethodInfo **)vec_at(&parent->methods, i);
            if (m->decl && (m->decl->flags & NF_INIT) && m->owner == parent) {
                if (node_list_len(m->decl->a) == nargs) {
                    init = m;
                    break;
                }
                if (!init) init = m;
            }
        }
        callee->info2 = init;
        callee->type = parent->type;
        /* 与 this 一样：gen 直接从这里取隐藏的自指针 */
        callee->sym = S->cur_func ? S->cur_func->info2 : NULL;
        for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
        if (init) {
            check_args_against(S, call, init->fn_type, "父类构造函数");
        } else if (nargs > 0) {
            terr(S, call, "E3078", "类 '%s' 没有匹配的构造函数", parent->name);
        }
        return S->t_void;
    }

    if (callee->kind == N_IDENT) {
        Sym *s = sema_lookup(S, S->cur_scope ? S->cur_scope : S->global, callee->name);
        if (!s) {
            terr(S, callee, "E3041", "未定义的函数 '%s'", callee->name);
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            return S->t_err;
        }
        callee->sym = s;
        if (s->kind == SYM_BUILTIN) {
            BuiltinFn *bf = (BuiltinFn *)s->info;
            callee->type = s->type;
            call->info = bf;
            return check_args_against(S, call, bf->type, "内建函数");
        }
        if (s->kind == SYM_VAR) {
            /* 通过函数变量调用 */
            Type *vt = s->type;
            call->sym = s;
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            if (vt && vt->kind == TY_FUNC) return check_args_against(S, call, vt, "回调");
            terr(S, call, "E3042", "'%s' 不是可调用对象", callee->name);
            return S->t_err;
        }
        if (s->kind == SYM_FUNC) {
            /* 先求值实参类型，供重载与泛型推导使用 */
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            Node *decl_for_generic = s->decl;
            if (decl_for_generic && decl_for_generic->d) {
                Node *inst = maybe_instantiate_generic(S, callee, decl_for_generic, call->b);
                if (!inst) {
                    terr(S, call, "E3043", "无法推导泛型函数 '%s' 的类型实参", callee->name);
                    return S->t_err;
                }
                Type *ft = sema_build_func_type(S, inst);
                call->sym = NULL;
                call->info2 = inst;
                callee->type = ft;
                return check_args_against(S, call, ft, "函数");
            }
            Sym *best = pick_overload(S, s, call->b, nargs);
            if (!best) {
                terr(S, call, "E3044", "没有匹配的函数重载 '%s'", callee->name);
                return S->t_err;
            }
            call->sym = best;
            callee->type = best->type;
            return check_args_against(S, call, best->type, "函数");
        }
        terr(S, callee, "E3045", "'%s' 不可调用", callee->name);
        return S->t_err;
    }

    /* 方法调用 */
    if (callee->kind == N_MEMBER) {
        Node *obj = callee->a;
        /* 多级模块限定调用：thread.Thread.start(...) / pkg.Class.static(...)。
         * 语义层先把 "a.b.c" 整体查一次内建表，避免逐级求值时把中间节点
         * 当成"模块没有成员"。 */
        {
            char flat[256];
            if (flatten_member_name(callee, flat, (int32_t)sizeof(flat))) {
                Sym *fs = (Sym *)map_get(&S->global->names, flat);
                if (fs && fs->kind == SYM_BUILTIN) {
                    BuiltinFn *bf = (BuiltinFn *)fs->info;
                    call->info = bf;
                    callee->sym = fs;
                    callee->type = bf->type;
                    for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                    return check_args_against(S, call, bf->type, "内建函数");
                }
            }
        }
        /* 枚举成员没有方法 */
        Type *ot = sema_expr(S, obj);

        /* 模块成员：math.floor / os.getcwd / Number.parseInt ... */
        if (obj->kind == N_IDENT && obj->sym && ((Sym *)obj->sym)->kind == SYM_MODULE) {
            sema_expr(S, callee);
        }
        if (callee->sym) {
            Sym *cs = (Sym *)callee->sym;
            if (cs->kind == SYM_BUILTIN) {
                call->info = cs->info;
                for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                return check_args_against(S, call, cs->type, "内建函数");
            }
            if (cs->kind == SYM_FUNC) {
                call->sym = cs;
                for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                return check_args_against(S, call, cs->type, "函数");
            }
        }

        /* 类静态方法 / 静态内建 Set.from */
        if (obj->kind == N_IDENT && obj->sym && ((Sym *)obj->sym)->kind == SYM_CLASS) {
            ClassInfo *ci = (ClassInfo *)((Sym *)obj->sym)->info;
            sema_analyze_class(S, ci);
            for (int32_t i = 0; i < ci->methods.len; i++) {
                MethodInfo *m = *(MethodInfo **)vec_at(&ci->methods, i);
                if (m->is_static && strcmp(m->name, callee->name) == 0) {
                    callee->info2 = m;
                    for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                    return check_args_against(S, call, m->fn_type, "静态方法");
                }
            }
            /* 内建静态：Set.from / Vector.from / File.open */
            char buf[256];
            snprintf(buf, sizeof(buf), "%s.%s", ci->name, callee->name);
            Sym *bs = (Sym *)map_get(&S->global->names, buf);
            if (bs && bs->kind == SYM_BUILTIN) {
                BuiltinFn *bf = (BuiltinFn *)bs->info;
                for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                call->info = bf;
                call->info2 = NULL;
                Type *ret = check_args_against(S, call, bf->type, "内建静态方法");
                if (strcmp(ci->name, "Set") == 0 && strcmp(callee->name, "from") == 0)
                    ret = builtin_instance(S, "Set", S->t_any);
                if (strcmp(ci->name, "Vector") == 0 && strcmp(callee->name, "from") == 0)
                    ret = builtin_instance(S, "Vector", S->t_any);
                if (strcmp(ci->name, "File") == 0 && strcmp(callee->name, "open") == 0)
                    ret = ci->type;
                return ret;
            }
            terr(S, callee, "E3046", "类 '%s' 没有静态方法 '%s'", ci->name, callee->name);
            return S->t_err;
        }

        if (!ot) return S->t_err;

        /* 字符串方法 */
        if (ot->kind == TY_STRING) {
            BuiltinFn *bf = sema_find_string_method(S, callee->name);
            if (!bf) {
                terr(S, callee, "E3047", "string 没有方法 '%s'", callee->name);
                return S->t_err;
            }
            callee->info2 = bf;
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            Type *ret = check_args_shift(S, call, bf->type, "string 方法", 1);
            if (strcmp(bf->cname, "yi_string_split") == 0) ret = sema_array_type(S, S->t_string);
            return ret;
        }

        /* 内建集合方法 */
        if (ot->kind == TY_CLASS && ot->cls && ot->cls->is_builtin) {
            BuiltinFn *bf = sema_find_builtin_method(S, ot, callee->name);
            if (!bf) {
                /* 内建类的静态工厂：fs.File.open / fs.File.create */
                char sbuf[256];
                snprintf(sbuf, sizeof(sbuf), "%s.%s", ot->cls->name, callee->name);
                Sym *bs = (Sym *)map_get(&S->global->names, sbuf);
                if (bs && bs->kind == SYM_BUILTIN) {
                    BuiltinFn *sfn = (BuiltinFn *)bs->info;
                    for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                    call->info = sfn;
                    call->info2 = NULL;
                    Type *ret = check_args_against(S, call, sfn->type, "内建静态方法");
                    if (sfn->type->ret->kind == TY_ANY) ret = ot->cls->type;
                    return ret;
                }
                terr(S, callee, "E3048", "类型 '%s' 没有方法 '%s'", type_display(ot),
                     callee->name);
                return S->t_err;
            }
            callee->info2 = bf;
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            Type *ret = check_args_shift(S, call, bf->type, "内建方法", 1);
            return adjust_builtin_ret(S, bf, ot, callee->name);
        }

        /* 接口方法 */
        if (ot->kind == TY_IFACE) {
            ClassInfo *iface = ot->cls;
            sema_analyze_class(S, iface);
            MethodInfo *m = sema_class_find_method(iface, callee->name);
            if (!m) {
                terr(S, callee, "E3049", "接口 '%s' 没有方法 '%s'", iface->name, callee->name);
                return S->t_err;
            }
            callee->info2 = m;
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            return check_args_against(S, call, m->fn_type, "接口方法");
        }

        /* 类/结构体方法 */
        if (ot->kind == TY_CLASS || ot->kind == TY_STRUCT) {
            ClassInfo *ci = ot->cls;
            sema_analyze_class(S, ci);
            MethodInfo *m = sema_class_find_method(ci, callee->name);
            if (!m) {
                MethodInfo *prop = sema_class_find_property(ci, callee->name, false);
                if (prop) m = prop;
            }
            if (!m && ci && ci->is_builtin) {
                /* 内建静态：写成 fs.File.create / File.open 都能命中 */
                char sbuf[256];
                snprintf(sbuf, sizeof(sbuf), "%s.%s", ci->name, callee->name);
                Sym *bs = (Sym *)map_get(&S->global->names, sbuf);
                if (bs && bs->kind == SYM_BUILTIN) {
                    BuiltinFn *bf = (BuiltinFn *)bs->info;
                    for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
                    call->info = bf;
                    call->info2 = NULL;
                    Type *ret = check_args_against(S, call, bf->type, "内建静态方法");
                    if (bf->type->ret->kind == TY_ANY) ret = ci->type;
                    return ret;
                }
            }
            if (!m) {
                terr(S, callee, "E3050", "类型 '%s' 没有方法 '%s'", ci->name, callee->name);
                return S->t_err;
            }
            callee->info2 = m;
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            return check_args_against(S, call, m->fn_type, "方法");
        }

        if (ot->kind == TY_ANY) {
            for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
            return S->t_any;
        }
        terr(S, callee, "E3051", "类型 '%s' 不支持方法调用", type_display(ot));
        return S->t_err;
    }

    /* 函数值调用 */
    Type *ct = sema_expr(S, callee);
    for (Node *a = call->b; a; a = a->next) sema_expr(S, a);
    if (ct && ct->kind == TY_FUNC) return check_args_against(S, call, ct, "回调");
    terr(S, call, "E3052", "表达式不可调用");
    return S->t_err;
}

/* ============================================================ 表达式 */

static Type *lambda_expr(Sema *S, Node *n) {
    /* 构造合成函数声明，置入待编译队列 */
    Node *fn = node_new(S->a, N_FUNC_DECL, n->line, n->col);
    static int32_t lambda_id = 0;
    fn->name = arena_printf(S->a, "__lambda_%d", ++lambda_id);
    fn->str = arena_printf(S->a, "_YI_L_%s_%s", S->module ? S->module : "m", fn->name);
    fn->a = n->a;
    fn->b = n->b;
    fn->flags |= NF_STATIC;
    /* 体：表达式形式需要包一层 return */
    if (n->str && strcmp(n->str, "expr") == 0) {
        Node *blk = node_new(S->a, N_BLOCK, n->line, n->col);
        Node *ret = node_new(S->a, N_RETURN, n->line, n->col);
        ret->a = n->c;
        blk->a = ret;
        fn->c = blk;
    } else {
        fn->c = n->c;
    }
    Type *ft = sema_build_func_type(S, fn);
    /* 参数类型必须显式声明 */
    for (Node *p = fn->a; p; p = p->next) {
        if (!p->a) {
            terr(S, p, "E3053", "Lambda 参数 '%s' 需要显式类型", p->name);
            p->type = S->t_any;
        }
    }
    n->info2 = fn;
    *(Node **)vec_push(&S->funcs) = fn;
    return ft;
}

Type *sema_expr(Sema *S, Node *e) {
    if (!e) return S->t_void;
    if (e->type) return (Type *)e->type;
    Type *t = S->t_err;
    switch (e->kind) {
        case N_INT: t = S->t_int; break;
        case N_FLOAT: t = S->t_f64; break;
        case N_STRING: t = S->t_string; break;
        case N_BOOL: t = S->t_bool; break;
        case N_NIL: t = S->t_nil; break;
        case N_THIS: {
            if (!S->cur_class) {
                terr(S, e, "E3054", "'this' 只能在类方法中使用");
                t = S->t_err;
            } else {
                t = S->cur_class->type;
                e->sym = S->cur_func ? S->cur_func->info2 : NULL;
            }
            break;
        }
        case N_SUPER: {
            if (!S->cur_class || !S->cur_class->parent) {
                terr(S, e, "E3055", "'super' 只能在有父类的类中使用");
                t = S->t_err;
            } else {
                t = S->cur_class->parent->type;
                e->sym = S->cur_func ? S->cur_func->info2 : NULL;
            }
            break;
        }
        case N_GROUP: t = sema_expr(S, e->a); break;
        case N_IDENT: {
            Sym *s = sema_lookup(S, S->cur_scope ? S->cur_scope : S->global, e->name);
            if (!s) {
                terr(S, e, "E3056", "未定义的标识符 '%s'", e->name);
                t = S->t_err;
                break;
            }
            e->sym = s;
            if (s->kind == SYM_ENUM_ITEM) {
                t = s->type;
            } else if (s->kind == SYM_FUNC) {
                t = s->type;
            } else if (s->kind == SYM_MODULE) {
                t = S->t_any;
            } else if (s->kind == SYM_CLASS || s->kind == SYM_STRUCT || s->kind == SYM_ENUM ||
                       s->kind == SYM_IFACE) {
                t = S->t_any;   /* 类型名在表达式中仅用于静态成员 */
            } else {
                t = s->type ? s->type : S->t_err;
            }
            break;
        }
        case N_MEMBER: t = member_access(S, e); break;
        case N_PTR_MEMBER: {
            Type *pt = sema_expr(S, e->a);
            if (!pt || pt->kind != TY_PTR || !pt->elem) {
                terr(S, e, "E3057", "'->' 左侧必须是指针类型，实际 '%s'", type_display(pt));
                t = S->t_err;
                break;
            }
            Type *st = pt->elem;
            if (st->kind != TY_STRUCT) {
                terr(S, e, "E3058", "'->' 目标必须是 Struct");
                t = S->t_err;
                break;
            }
            sema_analyze_class(S, st->cls);
            FieldInfo *f = sema_class_find_field(st->cls, e->name);
            if (!f) {
                terr(S, e, "E3059", "Struct '%s' 没有字段 '%s'", st->cls->name, e->name);
                t = S->t_err;
                break;
            }
            e->info = f;
            t = f->type;
            break;
        }
        case N_INDEX: {
            Type *ct = sema_expr(S, e->a);
            Type *it = sema_expr(S, e->b);
            if (!ct) {
                t = S->t_err;
                break;
            }
            if (ct->kind == TY_FIXED_ARRAY) {
                if (!type_is_integer(it)) terr(S, e->b, "E3060", "数组下标必须是整数");
                t = ct->elem;
            } else if (ct->kind == TY_PTR) {
                if (!type_is_integer(it)) terr(S, e->b, "E3060", "指针下标必须是整数");
                t = ct->elem;
            } else if (ct->kind == TY_CLASS && ct->cls && ct->cls->builtin == BI_ARRAY) {
                if (!type_is_integer(it)) terr(S, e->b, "E3060", "数组下标必须是整数");
                t = ct->elem ? ct->elem : S->t_any;
            } else if (ct->kind == TY_CLASS && ct->cls && ct->cls->builtin == BI_MAP) {
                t = ct->elem2 ? ct->elem2 : S->t_any;
                if (ct->elem && !type_assignable(S, ct->elem, it))
                    terr(S, e->b, "E3061", "Map 键类型不匹配：期望 '%s'，实际 '%s'",
                         type_display(ct->elem), type_display(it));
            } else if (ct->kind == TY_STRING) {
                t = S->t_string;
            } else if (ct->kind == TY_ANY) {
                t = S->t_any;
            } else {
                terr(S, e, "E3062", "类型 '%s' 不支持下标访问", type_display(ct));
                t = S->t_err;
            }
            break;
        }
        case N_UNARY: {
            const char *op = e->str;
            Type *at = sema_expr(S, e->a);
            if (!op) break;
            if (strcmp(op, "&") == 0) {
                if (!is_lvalue(e->a)) {
                    terr(S, e, "E3063", "取地址需要可寻址的左值");
                }
                t = ty_ptr(S, at);
            } else if (strcmp(op, "*") == 0) {
                if (!at || at->kind != TY_PTR) {
                    terr(S, e, "E3064", "解引用需要指针类型，实际 '%s'", type_display(at));
                    t = S->t_err;
                } else {
                    t = at->elem ? at->elem : S->t_err;
                }
            } else if (strcmp(op, "!") == 0) {
                if (at && at->kind != TY_BOOL && at->kind != TY_ERR)
                    terr(S, e, "E3065", "'!' 需要 bool，实际 '%s'", type_display(at));
                t = S->t_bool;
            } else if (strcmp(op, "~") == 0) {
                if (!type_is_integer(at)) terr(S, e, "E3066", "'~' 需要整数");
                t = at;
            } else if (strcmp(op, "-") == 0 || strcmp(op, "+") == 0) {
                if (!type_is_numeric(at)) terr(S, e, "E3067", "一元 '%s' 需要数值", op);
                t = at;
            } else if (strcmp(op, "++") == 0 || strcmp(op, "--") == 0) {
                if (!type_is_numeric(at)) terr(S, e, "E3068", "'%s' 需要数值", op);
                if (!is_lvalue(e->a)) terr(S, e, "E3069", "'%s' 需要可写左值", op);
                t = at;
            }
            break;
        }
        case N_POSTFIX: {
            Type *at = sema_expr(S, e->a);
            if (!type_is_numeric(at)) terr(S, e, "E3068", "'%s' 需要数值", e->str);
            if (!is_lvalue(e->a)) terr(S, e, "E3069", "'%s' 需要可写左值", e->str);
            t = at;
            break;
        }
        case N_BINARY: {
            const char *op = e->str;
            if (!op) break;
            if (strcmp(op, "&&") == 0 || strcmp(op, "||") == 0) {
                check_expr_to(S, e->a, S->t_bool, "逻辑运算左操作数");
                check_expr_to(S, e->b, S->t_bool, "逻辑运算右操作数");
                t = S->t_bool;
                break;
            }
            if (strcmp(op, "??") == 0) {
                Type *lt = sema_expr(S, e->a);
                Type *rt = sema_expr(S, e->b);
                if (lt && type_is_nilable(lt)) t = type_equal(lt, rt) || !rt ? lt : (type_assignable(S, lt, rt) ? lt : rt);
                else t = lt;
                if (!t) t = S->t_err;
                break;
            }
            Type *lt = sema_expr(S, e->a);
            Type *rt = sema_expr(S, e->b);
            if (strcmp(op, "+") == 0 && (lt->kind == TY_STRING || rt->kind == TY_STRING)) {
                t = S->t_string;
                break;
            }
            if (strcmp(op, "==") == 0 || strcmp(op, "!=") == 0) {
                if (!type_assignable(S, lt, rt) && !type_assignable(S, rt, lt) &&
                    !(type_is_numeric(lt) && type_is_numeric(rt))) {
                    terr(S, e, "E3070", "比较运算两侧类型不兼容：'%s' 与 '%s'",
                         type_display(lt), type_display(rt));
                }
                t = S->t_bool;
                break;
            }
            if (strcmp(op, "<") == 0 || strcmp(op, ">") == 0 || strcmp(op, "<=") == 0 ||
                strcmp(op, ">=") == 0) {
                if (lt->kind == TY_STRING && rt->kind == TY_STRING) {
                    t = S->t_bool;
                    break;
                }
                t = S->t_bool;
                arith_common(S, lt, rt, e);
                break;
            }
            if (strcmp(op, "&") == 0 || strcmp(op, "|") == 0 || strcmp(op, "^") == 0 ||
                strcmp(op, "<<") == 0 || strcmp(op, ">>") == 0) {
                if (!type_is_integer(lt) || !type_is_integer(rt))
                    terr(S, e, "E3071", "位运算需要整数操作数");
                t = arith_common(S, lt, rt, e);
                break;
            }
            /* 算术 */
            t = arith_common(S, lt, rt, e);
            break;
        }
        case N_ASSIGN: {
            /* 属性赋值优先解析 setter */
            if (e->a->kind == N_MEMBER && !e->a->type) {
                Type *rt = sema_expr(S, e->a->a);
                if (rt && rt->kind == TY_CLASS && rt->cls) {
                    MethodInfo *setter = sema_class_find_property(rt->cls, e->a->name, true);
                    if (setter) {
                        sema_analyze_class(S, rt->cls);
                        e->a->info2 = setter;
                        e->a->info = NULL;
                        e->a->type = setter->fn_type->nparams > 0 ? setter->fn_type->params[0]
                                                                  : S->t_any;
                    }
                }
            }
            Type *lt = sema_expr(S, e->a);
            Type *rt = sema_expr(S, e->b);
            if (!is_lvalue(e->a)) terr(S, e, "E3072", "赋值左侧必须是可写左值");
            if (strcmp(e->str, "=") != 0) {
                if (!type_is_numeric(lt)) terr(S, e, "E3073", "'%s' 需要数值左值", e->str);
                if (!type_is_numeric(rt)) terr(S, e, "E3073", "'%s' 需要数值右值", e->str);
            } else if (!sema_assignable_node(S, lt, e->b, rt)) {
                terr(S, e, "E3074", "赋值类型不匹配：'%s' <- '%s'", type_display(lt),
                     type_display(rt));
            }
            t = lt;
            break;
        }
        case N_TERNARY: {
            check_expr_to(S, e->a, S->t_bool, "三元条件");
            Type *at = sema_expr(S, e->b);
            Type *bt = sema_expr(S, e->c);
            if (type_equal(at, bt)) t = at;
            else if (type_assignable(S, at, bt)) t = at;
            else if (type_assignable(S, bt, at)) t = bt;
            else {
                terr(S, e, "E3075", "三元表达式分支类型不兼容：'%s' 与 '%s'",
                     type_display(at), type_display(bt));
                t = at;
            }
            break;
        }
        case N_CALL: t = call_expr(S, e); break;
        case N_NEW: {
            Type *ct = sema_resolve_type_node(S, e->a);
            e->type = ct;
            if (!ct || (ct->kind != TY_CLASS && ct->kind != TY_STRUCT)) {
                terr(S, e, "'E3076'", "new 目标必须是类类型");
                for (Node *a = e->b; a; a = a->next) sema_expr(S, a);
                t = S->t_err;
                break;
            }
            if (ct->kind == TY_STRUCT) {
                terr(S, e, "E3077", "Struct 使用零初始化声明，不支持 new");
                t = ct;
                break;
            }
            ClassInfo *ci = ct->cls;
            if (ci->is_builtin) {
                /* 内建类构造：Buffer/Set/Map/Vector/List/Task */
                for (Node *a = e->b; a; a = a->next) sema_expr(S, a);
                t = ct;
                e->info = ci;
                break;
            }
            if (sema_is_error_class(ci)) {
                /* Error 派生类：new X(message) */
                int32_t n = node_list_len(e->b);
                if (n > 1) terr(S, e, "E3076", "Error 构造只接受一个 message 参数");
                for (Node *arg = e->b; arg; arg = arg->next) {
                    Type *at = sema_expr(S, arg);
                    if (at && at->kind != TY_STRING && at->kind != TY_ANY)
                        terr(S, arg, "E3076", "Error message 必须是 string");
                }
                e->info = ci;
                t = ct;
                break;
            }
            sema_analyze_class(S, ci);
            /* 找 init 重载 */
            MethodInfo *init = NULL;
            for (int32_t i = 0; i < ci->methods.len; i++) {
                MethodInfo *m = *(MethodInfo **)vec_at(&ci->methods, i);
                if ((m->decl->flags & NF_INIT) && m->owner == ci) {
                    int32_t np = node_list_len(m->decl->a);
                    if (np == node_list_len(e->b)) {
                        init = m;
                        break;
                    }
                    if (!init) init = m;
                }
            }
            if (init) {
                check_args_against(S, e, init->fn_type, "构造函数");
            } else {
                for (Node *a = e->b; a; a = a->next) sema_expr(S, a);
                if (e->b) terr(S, e, "E3078", "类 '%s' 没有匹配的构造函数", ci->name);
            }
            e->info2 = init;
            t = ct;
            break;
        }
        case N_CAST: {
            Type *dt = sema_resolve_type_node(S, e->a);
            Type *st = sema_expr(S, e->b);
            e->type = dt;
            if (!dt) {
                t = S->t_err;
                break;
            }
            bool ok = false;
            if (type_is_numeric(dt) && type_is_numeric(st)) ok = true;
            else if (dt->kind == TY_STRING) ok = true;   /* 任意值 to-string */
            else if (st->kind == TY_STRING && type_is_numeric(dt)) ok = false;
            else if (dt->kind == TY_PTR && (st->kind == TY_PTR || type_is_integer(st))) ok = true;
            else if (st->kind == TY_PTR && type_is_integer(dt)) ok = true;
            else if (dt->kind == TY_ANY || st->kind == TY_ANY) ok = true;
            else if ((dt->kind == TY_CLASS || dt->kind == TY_IFACE) &&
                     (st->kind == TY_CLASS || st->kind == TY_IFACE))
                ok = true;
            else if (dt->kind == TY_ENUM) ok = true;
            else if (type_equal(dt, st)) ok = true;
            if (!ok) terr(S, e, "E3079", "不能把 '%s' 转换为 '%s'", type_display(st),
                          type_display(dt));
            t = dt;
            break;
        }
        case N_AS: {
            Type *dt = sema_resolve_type_node(S, e->b);
            Type *st = sema_expr(S, e->a);
            e->type = dt;
            if (!((dt->kind == TY_CLASS || dt->kind == TY_IFACE) &&
                  (st->kind == TY_CLASS || st->kind == TY_IFACE || st->kind == TY_ANY))) {
                terr(S, e, "E3080", "'as' 只能用于引用类型之间的受检查转换");
            }
            t = dt;
            break;
        }
        case N_IS: {
            sema_resolve_type_node(S, e->b);
            sema_expr(S, e->a);
            t = S->t_bool;
            break;
        }
        case N_ARRAY_LIT: {
            Type *elem = S->t_any;
            bool first = true;
            for (Node *it = e->a; it; it = it->next) {
                Type *it2 = sema_expr(S, it);
                if (first) {
                    elem = it2;
                    first = false;
                } else if (!type_equal(elem, it2)) {
                    if (type_is_numeric(elem) && type_is_numeric(it2))
                        elem = arith_common(S, elem, it2, it);
                    else if (type_assignable(S, elem, it2)) {
                        /* 保持 elem */
                    } else if (type_assignable(S, it2, elem)) {
                        elem = it2;
                    } else {
                        elem = S->t_any;
                    }
                }
            }
            if (first) elem = S->t_any;
            t = sema_array_type(S, elem);
            e->info = elem;
            break;
        }
        case N_MAP_LIT: {
            Type *kt = S->t_string, *vt = S->t_any;
            bool first = true;
            for (Node *en = e->a; en; en = en->next) {
                Type *k = sema_expr(S, en->b);
                Type *v = sema_expr(S, en->a);
                if (first) {
                    kt = k;
                    vt = v;
                    first = false;
                } else {
                    if (type_is_numeric(vt) && type_is_numeric(v) && !type_equal(vt, v))
                        vt = arith_common(S, vt, v, en);
                    else if (!type_assignable(S, vt, v)) vt = S->t_any;
                }
            }
            t = sema_map_type(S, kt, vt);
            break;
        }
        case N_STRUCT_LIT: {
            Type *st = e->type;
            if (!st || st->kind != TY_STRUCT) {
                terr(S, e, "E3081", "结构体字面量需要目标类型");
                for (Node *en = e->a; en; en = en->next) sema_expr(S, en->a);
                t = S->t_err;
                break;
            }
            sema_analyze_class(S, st->cls);
            for (Node *en = e->a; en; en = en->next) {
                FieldInfo *f = sema_class_find_field(st->cls, en->name);
                if (!f) {
                    terr(S, en, "E3082", "Struct '%s' 没有字段 '%s'", st->cls->name, en->name);
                    sema_expr(S, en->a);
                    continue;
                }
                en->info = f;
                check_expr_to(S, en->a, f->type, "字段初始化");
            }
            t = st;
            break;
        }
        case N_LAMBDA: t = lambda_expr(S, e); break;
        case N_RANGE: {
            check_expr_to(S, e->a, S->t_int, "区间起点");
            check_expr_to(S, e->b, S->t_int, "区间终点");
            t = S->t_int;
            break;
        }
        case N_SIZEOF: {
            Type *st = sema_resolve_type_node(S, e->a);
            e->ival = type_size(st);
            e->kind = N_INT;
            e->type = S->t_uint;
            t = S->t_uint;
            break;
        }
        case N_OFFSETOF: {
            Type *st = sema_resolve_type_node(S, e->a);
            if (st->kind != TY_STRUCT) {
                terr(S, e, "E3083", "offsetof 需要 Struct 类型");
                t = S->t_uint;
                break;
            }
            sema_analyze_class(S, st->cls);
            FieldInfo *f = sema_class_find_field(st->cls, e->name);
            if (!f) {
                terr(S, e, "E3084", "Struct '%s' 没有字段 '%s'", st->cls->name, e->name);
                e->ival = 0;
            } else {
                e->ival = f->offset;
            }
            e->kind = N_INT;
            e->type = S->t_uint;
            t = S->t_uint;
            break;
        }
        default:
            terr(S, e, "E3085", "不支持的表达式节点 '%s'", node_kind_name(e->kind));
            t = S->t_err;
            break;
    }
    if (!e->type) e->type = t;
    return (Type *)e->type;
}

/* ============================================================ 语句 */

static Type *infer_struct_lit(Sema *S, Node *init, Type *expected) {
    if (init && init->kind == N_STRUCT_LIT && expected) init->type = expected;
    return sema_expr(S, init);
}

static void stmt_var_decl(Sema *S, Node *d) {
    Type *t = d->a ? sema_resolve_type_node(S, d->a) : NULL;
    if (d->b) {
        /* 结构体字面量需要目标类型 */
        if (d->b->kind == N_STRUCT_LIT && t) d->b->type = t;
        Type *it = sema_expr(S, d->b);
        if (!t) t = it;
        else if (!sema_assignable_node(S, t, d->b, it)) {
            terr(S, d, "E3090", "变量 '%s' 初始化类型不匹配：'%s' <- '%s'", d->name,
                 type_display(t), type_display(it));
        }
    }
    if (!t) t = S->t_any;
    if (t->kind == TY_NIL) t = S->t_any;
    d->type = t;

    Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
    s->name = d->name;
    s->kind = SYM_VAR;
    s->type = t;
    s->decl = d;
    s->is_const = (d->flags & NF_CONST) != 0;
    if (S->cur_func && !S->cur_func->info2 && S->cur_class) {
        /* 静态方法中的 this */
    }
    if (d->flags & NF_STATIC) {
        s->is_global = true;
        *(Node **)vec_push(&S->globals) = d;
    } else {
        int32_t size = type_size(t);
        int32_t align = type_align(t);
        if (type_is_aggregate(t)) s->slot = sema_alloc_slot(S, size, align);
        else s->slot = sema_alloc_slot(S, YI_MAX(8, size), 8);
    }
    d->sym = s;
    sema_define_local(S, s);
}

static void stmt_foreach(Sema *S, Node *f) {
    Type *it = sema_expr(S, f->b);
    Node *v1 = f->a;
    Node *v2 = v1 ? v1->next : NULL;
    Type *vt = S->t_any;
    if (f->b->kind == N_RANGE) {
        vt = S->t_int;
        if (v2) terr(S, f, "E3091", "区间迭代只允许一个变量");
    } else if (it && it->kind == TY_FIXED_ARRAY) {
        vt = it->elem;
    } else if (it && it->kind == TY_CLASS && it->cls && it->cls->is_builtin) {
        BuiltinClass bi = it->cls->builtin;
        if (bi == BI_ARRAY || bi == BI_LIST || bi == BI_SET) {
            vt = it->elem ? it->elem : S->t_any;
            if (v2) terr(S, f, "E3092", "单元素集合迭代只允许一个变量");
        } else if (bi == BI_MAP) {
            vt = it->elem ? it->elem : S->t_any;
            Type *vvt = it->elem2 ? it->elem2 : S->t_any;
            if (v2) {
                Node *d2 = node_new(S->a, N_VAR_DECL, v2->line, v2->col);
                d2->name = v2->name;
                d2->type = vvt;
                v2->type = vvt;
            }
        }
    } else if (it && it->kind == TY_STRING) {
        vt = S->t_string;
    } else if (it && it->kind == TY_ANY) {
        vt = S->t_any;
    } else {
        terr(S, f, "E3093", "类型 '%s' 不可迭代", type_display(it));
    }
    if (v1) {
        v1->type = vt;
        Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        s->name = v1->name;
        s->kind = SYM_VAR;
        s->type = vt;
        s->decl = v1;
        v1->sym = s;
        s->slot = sema_alloc_slot(S, YI_MAX(8, type_size(vt)), 8);
        sema_define_local(S, s);
    }
    if (v2) {
        Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        s->name = v2->name;
        s->kind = SYM_VAR;
        s->type = v2->type ? (Type *)v2->type : S->t_any;
        s->decl = v2;
        v2->sym = s;
        s->slot = sema_alloc_slot(S, 8, 8);
        sema_define_local(S, s);
    }
    sema_scope_enter(S, f);
    S->loop_depth++;
    sema_stmt(S, f->c);
    S->loop_depth--;
    sema_scope_leave(S);
}

static void stmt_switch(Sema *S, Node *sw) {
    Type *st = sema_expr(S, sw->a);
    if (st && !(st->kind == TY_INT || st->kind == TY_ENUM || st->kind == TY_STRING ||
                st->kind == TY_BOOL)) {
        terr(S, sw, "E3094", "switch 只支持整数、枚举与 string，实际 '%s'", type_display(st));
    }
    for (Node *c = sw->b; c; c = c->next) {        for (Node *v = c->a; v; v = v->next) {
            if (v->kind == N_INT) {
                v->type = S->t_int;
                if (st && !(st->kind == TY_INT || st->kind == TY_ENUM || st->kind == TY_BOOL))
                    terr(S, v, "E3095", "case 常量类型与 switch 值不匹配");
            } else if (v->kind == N_STRING) {
                v->type = S->t_string;
                if (st && st->kind != TY_STRING)
                    terr(S, v, "E3095", "case 常量类型与 switch 值不匹配");
            } else {
                Type *vt = sema_expr(S, v);
                if (v->kind == N_IDENT && v->sym && ((Sym *)v->sym)->kind == SYM_ENUM_ITEM) {
                    v->ival = ((Sym *)v->sym)->slot;
                } else if (v->kind == N_MEMBER) {
                    v->ival = ((Sym *)v->sym) ? ((Sym *)v->sym)->slot : 0;
                }
                if (st && vt && !type_assignable(S, st, vt))
                    terr(S, v, "E3095", "case 常量类型不匹配");
            }
        }
        sema_scope_enter(S, c);
        S->switch_depth++;
        for (Node *s = c->b; s; s = s->next) sema_stmt(S, s);
        S->switch_depth--;
        sema_scope_leave(S);
    }
    sw->type = st;
}

static void stmt_try(Sema *S, Node *tr) {
    S->try_depth++;
    sema_scope_enter(S, tr);
    sema_stmt(S, tr->a);
    S->try_depth--;
    sema_scope_leave(S);
    for (Node *c = tr->b; c; c = c->next) {
        Type *ct = sema_resolve_type_node(S, c->a);
        c->type = ct;
        if (ct && ct->kind != TY_CLASS && ct->kind != TY_IFACE && ct->kind != TY_ANY) {
            terr(S, c, "E3096", "catch 类型必须是 Error 派生类或接口");
        }
        sema_scope_enter(S, c);
        Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        s->name = c->name;
        s->kind = SYM_VAR;
        s->type = ct ? ct : S->t_any;
        s->slot = sema_alloc_slot(S, 8, 8);
        s->decl = c;
        c->sym = s;
        sema_define_local(S, s);
        sema_stmt(S, c->b);
        sema_scope_leave(S);
    }
    if (tr->c) {
        sema_scope_enter(S, tr);
        sema_stmt(S, tr->c);
        sema_scope_leave(S);
    }
}

void sema_stmt(Sema *S, Node *s) {
    if (!s) return;
    switch (s->kind) {
        case N_BLOCK: {
            sema_scope_enter(S, s);
            for (Node *st = s->a; st; st = st->next) sema_stmt(S, st);
            sema_scope_leave(S);
            break;
        }
        case N_VAR_DECL: stmt_var_decl(S, s); break;
        case N_EXPR_STMT: sema_expr(S, s->a); break;
        case N_IF: {
            check_expr_to(S, s->a, S->t_bool, "if 条件");
            sema_stmt(S, s->b);
            if (s->c) sema_stmt(S, s->c);
            break;
        }
        case N_WHILE: {
            check_expr_to(S, s->a, S->t_bool, "while 条件");
            S->loop_depth++;
            sema_stmt(S, s->b);
            S->loop_depth--;
            break;
        }
        case N_FOR: {
            sema_scope_enter(S, s);
            if (s->a) {
                if (s->a->kind == N_VAR_DECL) stmt_var_decl(S, s->a);
                else sema_stmt(S, s->a);
            }
            if (s->b) check_expr_to(S, s->b, S->t_bool, "for 条件");
            if (s->c) sema_expr(S, s->c);
            S->loop_depth++;
            sema_stmt(S, s->d);
            S->loop_depth--;
            sema_scope_leave(S);
            break;
        }
        case N_FOREACH: {
            sema_scope_enter(S, s);
            stmt_foreach(S, s);
            sema_scope_leave(S);
            break;
        }
        case N_SWITCH: stmt_switch(S, s); break;
        case N_BREAK:
            if (S->loop_depth == 0 && S->switch_depth == 0)
                terr(S, s, "E3097", "break 必须在循环或 switch 内");
            break;
        case N_CONTINUE:
            if (S->loop_depth == 0) terr(S, s, "E3097", "continue 必须在循环内");
            break;
        case N_RETURN: {
            if (s->a) {
                if (s->a->kind == N_STRUCT_LIT && S->cur_ret) s->a->type = S->cur_ret;
                Type *t = sema_expr(S, s->a);
                if (!sema_assignable_node(S, S->cur_ret, s->a, t))
                    terr(S, s, "E3098", "返回类型不匹配：期望 '%s'，实际 '%s'",
                         type_display(S->cur_ret), type_display(t));
            } else if (S->cur_ret && S->cur_ret->kind != TY_VOID) {
                terr(S, s, "E3099", "缺少返回值，期望 '%s'", type_display(S->cur_ret));
            }
            break;
        }
        case N_THROW: {
            Type *t = sema_expr(S, s->a);
            if (t && t->kind != TY_CLASS && t->kind != TY_ANY)
                terr(S, s, "E3100", "throw 需要 Error 派生类实例，实际 '%s'", type_display(t));
            break;
        }
        case N_TRY: stmt_try(S, s); break;
        case N_DEFER: {
            Type *t = sema_expr(S, s->a);
            (void)t;
            if (!S->cur_func) terr(S, s, "E3101", "defer 只能在函数体内使用");
            break;
        }
        case N_USING: {
            sema_scope_enter(S, s);
            stmt_var_decl(S, s->a);
            Type *t = (Type *)s->a->type;
            if (t && t->kind == TY_CLASS) {
                MethodInfo *m = sema_class_find_method(t->cls, "dispose");
                if (!m) terr(S, s, "E3102", "类型 '%s' 未实现 dispose()，不能用于 using",
                             type_display(t));
            }
            sema_stmt(S, s->b);
            sema_scope_leave(S);
            break;
        }
        case N_UNSAFE: {
            bool old = S->in_unsafe;
            S->in_unsafe = true;
            sema_stmt(S, s->a);
            S->in_unsafe = old;
            break;
        }
        default: terr(S, s, "E3103", "不支持的语句节点 '%s'", node_kind_name(s->kind)); break;
    }
}

/* ============================================================ 函数检查 */

void sema_check_function(Sema *S, Node *fn, ClassInfo *owner) {
    if (!fn->c) return;
    if (!fn->type) sema_build_func_type(S, fn);
    int32_t saved_frame = 0;
    Scope *saved_scope = S->cur_scope;
    Node *saved_func = S->cur_func;
    ClassInfo *saved_class = S->cur_class;
    Type *saved_ret = S->cur_ret;
    (void)saved_frame;

    S->frame_bytes = 0;
    S->cur_func = fn;
    S->cur_class = owner;
    S->cur_ret = ((Type *)fn->type)->ret;
    S->loop_depth = 0;
    S->cur_scope = S->global;
    sema_scope_enter(S, fn);
    /* 参数与 this */
    if (owner) {
        Sym *self = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        self->name = "this";
        self->kind = SYM_VAR;
        self->type = owner->type;
        self->is_const = true;
        self->slot = sema_alloc_slot(S, 8, 8);
        fn->info2 = self;
        sema_define_local(S, self);
    }
    for (Node *p = fn->a; p; p = p->next) {
        Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        s->name = p->name;
        s->kind = SYM_VAR;
        s->type = (Type *)p->type ? (Type *)p->type : S->t_any;
        s->decl = p;
        if (type_is_aggregate(s->type)) s->slot = sema_alloc_slot(S, type_size(s->type), type_align(s->type));
        else s->slot = sema_alloc_slot(S, YI_MAX(8, type_size(s->type)), 8);
        p->info = s;
        sema_define_local(S, s);
    }
    sema_stmt(S, fn->c);
    /* 默认参数表达式需要求值检查 */
    for (Node *p = fn->a; p; p = p->next) {
        if (p->b) sema_expr(S, p->b);
    }
    fn->ival = S->frame_bytes;   /* 回填：局部变量区大小 */
    S->cur_scope = saved_scope;
    S->cur_func = saved_func;
    S->cur_class = saved_class;
    S->cur_ret = saved_ret;
}
