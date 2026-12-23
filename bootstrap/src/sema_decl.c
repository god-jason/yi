/*
 * 语义分析（二）：声明收集、类型布局计算、函数签名、泛型实例调度
 */
#include "sema.h"

#include <ctype.h>

static int32_t align_up(int32_t n, int32_t a) {
    if (a <= 1) return n;
    return (n + a - 1) / a * a;
}

/* ============================================================ 查找辅助 */

FieldInfo *sema_class_find_field(ClassInfo *ci, const char *name) {
    for (ClassInfo *c = ci; c; c = c->parent) {
        for (int32_t i = 0; i < c->fields.len; i++) {
            FieldInfo *f = *(FieldInfo **)vec_at(&c->fields, i);
            if (strcmp(f->name, name) == 0) return f;
        }
    }
    return NULL;
}

MethodInfo *sema_class_find_method(ClassInfo *ci, const char *name) {
    for (ClassInfo *c = ci; c; c = c->parent) {
        for (int32_t i = 0; i < c->methods.len; i++) {
            MethodInfo *m = *(MethodInfo **)vec_at(&c->methods, i);
            if (strcmp(m->name, name) == 0 && !(m->decl->flags & (NF_GET | NF_SET))) return m;
        }
    }
    return NULL;
}

MethodInfo *sema_class_find_property(ClassInfo *ci, const char *name, bool want_set) {
    for (ClassInfo *c = ci; c; c = c->parent) {
        for (int32_t i = 0; i < c->methods.len; i++) {
            MethodInfo *m = *(MethodInfo **)vec_at(&c->methods, i);
            if (strcmp(m->name, name) != 0) continue;
            if (want_set && (m->decl->flags & NF_SET)) return m;
            if (!want_set && (m->decl->flags & NF_GET)) return m;
        }
    }
    return NULL;
}

int32_t sema_class_field_offset(ClassInfo *ci, const char *name) {
    FieldInfo *f = sema_class_find_field(ci, name);
    return f ? f->offset : -1;
}

static bool iface_has_method(ClassInfo *iface, const char *name) {
    for (int32_t i = 0; i < iface->methods_flat.len; i++) {
        MethodInfo *m = *(MethodInfo **)vec_at(&iface->methods_flat, i);
        if (strcmp(m->name, name) == 0) return true;
    }
    return false;
}

bool sema_class_implements(Sema *S, ClassInfo *cls, ClassInfo *iface, Node *at) {
    bool ok = true;
    for (int32_t i = 0; i < iface->methods_flat.len; i++) {
        MethodInfo *im = *(MethodInfo **)vec_at(&iface->methods_flat, i);
        MethodInfo *cm = sema_class_find_method(cls, im->name);
        if (!cm) {
            diag_error(S->diag, S->sf, at ? at->line : 0, at ? at->col : 0, "E3010",
                       "类型 '%s' 未实现接口 '%s' 的方法 '%s'", cls->name, iface->name,
                       im->name);
            ok = false;
        }
    }
    if (ok) {
        /* 同时登记接口表标签，保证描述符中的 id 与表标签成对出现 */
        sema_iface_table_label(S, cls, iface);
    }
    return ok;
}

const char *sema_iface_table_label(Sema *S, ClassInfo *cls, ClassInfo *iface) {
    char key[256];
    snprintf(key, sizeof(key), "%s|%s", cls->name, iface->name);
    const char *exist = (const char *)map_get(&S->iface_tabs, key);
    if (exist) return exist;
    char buf[256];
    snprintf(buf, sizeof(buf), "__itab_%s_%s", cls->mangled, iface->mangled);
    const char *label = arena_strdup(S->a, buf);
    char *k = arena_strdup(S->a, key);
    map_set(&S->iface_tabs, k, (void *)label);
    bool found = false;
    for (int32_t i = 0; i < cls->iface_ids.len; i++) {
        if (*(int32_t *)vec_at(&cls->iface_ids, i) == iface->iface_id) found = true;
    }
    if (!found) *(int32_t *)vec_push(&cls->iface_ids) = iface->iface_id;
    return label;
}

/* 为所有 (具体类, 接口) 组合登记接口表：
 * 保证把对象放进 Vector<接口> / any 后仍可动态派发，
 * 而不依赖代码里是否出现过显式转换。 */
static void register_all_iface_tables(Sema *S) {
    for (int32_t i = 0; i < S->classes.len; i++) {
        ClassInfo *cls = *(ClassInfo **)vec_at(&S->classes, i);
        if (cls->is_iface || cls->is_builtin || !cls->resolved) continue;
        for (int32_t j = 0; j < S->classes.len; j++) {
            ClassInfo *iface = *(ClassInfo **)vec_at(&S->classes, j);
            if (!iface->is_iface || !iface->resolved) continue;
            bool ok = true;
            for (int32_t k = 0; k < iface->methods_flat.len; k++) {
                MethodInfo *im = *(MethodInfo **)vec_at(&iface->methods_flat, k);
                if (!sema_class_find_method(cls, im->name)) {
                    ok = false;
                    break;
                }
            }
            if (ok) sema_iface_table_label(S, cls, iface);
        }
    }
}

/* ============================================================ 常量求值 */

static int64_t const_int_eval(Sema *S, Node *n, bool *ok) {
    if (!n) {
        *ok = false;
        return 0;
    }
    switch (n->kind) {
        case N_INT: return n->ival;
        case N_BOOL: return n->ival;
        case N_GROUP: return const_int_eval(S, n->a, ok);
        case N_UNARY: {
            int64_t v = const_int_eval(S, n->a, ok);
            if (!*ok) return 0;
            if (strcmp(n->str, "-") == 0) return -v;
            if (strcmp(n->str, "~") == 0) return ~v;
            if (strcmp(n->str, "!") == 0) return !v;
            return v;
        }
        case N_BINARY: {
            int64_t a = const_int_eval(S, n->a, ok);
            if (!*ok) return 0;
            int64_t b = const_int_eval(S, n->b, ok);
            if (!*ok) return 0;
            const char *op = n->str;
            if (strcmp(op, "+") == 0) return a + b;
            if (strcmp(op, "-") == 0) return a - b;
            if (strcmp(op, "*") == 0) return a * b;
            if (strcmp(op, "/") == 0) return b ? a / b : 0;
            if (strcmp(op, "%") == 0) return b ? a % b : 0;
            if (strcmp(op, "<<") == 0) return a << b;
            if (strcmp(op, ">>") == 0) return a >> b;
            if (strcmp(op, "&") == 0) return a & b;
            if (strcmp(op, "|") == 0) return a | b;
            if (strcmp(op, "^") == 0) return a ^ b;
            *ok = false;
            return 0;
        }
        case N_IDENT: {
            Sym *s = sema_lookup(S, S->cur_scope ? S->cur_scope : S->global, n->name);
            if (!s) s = sema_lookup(S, S->global, n->name);
            if (s && s->kind == SYM_ENUM_ITEM) return s->slot;
            if (s && s->kind == SYM_VAR && s->is_const && s->decl && s->decl->b)
                return const_int_eval(S, s->decl->b, ok);
            *ok = false;
            return 0;
        }
        case N_MEMBER: {
            /* Enum.MEMBER */
            if (n->a && n->a->kind == N_IDENT) {
                char buf[256];
                snprintf(buf, sizeof(buf), "%s.%s", n->a->name, n->name);
                Sym *s = sema_lookup(S, S->global, buf);
                if (!s) {
                    s = sema_lookup(S, S->global, n->name);
                }
                if (s && s->kind == SYM_ENUM_ITEM) return s->slot;
            }
            *ok = false;
            return 0;
        }
        default: *ok = false; return 0;
    }
}

int64_t sema_const_int(Sema *S, Node *n, bool *ok) {
    bool k = true;
    int64_t v = const_int_eval(S, n, &k);
    *ok = k;
    return v;
}

/* ============================================================ 函数签名 */

static Type *make_func_type(Sema *S, Node *decl);

Type *sema_build_func_type(Sema *S, Node *decl) { return make_func_type(S, decl); }

static Type *make_func_type(Sema *S, Node *decl) {
    Type *ft = ty_new(S, TY_FUNC);
    int32_t np = node_list_len(decl->a);
    ft->params = (Type **)arena_alloc(S->a, sizeof(Type *) * (size_t)(np ? np : 1));
    ft->nparams = np;
    int32_t i = 0;
    for (Node *p = decl->a; p; p = p->next) {
        Type *pt = p->a ? sema_resolve_type_node(S, p->a) : S->t_any;
        if (p->flags & NF_VARARGS) {
            Type *arr = ty_new(S, TY_CLASS);
            ClassInfo *aci = sema_find_class(S, "Vector");
            arr->cls = aci;
            arr->elem = pt;
            arr->name = arena_printf(S->a, "Vector<%s>", type_display(pt));
            pt = arr;
            ft->varargs = true;
        }
        p->type = pt;
        ft->params[i++] = pt;
    }
    ft->ret = decl->b ? sema_resolve_type_node(S, decl->b) : S->t_void;
    decl->type = ft;
    return ft;
}

/* ============================================================ 类分析 */

static void analyze_struct(Sema *S, ClassInfo *ci) {
    Node *d = ci->decl;
    int32_t off = 0;
    int32_t align = 1;
    for (Node *f = d->a; f; f = f->next) {
        Type *ft = sema_resolve_type_node(S, f->a);
        if (!ft || ft->kind == TY_ERR) continue;
        bool allowed = ft->kind == TY_INT || ft->kind == TY_FLOAT || ft->kind == TY_STRUCT ||
                       (ft->kind == TY_FIXED_ARRAY && ft->elem &&
                        (ft->elem->kind == TY_INT || ft->elem->kind == TY_FLOAT ||
                         ft->elem->kind == TY_STRUCT));
        if (!allowed) {
            diag_error(S->diag, S->sf, f->line, f->col, "E3011",
                       "Struct 字段 '%s' 的类型 '%s' 不是固定布局类型", f->name,
                       type_display(ft));
            continue;
        }
        FieldInfo *fi = (FieldInfo *)arena_calloc(S->a, 1, sizeof(FieldInfo));
        fi->name = f->name;
        fi->type = ft;
        fi->decl = f;
        int32_t a = type_align(ft);
        off = align_up(off, a);
        fi->offset = off;
        off += type_size(ft);
        if (a > align) align = a;
        *(FieldInfo **)vec_push(&ci->fields) = fi;
        f->type = ft;
    }
    ci->align = align;
    ci->size = align_up(off, align);
    ci->type->width = ci->size;
}

static void analyze_enum(Sema *S, ClassInfo *ci) {
    Node *d = ci->decl;
    Type *base = d->b ? sema_resolve_type_node(S, d->b) : S->t_i32;
    if (!base || !type_is_integer(base)) {
        diag_error(S->diag, S->sf, d->line, d->col, "E3012", "枚举底层类型必须是整数");
        base = S->t_i32;
    }
    ci->type->width = base->width;
    ci->size = type_size(base);
    ci->align = ci->size;
    int64_t next = 0;
    for (Node *it = d->a; it; it = it->next) {
        int64_t v = next;
        if (it->a) {
            bool ok = false;
            v = sema_const_int(S, it->a, &ok);
            if (!ok) {
                diag_error(S->diag, S->sf, it->line, it->col, "E3013",
                           "枚举成员 '%s' 的值必须是编译期整数常量", it->name);
            }
        }
        it->ival = v;
        next = v + 1;
        Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        s->name = it->name;
        s->kind = SYM_ENUM_ITEM;
        s->type = ci->type;
        s->decl = it;
        s->slot = (int32_t)v;
        s->is_const = true;
        map_set(&S->global->names, s->name, s);
        /* 同时以 Enum.Member 注册 */
        char buf[256];
        snprintf(buf, sizeof(buf), "%s.%s", ci->name, it->name);
        map_set(&S->global->names, arena_strdup(S->a, buf), s);
    }
}

static void analyze_iface(Sema *S, ClassInfo *ci) {
    Node *d = ci->decl;
    /* 先合并内嵌接口 */
    for (Node *m = d->a; m; m = m->next) {
        if (m->kind != N_TYPE_NAME) continue;
        ClassInfo *sub = sema_find_class(S, m->name);
        if (!sub) {
            diag_error(S->diag, S->sf, m->line, m->col, "E3014", "未知接口 '%s'", m->name);
            continue;
        }
        sema_analyze_class(S, sub);
        for (int32_t i = 0; i < sub->methods_flat.len; i++) {
            MethodInfo *sm = *(MethodInfo **)vec_at(&sub->methods_flat, i);
            if (iface_has_method(ci, sm->name)) continue;
            MethodInfo *nm = (MethodInfo *)arena_calloc(S->a, 1, sizeof(MethodInfo));
            *nm = *sm;
            nm->iface_slot = ci->methods_flat.len;
            *(MethodInfo **)vec_push(&ci->methods_flat) = nm;
            *(MethodInfo **)vec_push(&ci->methods) = nm;
        }
    }
    for (Node *m = d->a; m; m = m->next) {
        if (m->kind != N_METHOD_DECL) continue;
        Type *ft = make_func_type(S, m);
        m->type = ft;
        MethodInfo *mi = (MethodInfo *)arena_calloc(S->a, 1, sizeof(MethodInfo));
        mi->name = m->name;
        mi->decl = m;
        mi->fn_type = ft;
        mi->slot = -1;
        mi->iface_slot = ci->methods_flat.len;
        mi->owner = ci;
        *(MethodInfo **)vec_push(&ci->methods_flat) = mi;
        *(MethodInfo **)vec_push(&ci->methods) = mi;
    }
}

static void analyze_class_body(Sema *S, ClassInfo *ci) {
    Node *d = ci->decl;
    ci->parent = NULL;
    if (d->b) {
        Type *pt = sema_resolve_type_node(S, d->b);
        if (pt && pt->cls && !pt->cls->is_iface) {
            ci->parent = pt->cls;
            sema_analyze_class(S, ci->parent);
            /* 继承字段与虚表 */
            for (int32_t i = 0; i < ci->parent->fields.len; i++) {
                FieldInfo *pf = *(FieldInfo **)vec_at(&ci->parent->fields, i);
                *(FieldInfo **)vec_push(&ci->fields) = pf;
            }
            for (int32_t i = 0; i < ci->parent->methods.len; i++) {
                MethodInfo *pm = *(MethodInfo **)vec_at(&ci->parent->methods, i);
                *(MethodInfo **)vec_push(&ci->methods) = pm;
            }
            for (int32_t i = 0; i < ci->parent->iface_ids.len; i++) {
                *(int32_t *)vec_push(&ci->iface_ids) =
                    *(int32_t *)vec_at(&ci->parent->iface_ids, i);
            }
            ci->vtable_count = ci->parent->vtable_count;
        }
    }

    int32_t off = ci->parent ? ci->parent->size : 24;   /* 对象头 24 字节；子类从父类末尾开始 */
    int32_t align = 8;
    for (Node *m = d->a; m; m = m->next) {
        if (m->kind == N_FIELD_DECL) {
            Type *ft = sema_resolve_type_node(S, m->a);
            if (!ft) continue;
            m->type = ft;
            FieldInfo *fi = (FieldInfo *)arena_calloc(S->a, 1, sizeof(FieldInfo));
            fi->name = m->name;
            fi->type = ft;
            fi->decl = m;
            fi->is_static = (m->flags & NF_STATIC) != 0;
            fi->is_weak = (m->flags & NF_WEAK) != 0;
            fi->flags = m->flags;
            fi->owner = ci;
            m->info = fi;
            if (fi->is_static) {
                *(FieldInfo **)vec_push(&ci->statics) = fi;
            } else {
                int32_t a = type_align(ft);
                if (a > 8) a = 8;
                off = align_up(off, a);
                fi->offset = off;
                off += type_size(ft);
                if (off > 0x7FFFFFF) {
                    diag_error(S->diag, S->sf, m->line, m->col, "E3015", "对象布局过大");
                }
                *(FieldInfo **)vec_push(&ci->fields) = fi;
            }
        } else if (m->kind == N_METHOD_DECL) {
            Type *ft = make_func_type(S, m);
            m->type = ft;
            MethodInfo *mi = (MethodInfo *)arena_calloc(S->a, 1, sizeof(MethodInfo));
            mi->name = m->name;
            mi->decl = m;
            mi->fn_type = ft;
            mi->owner = ci;
            mi->is_static = (m->flags & NF_STATIC) != 0;
            mi->slot = -1;
            m->info = mi;
            if (mi->is_static || (m->flags & NF_INIT) || (m->flags & NF_DEINIT)) {
                /* 不进入虚表 */
            } else if (m->flags & NF_OVERRIDE) {
                MethodInfo *base = ci->parent ? sema_class_find_method(ci->parent, m->name) : NULL;
                if (!base) {
                    diag_error(S->diag, S->sf, m->line, m->col, "E3016",
                               "override 的方法 '%s' 在父类中不存在", m->name);
                } else {
                    mi->slot = base->slot;
                    mi->is_override = true;
                    /* 替换虚表槽 */
                    for (int32_t i = 0; i < ci->methods.len; i++) {
                        MethodInfo *em = *(MethodInfo **)vec_at(&ci->methods, i);
                        if (em->slot == mi->slot && em->owner != ci) {
                            *(MethodInfo **)vec_at(&ci->methods, i) = mi;
                            break;
                        }
                    }
                }
            } else {
                MethodInfo *exist = ci->parent ? sema_class_find_method(ci->parent, m->name) : NULL;
                if (exist) {
                    /* 与新一代语言一致：不写 override 也按"覆写"处理（复用同一虚表槽）。
                     * 否则通过基类类型调用会派发到旧实现，自举编译时类体系会走错。 */
                    mi->slot = exist->slot;
                    mi->is_override = true;
                    for (int32_t i = 0; i < ci->methods.len; i++) {
                        MethodInfo *em = *(MethodInfo **)vec_at(&ci->methods, i);
                        if (em->slot == mi->slot && em->owner != ci) {
                            *(MethodInfo **)vec_at(&ci->methods, i) = mi;
                            break;
                        }
                    }
                } else {
                    mi->slot = ci->vtable_count++;
                }
            }
            if (mi->slot >= 0) {
                /* 新方法追加到方法表（继承来的已存在） */
                bool replaced = false;
                for (int32_t i = 0; i < ci->methods.len; i++) {
                    MethodInfo *em = *(MethodInfo **)vec_at(&ci->methods, i);
                    if (em->slot == mi->slot && em->owner == ci) replaced = true;
                }
                if (!replaced) *(MethodInfo **)vec_push(&ci->methods) = mi;
            } else {
                *(MethodInfo **)vec_push(&ci->methods) = mi;
            }
        }
    }
    ci->align = align > 8 ? 8 : align;
    ci->size = align_up(off, 8);
}

ClassInfo *sema_analyze_class(Sema *S, ClassInfo *ci) {
    if (!ci) return NULL;
    if (ci->resolved) return ci;
    if (ci->resolving) {
        diag_error(S->diag, S->sf, ci->decl ? ci->decl->line : 0, ci->decl ? ci->decl->col : 0,
                   "E3018", "类型 '%s' 存在循环依赖", ci->name);
        return ci;
    }
    ci->resolving = true;
    Node *d = ci->decl;
    if (!d) {
        ci->resolved = true;
        ci->resolving = false;
        return ci;
    }
    switch (d->kind) {
        case N_STRUCT_DECL: analyze_struct(S, ci); break;
        case N_ENUM_DECL: analyze_enum(S, ci); break;
        case N_IFACE_DECL: analyze_iface(S, ci); break;
        case N_CLASS_DECL: analyze_class_body(S, ci); break;
        default: break;
    }
    ci->resolved = true;
    ci->resolving = false;
    return ci;
}

/* ============================================================ 声明收集 */

static ClassInfo *new_class_info(Sema *S, Node *decl, SymKind *out_kind) {
    ClassInfo *ci = (ClassInfo *)arena_calloc(S->a, 1, sizeof(ClassInfo));
    ci->name = decl->name;
    ci->mangled = sema_sym_sanitize(S, decl->name);
    ci->decl = decl;
    ci->is_struct = decl->kind == N_STRUCT_DECL;
    ci->is_iface = decl->kind == N_IFACE_DECL;
    vec_init(&ci->fields, sizeof(FieldInfo *));
    vec_init(&ci->methods, sizeof(MethodInfo *));
    vec_init(&ci->statics, sizeof(FieldInfo *));
    vec_init(&ci->ifaces, sizeof(ClassInfo *));
    vec_init(&ci->iface_ids, sizeof(int32_t));
    vec_init(&ci->methods_flat, sizeof(MethodInfo *));
    ci->type = ty_class(S, ci);
    ci->type->name = decl->name;
    if (decl->kind == N_ENUM_DECL) {
        ci->type->kind = TY_ENUM;
        ci->type->width = 32;
    }
    if (ci->is_iface) {
        ci->iface_id = S->next_iface_id++;
        if (ci->iface_id == 0) ci->iface_id = S->next_iface_id++;
    }
    *out_kind = ci->is_iface ? SYM_IFACE
                             : ci->is_struct ? SYM_STRUCT
                                             : (decl->kind == N_ENUM_DECL ? SYM_ENUM : SYM_CLASS);
    *(ClassInfo **)vec_push(&S->classes) = ci;
    return ci;
}

static void declare_top(Sema *S, Node *d) {
    if (!d) return;
    if (d->kind == N_EXPORT || d->kind == N_EXTERN_DECL) {
        declare_top(S, d->a);
        if (d->flags & NF_EXPORT) d->a->flags |= NF_EXPORT;
        if (d->flags & NF_EXTERN) d->a->flags |= NF_EXTERN;
        return;
    }
    switch (d->kind) {
        case N_CLASS_DECL:
        case N_STRUCT_DECL:
        case N_ENUM_DECL:
        case N_IFACE_DECL: {
            SymKind k;
            ClassInfo *ci = new_class_info(S, d, &k);
            Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
            s->name = d->name;
            s->kind = k;
            s->type = ci->type;
            s->decl = d;
            s->info = ci;
            map_set(&S->global->names, s->name, s);
            break;
        }
        case N_ALIAS_DECL: {
            Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
            s->name = d->name;
            s->kind = SYM_ALIAS;
            s->decl = d;
            s->is_const = true;
            map_set(&S->global->names, s->name, s);
            break;
        }
        case N_FUNC_DECL: {
            Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
            s->name = d->name;
            s->kind = SYM_FUNC;
            s->decl = d;
            s->is_global = true;
            Sym *old = (Sym *)map_get(&S->global->names, d->name);
            if (old && old->kind == SYM_FUNC) s->overload_next = old;
            map_set(&S->global->names, d->name, s);
            *(Node **)vec_push(&S->funcs) = d;
            break;
        }
        case N_VAR_DECL: {
            Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
            s->name = d->name;
            s->kind = SYM_VAR;
            s->decl = d;
            s->is_global = true;
            s->is_const = (d->flags & NF_CONST) != 0;
            map_set(&S->global->names, d->name, s);
            *(Node **)vec_push(&S->globals) = d;
            break;
        }
        case N_IMPORT: {
            if (d->name) {
                Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
                s->name = d->name;
                s->kind = SYM_MODULE;
                s->decl = d;
                map_set(&S->global->names, d->name, s);
            }
            break;
        }
        case N_TEST_DECL: *(Node **)vec_push(&S->tests) = d; break;
        default: break;
    }
}

/* 命名导入：把模块成员按名字映射到已注册的内建符号 */
static const char *module_prefix(const char *mod) {
    if (!mod) return NULL;
    if (strcmp(mod, "math") == 0) return "Math";
    if (strcmp(mod, "os") == 0) return "os";
    if (strcmp(mod, "file") == 0) return "File";
    if (strcmp(mod, "time") == 0) return "Date";
    if (strcmp(mod, "io") == 0) return "File";
    return NULL;
}

/* 模块别名：import "net/http" 的末段、import * as ns 的 ns。
 * 别名登记为 SYM_MODULE，成员访问走 member_access 的模块分支。 */
static const char *import_alias(const Node *imp) {
    if (imp->name) return imp->name;          /* import * as ns from "pkg" */
    const char *p = imp->str;
    if (!p) return NULL;
    const char *seg = p;
    for (const char *q = p; *q; q++) {
        if (*q == '/' || *q == '\\') seg = q + 1;
    }
    return seg;
}

static void resolve_imports(Sema *S, Node *program) {
    for (Node *d = program->a; d; d = d->next) {
        Node *imp = d->kind == N_IMPORT ? d : (d->a && d->a->kind == N_IMPORT ? d->a : NULL);
        if (!imp) continue;
        const char *prefix = module_prefix(imp->str);
        /* 所有 import 都登记模块别名（内建命名空间已存在的同名符号不动） */
        const char *alias = import_alias(imp);
        if (alias && alias[0] && !map_get(&S->global->names, alias)) {
            Sym *ms = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
            ms->name = alias;
            ms->kind = SYM_MODULE;
            ms->decl = imp;
            map_set(&S->global->names, alias, ms);
        }
        if (!prefix) continue;
        if (imp->a) {
            for (Node *it = imp->a; it; it = it->next) {
                char buf[256];
                snprintf(buf, sizeof(buf), "%s.%s", prefix, it->name);
                Sym *s = (Sym *)map_get(&S->global->names, buf);
                if (s) {
                    const char *bind = it->str ? it->str : it->name;
                    map_set(&S->global->names, bind, s);
                }
            }
        }
        if (imp->name) {
            Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
            s->name = imp->name;
            s->kind = SYM_MODULE;
            s->decl = imp;
            map_set(&S->global->names, imp->name, s);
        }
    }
}

/* ============================================================ 函数体准备 */

static void declare_params(Sema *S, Node *fn, ClassInfo *owner) {
    Node *p = fn->a;
    if (owner) {
        Sym *self = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        self->name = "this";
        self->kind = SYM_VAR;
        self->type = owner->type;
        self->slot = sema_alloc_slot(S, 8, 8);
        self->is_const = true;
        sema_define_local(S, self);
        fn->info2 = self;
    }
    for (; p; p = p->next) {
        Sym *s = (Sym *)arena_calloc(S->a, 1, sizeof(Sym));
        s->name = p->name;
        s->kind = SYM_VAR;
        s->type = (Type *)p->type;
        s->decl = p;
        s->is_const = false;
        int32_t size = type_size(s->type);
        int32_t align = type_align(s->type);
        if (type_is_aggregate(s->type)) {
            s->slot = sema_alloc_slot(S, size, align);
        } else {
            s->slot = sema_alloc_slot(S, YI_MAX(8, size), 8);
        }
        p->info = s;
        sema_define_local(S, s);
    }
}

void sema_prepare_function(Sema *S, Node *fn, ClassInfo *owner) {
    S->frame_bytes = 0;
    S->cur_func = fn;
    S->cur_class = owner;
    S->cur_ret = (Type *)fn->type ? ((Type *)fn->type)->ret : S->t_void;
    S->loop_depth = 0;
    S->try_depth = 0;
    sema_scope_enter(S, fn);
    declare_params(S, fn, owner);
}

/* ============================================================ sema_run */

static void check_class_methods(Sema *S, ClassInfo *ci) {
    if (!ci->decl || ci->is_builtin) return;
    if (ci->decl->c) return;   /* 泛型原型 */
    for (Node *m = ci->decl->a; m; m = m->next) {
        if (m->kind != N_METHOD_DECL) continue;
        if (!m->c) continue;   /* 接口方法无函数体 */
        sema_check_function(S, m, ci);
    }
}

static void check_global_inits(Sema *S) {
    S->cur_func = NULL;
    S->cur_class = NULL;
    S->cur_scope = S->global;
    for (int32_t i = 0; i < S->globals.len; i++) {
        Node *d = *(Node **)vec_at(&S->globals, i);
        Type *t = d->a ? sema_resolve_type_node(S, d->a) : NULL;
        if (d->b) {
            Type *it = sema_expr(S, d->b);
            if (!t) t = it;
            else if (!type_assignable(S, t, it)) {
                diag_error(S->diag, S->sf, d->line, d->col, "E3020",
                           "全局变量 '%s' 初始化类型不匹配：%s <- %s", d->name, type_display(t),
                           type_display(it));
            }
        }
        if (!t) t = S->t_any;
        d->type = t;
        Sym *s = (Sym *)map_get(&S->global->names, d->name);
        if (s) s->type = t;
    }
}

/* 类字段默认值表达式：必须逐个做类型分析，否则 gen 阶段拿到的节点
 * 没有 type（数组/映射字面量会生成无效指令）。 */
static void check_field_inits(Sema *S) {
    for (int32_t i = 0; i < S->classes.len; i++) {
        ClassInfo *ci = *(ClassInfo **)vec_at(&S->classes, i);
        if (!ci || !ci->decl) continue;
        if (ci->decl->c) continue;   /* 泛型原型：实例化后再查 */
        if (!ci->resolved) sema_analyze_class(S, ci);
        S->cur_class = ci;
        S->cur_func = NULL;
        S->cur_scope = S->global;
        for (int32_t k = 0; k < ci->fields.len; k++) {
            FieldInfo *fi = *(FieldInfo **)vec_at(&ci->fields, k);
            if (!fi || !fi->decl || !fi->decl->b || fi->owner != ci) continue;
            Type *it = sema_expr(S, fi->decl->b);
            if (it && !type_assignable(S, fi->type, it)) {
                diag_error(S->diag, S->sf, fi->decl->line, fi->decl->col, "E3021",
                           "字段 '%s' 的默认值类型不匹配：%s <- %s", fi->name,
                           type_display(fi->type), type_display(it));
            }
        }
    }
    S->cur_class = NULL;
}

bool sema_run(Sema *S, Node *program) {
    /* Pass A：收集类型与函数/变量名 */
    for (Node *d = program->a; d; d = d->next) declare_top(S, d);
    resolve_imports(S, program);

    /* Pass B：类型布局（含泛型实例化过程中新产生的类型） */
    for (int32_t i = 0; i < S->classes.len; i++) {
        ClassInfo *ci = *(ClassInfo **)vec_at(&S->classes, i);
        if (ci->decl && ci->decl->c) continue;   /* 泛型原型：等待实例化 */
        sema_analyze_class(S, ci);
    }

    /* Pass C：全局变量初始化表达式 */
    check_global_inits(S);

    /* Pass C2：类字段默认值表达式 */
    check_field_inits(S);

    /* Pass D：函数签名 */
    for (int32_t i = 0; i < S->funcs.len; i++) {
        Node *f = *(Node **)vec_at(&S->funcs, i);
        if (f->d) continue;   /* 泛型原型 */
        if (!f->type) make_func_type(S, f);
        Sym *s = (Sym *)map_get(&S->global->names, f->name);
        if (s && s->decl == f) s->type = (Type *)f->type;
    }

    /* Pass E：函数体（函数列表可能在泛型实例化时增长） */
    for (int32_t i = 0; i < S->funcs.len; i++) {
        Node *f = *(Node **)vec_at(&S->funcs, i);
        if (!f->c) continue;
        if (f->d) continue;   /* 泛型原型：等待实例化 */
        sema_check_function(S, f, NULL);
    }

    /* Pass E2：测试块体（test "..." { ... }）按无参 void 函数分析 */
    for (int32_t i = 0; i < S->tests.len; i++) {
        Node *t = *(Node **)vec_at(&S->tests, i);
        Node *fn = node_new(S->a, N_FUNC_DECL, t->line, t->col);
        fn->name = arena_printf(S->a, "__test_%d", i);
        fn->c = t->a;
        Type *ft = ty_new(S, TY_FUNC);
        ft->ret = S->t_void;
        fn->type = ft;
        fn->flags |= NF_STATIC;
        sema_check_function(S, fn, NULL);
    }

    /* Pass F：类方法体；实例化出的类型也可能追加 */
    for (int32_t i = 0; i < S->classes.len; i++) {
        ClassInfo *ci = *(ClassInfo **)vec_at(&S->classes, i);
        if (ci->decl && ci->decl->c) continue;
        if (!ci->resolved) sema_analyze_class(S, ci);
        check_class_methods(S, ci);
    }

    register_all_iface_tables(S);

    return S->diag->errors == 0;
}
