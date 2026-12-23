#include "gen.h"

#include <ctype.h>

typedef struct LocalPtr {
    Sym *sym;
    int32_t vreg;
} LocalPtr;

typedef struct ScopeLocals {
    Vec syms;   /* Sym* */
} ScopeLocals;

typedef struct Gen {
    Arena *a;
    Sema *S;
    YirModule *m;
    YirFunc *f;
    Vec locals;      /* LocalPtr */
    Vec scopes;      /* ScopeLocals* */
    Vec owned;       /* int32_t：语句级拥有型临时 */
    Vec breaks;      /* int32_t 目标块 */
    Vec continues;   /* int32_t continue 目标块 */
    Vec loop_marks;  /* int32_t：循环体作用域的清理 mark vreg */
    int32_t base_mark;   /* 函数级清理 mark，-1 表示无 */
    int32_t active_trys;
    ClassInfo *owner;
    Node *fn;
    bool in_thunk;
    int32_t env;
    int32_t thunk_seq;
    int32_t landing_blk;
    const char *fn_prefix;
} Gen;

/* ============================================================ 基础发射 */

static int32_t nv(Gen *G, Type *t) { return yir_new_vreg(G->f, t); }

/* 调用实参数组必须保存在 arena 中（局部数组在函数返回后失效） */
static int32_t *copy_args(Gen *G, int32_t *args, int32_t n) {
    if (n <= 0) return NULL;
    int32_t *p = (int32_t *)arena_alloc(G->a, sizeof(int32_t) * (size_t)n);
    memcpy(p, args, sizeof(int32_t) * (size_t)n);
    return p;
}

static YirInst *ei(Gen *G, YirOp op) { return yir_emit(G->a, G->f, op); }

static int32_t new_block(Gen *G) {
    YirBlock *b = yir_block_new(G->a, G->f);
    return b->id;
}

static void set_block(Gen *G, int32_t id) { G->f->info_cur = id; }

static YirBlock *cb(Gen *G) {
    return *(YirBlock **)vec_at(&G->f->blocks, G->f->info_cur);
}

static bool is_term(YirOp op) {
    return op == YI_BR || op == YI_CONDBR || op == YI_RET || op == YI_RETHROW;
}

static bool blk_terminated(Gen *G) {
    YirBlock *b = cb(G);
    if (!b || b->insts.len == 0) return false;
    YirInst *last = (YirInst *)vec_at(&b->insts, b->insts.len - 1);
    return is_term(last->op);
}

/* 若当前块已终止，开一个新块（不可达代码） */
static void ensure_open(Gen *G) {
    if (blk_terminated(G)) set_block(G, new_block(G));
}

static int32_t emit_const_i(Gen *G, Type *t, int64_t v) {
    int32_t d = nv(G, t);
    YirInst *i = ei(G, YI_CONST_I);
    i->dst = d;
    i->type = t;
    i->imm = v;
    return d;
}

static int32_t emit_alloca(Gen *G, Type *t, int32_t off) {
    int32_t d = nv(G, t);
    YirInst *i = ei(G, YI_ALLOCA);
    i->dst = d;
    i->type = t;
    i->imm = off;
    return d;
}

static int32_t emit_gep(Gen *G, int32_t base, int64_t off, Type *t) {
    int32_t d = nv(G, t);
    YirInst *i = ei(G, YI_GEP);
    i->dst = d;
    i->a = base;
    i->imm = off;
    i->type = t;
    return d;
}

static int32_t emit_load(Gen *G, int32_t addr, Type *t) {
    int32_t d = nv(G, t);
    YirInst *i = ei(G, YI_LOAD);
    i->dst = d;
    i->a = addr;
    i->type = t;
    return d;
}

static void emit_store(Gen *G, int32_t addr, int32_t val, Type *t) {
    YirInst *i = ei(G, YI_STORE);
    i->a = addr;
    i->b = val;
    i->type = t;
}

static void emit_call_c(Gen *G, const char *sym, Type *ret, int32_t *args, int32_t nargs,
                       int32_t dst) {
    YirInst *i = ei(G, YI_CALL_C);
    i->str = sym;
    i->type = ret;
    i->nargs = nargs;
    i->args = copy_args(G, args, nargs);
    i->dst = dst;
    yir_add_extern(G->m, sym);
}

static int32_t call_c(Gen *G, const char *sym, Type *ret, int32_t *args, int32_t nargs) {
    int32_t d = ret && ret->kind != TY_VOID ? nv(G, ret) : -1;
    emit_call_c(G, sym, ret, args, nargs, d);
    return d;
}

/* ============================================================ 局部变量 */

static int32_t find_local(Gen *G, Sym *s) {
    for (int32_t i = 0; i < G->locals.len; i++) {
        LocalPtr *lp = (LocalPtr *)vec_at(&G->locals, i);
        if (lp->sym == s) return lp->vreg;
    }
    return -1;
}

static void add_local(Gen *G, Sym *s, int32_t vreg) {
    LocalPtr *lp = (LocalPtr *)vec_push(&G->locals);
    lp->sym = s;
    lp->vreg = vreg;
}

static int32_t local_ptr(Gen *G, Sym *s) {
    int32_t v = find_local(G, s);
    if (v >= 0) return v;
    int32_t d;
    if (G->in_thunk) {
        d = emit_gep(G, G->env, s->slot, s->type);
    } else {
        d = emit_alloca(G, s->type, s->slot);
    }
    add_local(G, s, d);
    return d;
}

/* ============================================================ 作用域/ARC */

static void scope_push(Gen *G) {
    ScopeLocals *sc = (ScopeLocals *)arena_calloc(G->a, 1, sizeof(ScopeLocals));
    vec_init(&sc->syms, sizeof(Sym *));
    *(ScopeLocals **)vec_push(&G->scopes) = sc;
}

static void scope_pop(Gen *G) {
    if (G->scopes.len == 0) return;
    ScopeLocals *sc = *(ScopeLocals **)vec_at(&G->scopes, G->scopes.len - 1);
    for (int32_t i = sc->syms.len - 1; i >= 0; i--) {
        Sym *s = *(Sym **)vec_at(&sc->syms, i);
        if (!type_is_object(s->type)) continue;
        int32_t addr = find_local(G, s);
        if (addr < 0) continue;
        int32_t v = emit_load(G, addr, s->type);
        YirInst *r = ei(G, YI_RELEASE);
        r->a = v;
        r->type = s->type;
    }
    G->scopes.len--;
}

static void scope_add_local(Gen *G, Sym *s) {
    if (G->scopes.len == 0) return;
    ScopeLocals *sc = *(ScopeLocals **)vec_at(&G->scopes, G->scopes.len - 1);
    *(Sym **)vec_push(&sc->syms) = s;
}

static void release_all_locals(Gen *G) {
    /* 只释放当前仍处于活动作用域的局部变量，避免与块退出的释放重复 */
    for (int32_t i = G->scopes.len - 1; i >= 0; i--) {
        ScopeLocals *sc = *(ScopeLocals **)vec_at(&G->scopes, i);
        for (int32_t k = sc->syms.len - 1; k >= 0; k--) {
            Sym *s = *(Sym **)vec_at(&sc->syms, k);
            if (!type_is_object(s->type)) continue;
            int32_t addr = find_local(G, s);
            if (addr < 0) continue;
            int32_t v = emit_load(G, addr, s->type);
            YirInst *r = ei(G, YI_RELEASE);
            r->a = v;
            r->type = s->type;
        }
    }
}

/* 编译期弹出全部作用域（不发射释放代码） */
static void pop_scopes_silent(Gen *G) { G->scopes.len = 0; }

static void owned_add(Gen *G, int32_t v) { *(int32_t *)vec_push(&G->owned) = v; }

static void owned_flush(Gen *G) {
    for (int32_t i = 0; i < G->owned.len; i++) {
        int32_t v = *(int32_t *)vec_at(&G->owned, i);
        YirInst *r = ei(G, YI_RELEASE);
        r->a = v;
    }
    vec_clear(&G->owned);
}

/* 释放 owned 里从 mark 起的临时：用于"临时只在某个分支块内产生"的场合
 * （如 && / || 的右操作数）。若留到合流块再释放，那条没走过该分支的路径
 * 上这些槽位从未赋值，release 会拿到垃圾指针 → 段错误。 */
static void owned_flush_from(Gen *G, int32_t mark) {
    if (mark < 0 || mark > G->owned.len) return;
    for (int32_t i = mark; i < G->owned.len; i++) {
        int32_t v = *(int32_t *)vec_at(&G->owned, i);
        YirInst *r = ei(G, YI_RELEASE);
        r->a = v;
    }
    G->owned.len = mark;
}

/* ============================================================ 类型转换 */

static int32_t box_value(Gen *G, int32_t v, Type *t) {
    if (t && t->kind == TY_ANY) return v;
    int32_t d = nv(G, G->S->t_any);
    YirInst *i = ei(G, YI_BOX);
    i->dst = d;
    i->a = v;
    i->type = t;
    return d;
}

static int32_t unbox_value(Gen *G, int32_t v, Type *to) {
    if (to && to->kind == TY_ANY) return v;
    int32_t d = nv(G, to);
    YirInst *i = ei(G, YI_UNBOX);
    i->dst = d;
    i->a = v;
    i->type = to;
    return d;
}

static int32_t convert(Gen *G, int32_t v, Type *from, Type *to) {
    if (!to || !from) return v;
    if (type_equal(from, to)) return v;
    if (to->kind == TY_ERR || from->kind == TY_ERR) return v;
    if (to->kind == TY_ANY) return box_value(G, v, from);
    if (from->kind == TY_NIL) return v;
    if (from->kind == TY_ANY) return unbox_value(G, v, to);
    if (to->kind == TY_STRING) {
        int32_t b = box_value(G, v, from);
        int32_t a[1] = {b};
        return call_c(G, "yi_to_string", G->S->t_string, a, 1);
    }
    if (to->kind == TY_CLASS || to->kind == TY_IFACE) return v;   /* 引用转换无运行时动作 */
    if (from->kind == TY_CLASS || from->kind == TY_IFACE) return v;
    if (type_is_numeric(from) && type_is_numeric(to)) {
        int32_t d = nv(G, to);
        YirInst *i = ei(G, YI_CAST);
        i->dst = d;
        i->a = v;
        i->type = to;
        i->str = type_display(from);
        return d;
    }
    if (from->kind == TY_PTR || to->kind == TY_PTR) {
        int32_t d = nv(G, to);
        YirInst *i = ei(G, YI_CAST);
        i->dst = d;
        i->a = v;
        i->type = to;
        return d;
    }
    return v;
}

/* ============================================================ 前向声明 */

static int32_t gen_expr(Gen *G, Node *e);
static void gen_stmt(Gen *G, Node *s);
static int32_t gen_addr(Gen *G, Node *e);
static void gen_store_to(Gen *G, Node *target, int32_t val, Type *vt);

/* ============================================================ 装箱存储 */

/* 生成存储：聚合复制 / 对象 retain / 标量直接写 */
static void store_value(Gen *G, int32_t addr, int32_t val, Type *t, bool release_old) {
    if (!t) return;
    if (t->kind == TY_STRUCT || t->kind == TY_FIXED_ARRAY) {
        YirInst *i = ei(G, YI_MEMCPY);
        i->a = addr;
        i->b = val;
        i->imm = type_size(t);
        return;
    }
    if (t->kind == TY_ANY) {
        /* any 为 16 字节：这里 val 是装箱指针，直接复制 16 字节 */
        YirInst *i = ei(G, YI_MEMCPY);
        i->a = addr;
        i->b = val;
        i->imm = 16;
        return;
    }
    if (type_is_object(t)) {
        YirInst *r = ei(G, YI_RETAIN);
        r->a = val;
        r->type = t;
        if (release_old) {
            int32_t old = emit_load(G, addr, t);
            YirInst *rl = ei(G, YI_RELEASE);
            rl->a = old;
            rl->type = t;
        }
    }
    emit_store(G, addr, val, t);
}

/* ============================================================ 类/类型描述 */

static const char *type_desc_label(Sema *S, ClassInfo *ci) {
    return sema_type_desc_label(S, ci);
}

/* 静态字段存储符号 */
static const char *static_field_symbol(Sema *S, FieldInfo *f) {
    const char *cls = f->owner ? f->owner->mangled : "g";
    return arena_printf(S->a, "_YI_S_%s_%s", cls, f->name);
}

static const char *method_sym_for_slot(Gen *G, ClassInfo *ci, int32_t slot) {
    for (int32_t i = 0; i < ci->methods.len; i++) {
        MethodInfo *m = *(MethodInfo **)vec_at(&ci->methods, i);
        if (m->slot == slot && m->owner) return sema_method_symbol(G->S, m->owner, m->decl);
    }
    return "__yi_missing_method";
}

/* ============================================================ 表达式 */

static bool is_float_type(Type *t) { return t && t->kind == TY_FLOAT; }

static int32_t gen_binary(Gen *G, Node *e) {
    const char *op = e->str;
    Type *rt = (Type *)e->type;

    if (strcmp(op, "&&") == 0 || strcmp(op, "||") == 0) {
        int32_t lhs = gen_expr(G, e->a);
        int32_t blk_rhs = new_block(G);
        int32_t blk_end = new_block(G);
        int32_t res = emit_const_i(G, G->S->t_bool, 0);
        /* 保存左值结果 */
        int32_t tmp = emit_alloca(G, G->S->t_bool, 0);
        emit_store(G, tmp, lhs, G->S->t_bool);
        YirInst *c = ei(G, YI_CONDBR);
        c->a = lhs;
        if (strcmp(op, "&&") == 0) {
            c->label = blk_rhs;
            c->label2 = blk_end;
        } else {
            c->label = blk_end;
            c->label2 = blk_rhs;
        }
        set_block(G, blk_rhs);
        int32_t owned_mark = G->owned.len;
        int32_t rhs = gen_expr(G, e->b);
        emit_store(G, tmp, rhs, G->S->t_bool);
        /* 右操作数的临时只在本块存在：离开本块前必须收尾 */
        owned_flush_from(G, owned_mark);
        int32_t br = new_block(G);
        YirInst *b = ei(G, YI_BR);
        b->label = blk_end;
        (void)br;
        set_block(G, blk_end);
        (void)res;
        int32_t out = emit_load(G, tmp, G->S->t_bool);
        return out;
    }

    if (strcmp(op, "??") == 0) {
        int32_t lhs = gen_expr(G, e->a);
        Type *lt = (Type *)e->a->type;
        int32_t tmp = emit_alloca(G, rt, 0);
        store_value(G, tmp, lhs, rt, false);
        int32_t blk_rhs = new_block(G);
        int32_t blk_end = new_block(G);
        int32_t nul = emit_const_i(G, G->S->t_int, 0);
        int32_t cond = nv(G, G->S->t_bool);
        YirInst *cmp = ei(G, YI_ICMP);
        cmp->dst = cond;
        cmp->a = lhs;
        cmp->b = nul;
        cmp->str = "ne";
        cmp->type = G->S->t_bool;
        (void)lt;
        YirInst *cbr = ei(G, YI_CONDBR);
        cbr->a = cond;
        cbr->label = blk_end;
        cbr->label2 = blk_rhs;
        set_block(G, blk_rhs);
        int32_t rhs = gen_expr(G, e->b);
        store_value(G, tmp, rhs, rt, false);
        YirInst *b = ei(G, YI_BR);
        b->label = blk_end;
        set_block(G, blk_end);
        return emit_load(G, tmp, rt);
    }

    Type *lt = (Type *)e->a->type;
    Type *rh = (Type *)e->b->type;
    int32_t a = gen_expr(G, e->a);
    int32_t b = gen_expr(G, e->b);

    /* 字符串拼接 */
    if (strcmp(op, "+") == 0 && rt && rt->kind == TY_STRING) {
        a = convert(G, a, lt, G->S->t_string);
        b = convert(G, b, rh, G->S->t_string);
        int32_t args[2] = {a, b};
        int32_t d = call_c(G, "yi_string_concat", G->S->t_string, args, 2);
        owned_add(G, d);
        return d;
    }

    /* 比较 */
    if (strcmp(op, "==") == 0 || strcmp(op, "!=") == 0) {
        if (lt && lt->kind == TY_STRING && rh && rh->kind == TY_STRING) {
            int32_t args[2] = {a, b};
            int32_t eq = call_c(G, "yi_string_eq", G->S->t_i64, args, 2);
            int32_t zero = emit_const_i(G, G->S->t_i64, 0);
            int32_t d = nv(G, G->S->t_bool);
            YirInst *i = ei(G, YI_ICMP);
            i->dst = d;
            i->a = eq;
            i->b = zero;
            i->str = strcmp(op, "==") == 0 ? "ne" : "eq";
            i->type = G->S->t_bool;
            return d;
        }
        int32_t d = nv(G, G->S->t_bool);
        YirInst *i = ei(G, YI_ICMP);
        i->dst = d;
        i->a = a;
        i->b = b;
        i->str = strcmp(op, "==") == 0 ? "eq" : "ne";
        i->type = G->S->t_bool;
        return d;
    }

    YirOp yop = YI_ADD;
    bool is_cmp = false;
    const char *pred = "eq";
    if (strcmp(op, "<") == 0) {
        is_cmp = true;
        pred = "slt";
    } else if (strcmp(op, ">") == 0) {
        is_cmp = true;
        pred = "sgt";
    } else if (strcmp(op, "<=") == 0) {
        is_cmp = true;
        pred = "sle";
    } else if (strcmp(op, ">=") == 0) {
        is_cmp = true;
        pred = "sge";
    }

    if (is_cmp) {
        if (lt && lt->kind == TY_STRING) {
            int32_t args[2] = {a, b};
            int32_t c = call_c(G, "yi_string_cmp", G->S->t_i64, args, 2);
            int32_t zero = emit_const_i(G, G->S->t_i64, 0);
            int32_t d = nv(G, G->S->t_bool);
            YirInst *i = ei(G, YI_ICMP);
            i->dst = d;
            i->a = c;
            i->b = zero;
            i->str = pred;
            i->type = G->S->t_bool;
            return d;
        }
        if (is_float_type(lt) || is_float_type(rh)) {
            a = convert(G, a, lt, G->S->t_f64);
            b = convert(G, b, rh, G->S->t_f64);
            int32_t d = nv(G, G->S->t_bool);
            YirInst *i = ei(G, YI_FCMP);
            i->dst = d;
            i->a = a;
            i->b = b;
            i->str = strcmp(pred, "slt") == 0 ? "olt"
                      : strcmp(pred, "sgt") == 0 ? "ogt"
                      : strcmp(pred, "sle") == 0 ? "ole"
                                                 : "oge";
            i->type = G->S->t_bool;
            return d;
        }
        int32_t d = nv(G, G->S->t_bool);
        YirInst *i = ei(G, YI_ICMP);
        i->dst = d;
        i->a = a;
        i->b = b;
        bool uns = lt && lt->kind == TY_INT && lt->is_unsigned;
        if (uns) {
            i->str = strcmp(pred, "slt") == 0 ? "ult"
                      : strcmp(pred, "sgt") == 0 ? "ugt"
                      : strcmp(pred, "sle") == 0 ? "ule"
                                                 : "uge";
        } else {
            i->str = pred;
        }
        i->type = G->S->t_bool;
        return d;
    }

    if (strcmp(op, "+") == 0) yop = YI_ADD;
    else if (strcmp(op, "-") == 0) yop = YI_SUB;
    else if (strcmp(op, "*") == 0) yop = YI_MUL;
    else if (strcmp(op, "/") == 0) yop = YI_DIV;
    else if (strcmp(op, "%") == 0) yop = YI_REM;
    else if (strcmp(op, "&") == 0) yop = YI_AND;
    else if (strcmp(op, "|") == 0) yop = YI_OR;
    else if (strcmp(op, "^") == 0) yop = YI_XOR;
    else if (strcmp(op, "<<") == 0) yop = YI_SHL;
    else if (strcmp(op, ">>") == 0) yop = YI_SHR;
    else yop = YI_ADD;

    Type *ct = rt;
    if (is_float_type(lt) || is_float_type(rh)) {
        ct = ct && ct->kind == TY_FLOAT ? ct : G->S->t_f64;
        a = convert(G, a, lt, ct);
        b = convert(G, b, rh, ct);
    } else {
        if (!ct) ct = lt;
    }
    int32_t d = nv(G, ct);
    YirInst *i = ei(G, yop);
    i->dst = d;
    i->a = a;
    i->b = b;
    i->type = ct;
    return d;
}

static int32_t gen_call(Gen *G, Node *e) {
    Node *callee = e->a;
    Type *rt = (Type *)e->type;

    /* 内建 print */
    if (callee->kind == N_IDENT && callee->name && strcmp(callee->name, "print") == 0) {
        bool first = true;
        for (Node *a = e->b; a; a = a->next) {
            Type *at = (Type *)a->type;
            int32_t v = gen_expr(G, a);
            int32_t boxed = box_value(G, v, at);
            if (!first) {
                const char *sp = yir_add_string(G->m, " ");
                int32_t spv = nv(G, G->S->t_string);
                YirInst *ci = ei(G, YI_CONST_STR);
                ci->dst = spv;
                ci->str = sp;
                ci->type = G->S->t_string;
                int32_t spargs[1] = {spv};
                call_c(G, "yi_print_str", G->S->t_void, spargs, 1);
            }
            first = false;
            int32_t args[1] = {boxed};
            call_c(G, "yi_print_value", G->S->t_void, args, 1);
        }
        call_c(G, "yi_print_nl", G->S->t_void, NULL, 0);
        return -1;
    }

    /* super(args)：调用父类构造函数（语义层已在 callee->info2 填好父类 init） */
    if (callee->kind == N_SUPER) {
        /* 用 G->owner 而不是 S->cur_class：构造函数体独立发射时不设置 cur_class */
        ClassInfo *cur = G->owner ? G->owner : G->S->cur_class;
        if (!cur || !cur->parent) return -1;
        ClassInfo *parent = cur->parent;
        MethodInfo *init = (MethodInfo *)callee->info2;
        int32_t args[16];
        int32_t n = 0;
        /* callee->sym 是当前方法的 self 符号，直接求值得到自指针 */
        args[n++] = gen_expr(G, callee);
        Type *ft = init ? init->fn_type : NULL;
        int32_t i = 0;
        for (Node *a = e->b; a; a = a->next, i++) {
            Type *at = (Type *)a->type;
            int32_t v = gen_expr(G, a);
            Type *pt = (ft && i < ft->nparams) ? ft->params[i] : at;
            args[n++] = convert(G, v, at, pt);
        }
        YirInst *ci = ei(G, YI_CALL);
        ci->str = init ? sema_method_symbol(G->S, parent, init->decl)
                       : arena_printf(G->S->a, "_YI_M_%s_init", parent->mangled);
        ci->type = G->S->t_void;
        ci->dst = -1;
        ci->nargs = n;
        ci->args = copy_args(G, args, n);
        return -1;
    }

    /* 内建函数 */
    if (e->info) {
        BuiltinFn *bf = (BuiltinFn *)e->info;
        Type *ft = bf->type;
        int32_t args[16];
        int32_t n = 0;
        if (ft->nparams > 16) return -1;
        int32_t i = 0;
        for (Node *a = e->b; a; a = a->next, i++) {
            Type *at = (Type *)a->type;
            int32_t v = gen_expr(G, a);
            Type *pt = i < ft->nparams ? ft->params[i] : G->S->t_any;
            if (ft->varargs && i >= ft->nparams - 1) pt = G->S->t_any;
            args[n++] = convert(G, v, at, pt);
        }
        int32_t d = call_c(G, bf->cname, rt, args, n);
        if (d >= 0 && type_is_object(rt)) owned_add(G, d);
        return rt && rt->kind == TY_VOID ? -1 : d;
    }

    /* 方法调用 */
    if (callee->kind == N_MEMBER && callee->info2) {
        void *info2 = callee->info2;
        Type *recv = (Type *)callee->a->type;
        int32_t self = gen_expr(G, callee->a);
        int32_t args[16];
        int32_t n = 0;
        args[n++] = self;
        Type *ft = NULL;
        bool is_builtin = false;
        if (recv && recv->kind == TY_STRING) {
            /* BuiltinFn */
            BuiltinFn *bf = (BuiltinFn *)info2;
            is_builtin = true;
            ft = bf->type;
            int32_t i = 1;
            for (Node *a = e->b; a; a = a->next, i++) {
                Type *at = (Type *)a->type;
                int32_t v = gen_expr(G, a);
                Type *pt = i < ft->nparams ? ft->params[i] : G->S->t_any;
                args[n++] = convert(G, v, at, pt);
            }
            int32_t d = call_c(G, bf->cname, rt, args, n);
            if (d >= 0 && type_is_object(rt)) owned_add(G, d);
            return rt && rt->kind == TY_VOID ? -1 : d;
        }
        if (recv && recv->kind == TY_CLASS && recv->cls && recv->cls->is_builtin) {
            BuiltinFn *bf = (BuiltinFn *)info2;
            is_builtin = true;
            ft = bf->type;
            int32_t i = 1;
            for (Node *a = e->b; a; a = a->next, i++) {
                Type *at = (Type *)a->type;
                int32_t v = gen_expr(G, a);
                Type *pt = i < ft->nparams ? ft->params[i] : G->S->t_any;
                args[n++] = convert(G, v, at, pt);
            }
            int32_t d = call_c(G, bf->cname, rt, args, n);
            if (d >= 0 && type_is_object(rt)) owned_add(G, d);
            return rt && rt->kind == TY_VOID ? -1 : d;
        }
        MethodInfo *mi = (MethodInfo *)info2;
        ft = mi->fn_type;
        int32_t i = 1;
        for (Node *a = e->b; a; a = a->next, i++) {
            Type *at = (Type *)a->type;
            int32_t v = gen_expr(G, a);
            Type *pt = (i - 1) < ft->nparams ? ft->params[i - 1] : G->S->t_any;
            if (ft->varargs && (i - 1) >= ft->nparams - 1) pt = G->S->t_any;
            args[n++] = convert(G, v, at, pt);
        }
        if (mi->is_static) {
            int32_t d = rt && rt->kind != TY_VOID ? nv(G, rt) : -1;
            YirInst *ci = ei(G, YI_CALL);
            ci->str = sema_method_symbol(G->S, mi->owner, mi->decl);
            ci->type = rt;
            ci->dst = d;
            ci->nargs = n - 1;
            ci->args = copy_args(G, args + 1, n - 1);
            if (d >= 0 && type_is_object(rt)) owned_add(G, d);
            return d;
        }
        if (recv && recv->kind == TY_IFACE) {
            int32_t d = rt && rt->kind != TY_VOID ? nv(G, rt) : -1;
            int32_t iface_id = recv->cls ? recv->cls->iface_id : 0;
            int32_t slot = mi->iface_slot;
            YirInst *ci = ei(G, YI_CALL_IFACE);
            ci->a = self;
            ci->imm = iface_id;
            ci->imm2 = slot;
            ci->type = rt;
            ci->dst = d;
            ci->nargs = n;
            ci->args = copy_args(G, args, n);
            if (d >= 0 && type_is_object(rt)) owned_add(G, d);
            return d;
        }
        if (mi->slot < 0) {
            /* init/deinit 等直接调用 */
            int32_t d = rt && rt->kind != TY_VOID ? nv(G, rt) : -1;
            YirInst *ci = ei(G, YI_CALL);
            ci->str = sema_method_symbol(G->S, mi->owner, mi->decl);
            ci->type = rt;
            ci->dst = d;
            ci->nargs = n;
            ci->args = copy_args(G, args, n);
            if (d >= 0 && type_is_object(rt)) owned_add(G, d);
            return d;
        }
        int32_t d = rt && rt->kind != TY_VOID ? nv(G, rt) : -1;
        YirInst *ci = ei(G, YI_CALL_VIRT);
        ci->a = self;
        ci->imm = mi->slot;
        ci->type = rt;
        ci->dst = d;
        ci->nargs = n;
        ci->args = copy_args(G, args, n);
        if (d >= 0 && type_is_object(rt)) owned_add(G, d);
        return d;
    }

    /* 直接函数 / 泛型实例 */
    Node *target = (Node *)e->info2;
    Sym *fs = (Sym *)e->sym;
    Node *decl = target ? target : (fs ? fs->decl : NULL);
    if (fs && fs->kind == SYM_VAR) decl = NULL;   /* 函数变量：间接调用 */
    Type *ft = (Type *)(decl ? decl->type : (fs ? fs->type : NULL));
    int32_t args[16];
    int32_t n = 0;
    int32_t i = 0;
    for (Node *a = e->b; a; a = a->next, i++) {
        Type *at = (Type *)a->type;
        int32_t v = gen_expr(G, a);
        Type *pt = (ft && i < ft->nparams) ? ft->params[i] : G->S->t_any;
        args[n++] = convert(G, v, at, pt);
    }
    if (!decl) {
        /* 回调调用 */
        int32_t fnv = gen_expr(G, callee);
        int32_t d = rt && rt->kind != TY_VOID ? nv(G, rt) : -1;
        YirInst *ci = ei(G, YI_CALL_IND);
        ci->a = fnv;
        ci->type = rt;
        ci->dst = d;
        ci->nargs = n;
        ci->args = copy_args(G, args, n);
        return d;
    }
    const char *sym;
    if (decl->flags & NF_EXTERN) {
        sym = decl->str ? decl->str : decl->name;
        yir_add_extern(G->m, sym);
    } else if (target) {
        sym = arena_printf(G->S->a, "_YI_F_%s_%s", G->S->module ? G->S->module : "m",
                           target->name);
        for (Node *p = decl->a; p; p = p->next) {
            Type *pt = (Type *)p->type;
            char buf[64];
            snprintf(buf, sizeof(buf), "_%s", sema_type_code(G->S, pt));
            size_t need = strlen(sym) + strlen(buf) + 1;
            char *nb = (char *)arena_alloc(G->S->a, need);
            snprintf(nb, need, "%s%s", sym, buf);
            sym = nb;
        }
    } else {
        sym = sema_func_symbol(G->S, decl);
    }
    int32_t d = rt && rt->kind != TY_VOID ? nv(G, rt) : -1;
    YirInst *ci = ei(G, YI_CALL);
    ci->str = sym;
    ci->type = rt;
    ci->dst = d;
    ci->nargs = n;
    ci->args = copy_args(G, args, n);
    if (d >= 0 && type_is_object(rt)) owned_add(G, d);
    return d;
}

static int32_t gen_new(Gen *G, Node *e) {
    Type *ct = (Type *)e->type;
    if (!ct || ct->kind != TY_CLASS) return emit_const_i(G, G->S->t_int, 0);
    ClassInfo *ci = ct->cls;
    if (sema_is_error_class(ci)) {
        const char *desc = type_desc_label(G->S, ci);
        int32_t dv = nv(G, ty_ptr(G->S, G->S->t_void));
        YirInst *da = ei(G, YI_GLOBAL_ADDR);
        da->dst = dv;
        da->str = desc;
        da->type = ty_ptr(G->S, G->S->t_void);
        int32_t msgv = emit_const_i(G, G->S->t_int, 0);
        if (e->b) {
            msgv = gen_expr(G, e->b);
            msgv = convert(G, msgv, (Type *)e->b->type, G->S->t_string);
        }
        int32_t args[2] = {dv, msgv};
        int32_t d = call_c(G, "yi_error_new", ct, args, 2);
        owned_add(G, d);
        return d;
    }
    if (ci->is_builtin) {
        const char *fn = NULL;
        switch (ci->builtin) {
            case BI_ARRAY:
            case BI_LIST: fn = "yi_array_new"; break;
            case BI_MAP: fn = "yi_map_new"; break;
            case BI_SET: fn = "yi_set_new"; break;
            case BI_BUFFER: fn = "yi_buffer_new"; break;
            case BI_TASK: fn = "yi_array_new"; break;
            default: fn = NULL; break;
        }
        if (!fn) {
            for (Node *a = e->b; a; a = a->next) gen_expr(G, a);
            return emit_const_i(G, G->S->t_int, 0);
        }
        /* 集合初值参数：new Set<int>(...) 少见，忽略额外参数求值 */
        for (Node *a = e->b; a; a = a->next) gen_expr(G, a);
        int32_t d = call_c(G, fn, ct, NULL, 0);
        owned_add(G, d);
        return d;
    }
    const char *desc = type_desc_label(G->S, ci);
    YirInst *ni = ei(G, YI_NEW);
    ni->dst = nv(G, ct);
    ni->str = desc;
    ni->type = ct;
    int32_t obj = ni->dst;
    owned_add(G, obj);
    /* 初始化函数：无 init 时也要调用，以写入字段默认值 */
    MethodInfo *init = (MethodInfo *)e->info2;
    int32_t args[16];
    int32_t n = 0;
    args[n++] = obj;
    {
        Type *ft = init ? init->fn_type : NULL;
        int32_t i = 1;
        for (Node *a = e->b; a; a = a->next, i++) {
            Type *at = (Type *)a->type;
            int32_t v = gen_expr(G, a);
            Type *pt = (ft && (i - 1) < ft->nparams) ? ft->params[i - 1] : G->S->t_any;
            args[n++] = convert(G, v, at, pt);
        }
        YirInst *ci2 = ei(G, YI_CALL);
        ci2->str = init ? sema_method_symbol(G->S, ci, init->decl)
                        : arena_printf(G->S->a, "_YI_M_%s_init", ci->mangled);
        ci2->type = G->S->t_void;
        ci2->nargs = n;
        ci2->args = copy_args(G, args, n);
    }
    return obj;
}

static int32_t gen_expr(Gen *G, Node *e) {
    if (!e) return emit_const_i(G, G->S->t_int, 0);
    Type *t = (Type *)e->type;
    switch (e->kind) {
        case N_INT: {
            Type *it = t ? t : G->S->t_int;
            if (it->kind == TY_FLOAT) {
                int32_t d = nv(G, it);
                YirInst *i = ei(G, YI_CONST_F);
                i->dst = d;
                i->type = it;
                i->fimm = (double)e->ival;
                return d;
            }
            return emit_const_i(G, it, e->ival);
        }
        case N_FLOAT: return ({
            int32_t d = nv(G, t);
            YirInst *i = ei(G, YI_CONST_F);
            i->dst = d;
            i->type = t;
            i->fimm = e->fval;
            d;
        });
        case N_BOOL: return emit_const_i(G, G->S->t_bool, e->ival ? 1 : 0);
        case N_NIL: return emit_const_i(G, G->S->t_int, 0);
        case N_STRING: {
            const char *lit = yir_add_string(G->m, e->str ? e->str : "");
            int32_t d = nv(G, G->S->t_string);
            YirInst *i = ei(G, YI_CONST_STR);
            i->dst = d;
            i->str = lit;
            i->type = G->S->t_string;
            return d;
        }
        case N_GROUP: return gen_expr(G, e->a);
        case N_THIS:
        case N_SUPER:
        case N_IDENT: {
            Sym *s = (Sym *)e->sym;
            if (!s) return emit_const_i(G, G->S->t_int, 0);
            if (s->kind == SYM_ENUM_ITEM) return emit_const_i(G, s->type, s->slot);
            if (s->kind == SYM_FUNC || s->kind == SYM_BUILTIN) {
                Node *decl = s->decl;
                const char *sym =
                    decl && (decl->flags & NF_EXTERN) && decl->str
                        ? decl->str
                        : (decl ? sema_func_symbol(G->S, decl)
                                : (s->info ? ((BuiltinFn *)s->info)->cname : s->name));
                int32_t d = nv(G, s->type);
                YirInst *i = ei(G, YI_FUNC_ADDR);
                i->dst = d;
                i->str = sym;
                i->type = s->type;
                return d;
            }
            if (s->kind == SYM_CLASS || s->kind == SYM_STRUCT || s->kind == SYM_ENUM ||
                s->kind == SYM_IFACE || s->kind == SYM_MODULE) {
                return emit_const_i(G, G->S->t_int, 0);
            }
            if (s->is_global) {
                int32_t addr = nv(G, t);
                YirInst *i = ei(G, YI_GLOBAL_ADDR);
                i->dst = addr;
                i->str = s->name;
                i->type = s->type;
                if (s->type && (s->type->kind == TY_STRUCT || s->type->kind == TY_FIXED_ARRAY))
                    return addr;
                return emit_load(G, addr, s->type);
            }
            int32_t addr = local_ptr(G, s);
            if (s->type && (s->type->kind == TY_STRUCT || s->type->kind == TY_FIXED_ARRAY ||
                            s->type->kind == TY_ANY))
                return addr;
            return emit_load(G, addr, s->type);
        }
        case N_MEMBER: {
            /* 枚举成员 */
            if (e->sym && ((Sym *)e->sym)->kind == SYM_ENUM_ITEM)
                return emit_const_i(G, ((Sym *)e->sym)->type, ((Sym *)e->sym)->slot);
            /* 静态字段 */
            if (e->info && ((FieldInfo *)e->info)->is_static && !e->info2) {
                FieldInfo *f = (FieldInfo *)e->info;
                int32_t addr = nv(G, f->type);
                YirInst *i = ei(G, YI_GLOBAL_ADDR);
                i->dst = addr;
                i->str = static_field_symbol(G->S, f);
                i->type = f->type;
                return emit_load(G, addr, f->type);
            }
            /* 属性 getter / 内建属性 */
            if (e->info2) {
                void *i2 = e->info2;
                Type *recv = (Type *)e->a->type;
                if (recv && (recv->kind == TY_STRING ||
                             (recv->kind == TY_CLASS && recv->cls && recv->cls->is_builtin))) {
                    BuiltinFn *bf = (BuiltinFn *)i2;
                    int32_t self = gen_expr(G, e->a);
                    int32_t args[1] = {self};
                    int32_t d = call_c(G, bf->cname, (Type *)e->type, args, 1);
                    return d;
                }
                MethodInfo *mi = (MethodInfo *)i2;
                Type *rt = mi->fn_type->ret;
                int32_t self = gen_expr(G, e->a);
                int32_t args[1] = {self};
                int32_t d = nv(G, rt);
                YirInst *ci = ei(G, YI_CALL_VIRT);
                ci->a = self;
                ci->imm = mi->slot;
                ci->type = rt;
                ci->dst = d;
                ci->nargs = 1;
                ci->args = copy_args(G, args, 1);
                if (type_is_object(rt)) owned_add(G, d);
                return d;
            }
            /* 实例字段 */
            FieldInfo *f = (FieldInfo *)e->info;
            if (!f) return emit_const_i(G, G->S->t_int, 0);
            int32_t base = gen_expr(G, e->a);
            Type *recv = (Type *)e->a->type;
            int32_t addr = emit_gep(G, base, f->offset, f->type);
            if (f->type && (f->type->kind == TY_STRUCT || f->type->kind == TY_FIXED_ARRAY))
                return addr;
            (void)recv;
            return emit_load(G, addr, f->type);
        }
        case N_PTR_MEMBER: {
            FieldInfo *f = (FieldInfo *)e->info;
            int32_t base = gen_expr(G, e->a);
            int32_t addr = emit_gep(G, base, f->offset, f->type);
            if (f->type && (f->type->kind == TY_STRUCT || f->type->kind == TY_FIXED_ARRAY))
                return addr;
            return emit_load(G, addr, f->type);
        }
        case N_INDEX: {
            Type *ct = (Type *)e->a->type;
            if (ct && (ct->kind == TY_FIXED_ARRAY || ct->kind == TY_PTR)) {
                int32_t base = gen_expr(G, e->a);
                int32_t idx = gen_expr(G, e->b);
                int32_t esz = type_size(ct->elem);
                int32_t scaled = nv(G, G->S->t_int);
                int32_t eszv = emit_const_i(G, G->S->t_int, esz);
                YirInst *m = ei(G, YI_MUL);
                m->dst = scaled;
                m->a = idx;
                m->b = eszv;
                m->type = G->S->t_int;
                int32_t addr = nv(G, ct->elem);
                YirInst *g = ei(G, YI_GEP);
                g->dst = addr;
                g->a = base;
                g->b = scaled;
                g->type = ct->elem;
                if (ct->elem && (ct->elem->kind == TY_STRUCT || ct->elem->kind == TY_FIXED_ARRAY))
                    return addr;
                return emit_load(G, addr, ct->elem);
            }
            if (ct && ct->kind == TY_CLASS && ct->cls && ct->cls->builtin == BI_ARRAY) {
                int32_t arr = gen_expr(G, e->a);
                int32_t idx = gen_expr(G, e->b);
                int32_t args[2] = {arr, idx};
                int32_t box = call_c(G, "yi_array_get_box", G->S->t_any, args, 2);
                if (!box || box < 0) return emit_const_i(G, G->S->t_int, 0);
                return unbox_value(G, box, t);
            }
            if (ct && ct->kind == TY_CLASS && ct->cls && ct->cls->builtin == BI_MAP) {
                int32_t mv = gen_expr(G, e->a);
                int32_t kv = gen_expr(G, e->b);
                int32_t kb = box_value(G, kv, (Type *)e->b->type);
                int32_t args[2] = {mv, kb};
                int32_t box = call_c(G, "yi_map_get_box", G->S->t_any, args, 2);
                return unbox_value(G, box, t);
            }
            if (ct && ct->kind == TY_STRING) {
                int32_t s = gen_expr(G, e->a);
                int32_t i = gen_expr(G, e->b);
                int32_t args[2] = {s, i};
                int32_t d = call_c(G, "yi_string_at", G->S->t_string, args, 2);
                owned_add(G, d);
                return d;
            }
            return emit_const_i(G, G->S->t_int, 0);
        }
        case N_BINARY: return gen_binary(G, e);
        case N_UNARY: {
            const char *op = e->str;
            if (strcmp(op, "&") == 0) return gen_addr(G, e->a);
            if (strcmp(op, "*") == 0) {
                int32_t p = gen_expr(G, e->a);
                Type *pt = (Type *)e->a->type;
                Type *et = pt && pt->elem ? pt->elem : t;
                if (et && (et->kind == TY_STRUCT || et->kind == TY_FIXED_ARRAY)) return p;
                return emit_load(G, p, et);
            }
            if (strcmp(op, "++") == 0 || strcmp(op, "--") == 0) {
                int32_t addr = gen_addr(G, e->a);
                int32_t old = emit_load(G, addr, t);
                int32_t one = is_float_type(t) ? ({
                    int32_t d = nv(G, t);
                    YirInst *i = ei(G, YI_CONST_F);
                    i->dst = d;
                    i->type = t;
                    i->fimm = 1.0;
                    d;
                })
                                             : emit_const_i(G, t, 1);
                int32_t nvv = nv(G, t);
                YirInst *i = ei(G, strcmp(op, "++") == 0 ? YI_ADD : YI_SUB);
                i->dst = nvv;
                i->a = old;
                i->b = one;
                i->type = t;
                emit_store(G, addr, nvv, t);
                return nvv;
            }
            int32_t v = gen_expr(G, e->a);
            Type *vt = (Type *)e->a->type;
            if (strcmp(op, "!") == 0) {
                int32_t d = nv(G, G->S->t_bool);
                int32_t zero = emit_const_i(G, G->S->t_int, 0);
                YirInst *i = ei(G, YI_ICMP);
                i->dst = d;
                i->a = v;
                i->b = zero;
                i->str = "eq";
                i->type = G->S->t_bool;
                return d;
            }
            if (strcmp(op, "~") == 0) {
                int32_t d = nv(G, t);
                YirInst *i = ei(G, YI_NOT);
                i->dst = d;
                i->a = v;
                i->type = t;
                return d;
            }
            if (strcmp(op, "-") == 0) {
                if (is_float_type(vt)) {
                    int32_t z = nv(G, vt);
                    YirInst *c0 = ei(G, YI_CONST_F);
                    c0->dst = z;
                    c0->type = vt;
                    c0->fimm = 0.0;
                    int32_t d = nv(G, vt);
                    YirInst *i = ei(G, YI_SUB);
                    i->dst = d;
                    i->a = z;
                    i->b = v;
                    i->type = vt;
                    return d;
                }
                int32_t d = nv(G, t);
                YirInst *i = ei(G, YI_NEG);
                i->dst = d;
                i->a = v;
                i->type = t;
                return d;
            }
            return v;
        }
        case N_POSTFIX: {
            int32_t addr = gen_addr(G, e->a);
            int32_t old = emit_load(G, addr, t);
            int32_t one = is_float_type(t) ? ({
                int32_t d = nv(G, t);
                YirInst *i = ei(G, YI_CONST_F);
                i->dst = d;
                i->type = t;
                i->fimm = 1.0;
                d;
            })
                                         : emit_const_i(G, t, 1);
            int32_t nvv = nv(G, t);
            YirInst *i = ei(G, (e->str && strcmp(e->str, "++") == 0) ? YI_ADD : YI_SUB);
            i->dst = nvv;
            i->a = old;
            i->b = one;
            i->type = t;
            emit_store(G, addr, nvv, t);
            return old;
        }
        case N_ASSIGN: {
            Node *lhs = e->a;
            Type *lt = (Type *)lhs->type;
            Node *rhs = e->b;
            if (rhs->kind == N_STRUCT_LIT && lt) rhs->type = lt;
            int32_t v = gen_expr(G, rhs);
            Type *vt = (Type *)rhs->type;
            if (e->str && strcmp(e->str, "=") != 0) {
                /* 复合赋值 */
                int32_t cur = gen_expr(G, lhs);
                Type *ct = vt;
                if (is_float_type(lt) || is_float_type(vt)) ct = lt;
                int32_t rv = convert(G, v, vt, ct);
                int32_t cv = convert(G, cur, lt, ct);
                YirOp yop = YI_ADD;
                if (strcmp(e->str, "+=") == 0) yop = YI_ADD;
                else if (strcmp(e->str, "-=") == 0) yop = YI_SUB;
                else if (strcmp(e->str, "*=") == 0) yop = YI_MUL;
                else if (strcmp(e->str, "/=") == 0) yop = YI_DIV;
                else if (strcmp(e->str, "%=") == 0) yop = YI_REM;
                else if (strcmp(e->str, "&=") == 0) yop = YI_AND;
                else if (strcmp(e->str, "|=") == 0) yop = YI_OR;
                else if (strcmp(e->str, "^=") == 0) yop = YI_XOR;
                else if (strcmp(e->str, "<<=") == 0) yop = YI_SHL;
                else if (strcmp(e->str, ">>=") == 0) yop = YI_SHR;
                int32_t d = nv(G, ct);
                YirInst *i = ei(G, yop);
                i->dst = d;
                i->a = cv;
                i->b = rv;
                i->type = ct;
                v = convert(G, d, ct, lt);
            }
            int32_t cv = convert(G, v, vt, lt);
            gen_store_to(G, lhs, cv, lt);
            return cv;
        }
        case N_CALL: return gen_call(G, e);
        case N_NEW: return gen_new(G, e);
        case N_CAST: {
            Type *dt = (Type *)e->a->info;
            Type *st = (Type *)e->b->type;
            int32_t v = gen_expr(G, e->b);
            if (dt && dt->kind == TY_STRING) {
                if (st && st->kind == TY_STRING) return v;
                return convert(G, v, st, G->S->t_string);
            }
            return convert(G, v, st, dt);
        }
        case N_AS: {
            Type *dt = (Type *)e->b->info;
            int32_t v = gen_expr(G, e->a);
            if (!dt || !dt->cls) return v;
            const char *desc = type_desc_label(G->S, dt->cls);
            int32_t args0[1] = {v};
            int32_t dv = nv(G, ty_ptr(G->S, G->S->t_void));
            YirInst *da = ei(G, YI_GLOBAL_ADDR);
            da->dst = dv;
            da->str = desc;
            da->type = ty_ptr(G->S, G->S->t_void);
            int32_t args[2] = {v, dv};
            (void)args0;
            int32_t d = call_c(G, "yi_as", dt, args, 2);
            return d;
        }
        case N_IS: {
            Type *dt = (Type *)e->b->info;
            int32_t v = gen_expr(G, e->a);
            int32_t d = nv(G, G->S->t_bool);
            YirInst *i = ei(G, YI_IS_INSTANCE);
            i->dst = d;
            i->a = v;
            i->str = dt && dt->cls ? type_desc_label(G->S, dt->cls) : "0";
            i->type = G->S->t_bool;
            return d;
        }
        case N_ARRAY_LIT: {
            Type *at = (Type *)e->type;
            Type *elem = at ? at->elem : G->S->t_any;
            int32_t arr = call_c(G, "yi_array_new", at, NULL, 0);
            owned_add(G, arr);
            for (Node *it = e->a; it; it = it->next) {
                int32_t v = gen_expr(G, it);
                int32_t box = box_value(G, v, (Type *)it->type);
                int32_t args[2] = {arr, box};
                call_c(G, "yi_array_add", G->S->t_void, args, 2);
            }
            (void)elem;
            return arr;
        }
        case N_MAP_LIT: {
            int32_t mv = call_c(G, "yi_map_new", (Type *)e->type, NULL, 0);
            owned_add(G, mv);
            for (Node *en = e->a; en; en = en->next) {
                int32_t k = gen_expr(G, en->b);
                int32_t v = gen_expr(G, en->a);
                int32_t kb = box_value(G, k, (Type *)en->b->type);
                int32_t vb = box_value(G, v, (Type *)en->a->type);
                int32_t args[3] = {mv, kb, vb};
                call_c(G, "yi_map_set", G->S->t_void, args, 3);
            }
            return mv;
        }
        case N_STRUCT_LIT: {
            Type *st = (Type *)e->type;
            if (!st || st->kind != TY_STRUCT) return emit_const_i(G, G->S->t_int, 0);
            int32_t addr = emit_alloca(G, st, 0);
            /* 零初始化 + 默认值 */
            YirInst *z = ei(G, YI_MEMCPY);
            z->a = addr;
            z->b = emit_const_i(G, G->S->t_int, 0);
            z->imm = 0;   /* 0 表示 memset 为 0 */
            z->type = st;
            for (Node *en = e->a; en; en = en->next) {
                FieldInfo *f = (FieldInfo *)en->info;
                if (!f) continue;
                int32_t v = gen_expr(G, en->a);
                int32_t cv = convert(G, v, (Type *)en->a->type, f->type);
                int32_t fa = emit_gep(G, addr, f->offset, f->type);
                store_value(G, fa, cv, f->type, false);
            }
            return addr;
        }
        case N_LAMBDA: {
            Node *fd = (Node *)e->info2;
            if (!fd) return emit_const_i(G, G->S->t_int, 0);
            const char *sym = fd->str ? fd->str
                                      : arena_printf(G->S->a, "_YI_L_%s_%s",
                                                     G->S->module ? G->S->module : "m",
                                                     fd->name);
            int32_t d = nv(G, (Type *)e->type);
            YirInst *i = ei(G, YI_FUNC_ADDR);
            i->dst = d;
            i->str = sym;
            i->type = (Type *)e->type;
            fd->str = sym;
            return d;
        }
        case N_TERNARY: {
            Type *rt = (Type *)e->type;
            int32_t cond = gen_expr(G, e->a);
            int32_t tmp = emit_alloca(G, rt, 0);
            int32_t blk_then = new_block(G);
            int32_t blk_else = new_block(G);
            int32_t blk_end = new_block(G);
            (void)blk_then;
            YirInst *c = ei(G, YI_CONDBR);
            c->a = cond;
            c->label = blk_then;
            c->label2 = blk_else;
            set_block(G, blk_then);
            int32_t v1 = gen_expr(G, e->b);
            v1 = convert(G, v1, (Type *)e->b->type, rt);
            store_value(G, tmp, v1, rt, false);
            YirInst *b1 = ei(G, YI_BR);
            b1->label = blk_end;
            set_block(G, blk_else);
            int32_t v2 = gen_expr(G, e->c);
            v2 = convert(G, v2, (Type *)e->c->type, rt);
            store_value(G, tmp, v2, rt, false);
            YirInst *b2 = ei(G, YI_BR);
            b2->label = blk_end;
            set_block(G, blk_end);
            if (rt && (rt->kind == TY_STRUCT || rt->kind == TY_FIXED_ARRAY || rt->kind == TY_ANY))
                return tmp;
            return emit_load(G, tmp, rt);
        }
        default: return emit_const_i(G, G->S->t_int, 0);
    }
}

/* 取地址：仅支持可寻址的左值 */
static int32_t gen_addr(Gen *G, Node *e) {
    switch (e->kind) {
        case N_GROUP: return gen_addr(G, e->a);
        case N_IDENT: {
            Sym *s = (Sym *)e->sym;
            if (!s) return emit_const_i(G, G->S->t_int, 0);
            if (s->is_global) {
                int32_t addr = nv(G, s->type);
                YirInst *i = ei(G, YI_GLOBAL_ADDR);
                i->dst = addr;
                i->str = s->name;
                i->type = s->type;
                return addr;
            }
            return local_ptr(G, s);
        }
        case N_MEMBER: {
            FieldInfo *f = (FieldInfo *)e->info;
            if (!f) return emit_const_i(G, G->S->t_int, 0);
            if (f->is_static) {
                int32_t addr = nv(G, f->type);
                YirInst *i = ei(G, YI_GLOBAL_ADDR);
                i->dst = addr;
                i->str = static_field_symbol(G->S, f);
                i->type = f->type;
                return addr;
            }
            int32_t base = gen_expr(G, e->a);
            return emit_gep(G, base, f->offset, f->type);
        }
        case N_PTR_MEMBER: {
            FieldInfo *f = (FieldInfo *)e->info;
            int32_t base = gen_expr(G, e->a);
            return emit_gep(G, base, f->offset, f->type);
        }
        case N_INDEX: {
            Type *ct = (Type *)e->a->type;
            if (ct && (ct->kind == TY_FIXED_ARRAY || ct->kind == TY_PTR)) {
                int32_t base = gen_expr(G, e->a);
                int32_t idx = gen_expr(G, e->b);
                int32_t esz = type_size(ct->elem);
                int32_t scaled = nv(G, G->S->t_int);
                int32_t eszv = emit_const_i(G, G->S->t_int, esz);
                YirInst *m = ei(G, YI_MUL);
                m->dst = scaled;
                m->a = idx;
                m->b = eszv;
                m->type = G->S->t_int;
                int32_t addr = nv(G, ct->elem);
                YirInst *g = ei(G, YI_GEP);
                g->dst = addr;
                g->a = base;
                g->b = scaled;
                g->type = ct->elem;
                return addr;
            }
            return emit_const_i(G, G->S->t_int, 0);
        }
        case N_UNARY:
            if (e->str && strcmp(e->str, "*") == 0) return gen_expr(G, e->a);
            return emit_const_i(G, G->S->t_int, 0);
        default: return emit_const_i(G, G->S->t_int, 0);
    }
}

/* 存储到目标（含 Vector / Map 下标与属性 setter） */
static void gen_store_to(Gen *G, Node *target, int32_t val, Type *vt) {
    if (!target) return;
    if (target->kind == N_INDEX) {
        Type *ct = (Type *)target->a->type;
        if (ct && ct->kind == TY_CLASS && ct->cls && ct->cls->builtin == BI_ARRAY) {
            int32_t arr = gen_expr(G, target->a);
            int32_t idx = gen_expr(G, target->b);
            int32_t box = box_value(G, val, vt);
            int32_t args[3] = {arr, idx, box};
            call_c(G, "yi_array_set", G->S->t_void, args, 3);
            if (type_is_object(vt)) {
                YirInst *r = ei(G, YI_RETAIN);
                r->a = val;
            }
            return;
        }
        if (ct && ct->kind == TY_CLASS && ct->cls && ct->cls->builtin == BI_MAP) {
            int32_t mv = gen_expr(G, target->a);
            int32_t k = gen_expr(G, target->b);
            int32_t kb = box_value(G, k, (Type *)target->b->type);
            int32_t vb = box_value(G, val, vt);
            int32_t args[3] = {mv, kb, vb};
            call_c(G, "yi_map_set", G->S->t_void, args, 3);
            if (type_is_object(vt)) {
                YirInst *r = ei(G, YI_RETAIN);
                r->a = val;
            }
            return;
        }
    }
    if (target->kind == N_MEMBER && target->info2) {
        /* 属性 setter */
        MethodInfo *mi = (MethodInfo *)target->info2;
        int32_t self = gen_expr(G, target->a);
        int32_t v = convert(G, val, vt, mi->fn_type->nparams > 0 ? mi->fn_type->params[0] : vt);
        int32_t args[2] = {self, v};
        YirInst *ci = ei(G, YI_CALL_VIRT);
        ci->a = self;
        ci->imm = mi->slot;
        ci->type = G->S->t_void;
        ci->nargs = 2;
        ci->args = copy_args(G, args, 2);
        if (type_is_object(vt)) {
            YirInst *r = ei(G, YI_RETAIN);
            r->a = val;
        }
        return;
    }
    int32_t addr = gen_addr(G, target);
    bool release_old = target->kind == N_MEMBER;
    store_value(G, addr, val, vt, release_old);
}

/* ============================================================ 语句 */

/* 线性遍历：每个节点只访问一次。
 * 旧实现对 a/b/c 先单个递归、再沿兄弟链递归，重叠遍历使代价随嵌套深度指数增长，
 * 深层 else-if 链会直接卡死（parseArgs 这类长选项链）。 */
static bool node_has_defer(Node *n) {
    for (Node *p = n; p; p = p->next) {
        switch (p->kind) {
            case N_DEFER:
            case N_USING:
            case N_TRY: return true;
            default: break;
        }
        if (node_has_defer(p->a) || node_has_defer(p->b) || node_has_defer(p->c) ||
            node_has_defer(p->d))
            return true;
    }
    return false;
}

static void gen_defer_thunk(Gen *G, Node *expr, const char *name) {
    /* 保存状态 */
    YirFunc *saved_f = G->f;
    Vec saved_locals = G->locals;
    Vec saved_scopes = G->scopes;
    Vec saved_owned = G->owned;
    bool saved_thunk = G->in_thunk;
    int32_t saved_env = G->env;
    int32_t saved_block = 0;
    (void)saved_block;

    YirFunc *f = yir_func_new(G->a, G->m, name, name, G->S->t_void);
    f->is_thunk = true;
    YirParam p;
    p.type = ty_ptr(G->S, G->S->t_void);
    p.vreg = yir_new_vreg(f, p.type);
    *(YirParam *)vec_push(&f->params) = p;

    G->f = f;
    G->in_thunk = true;
    G->env = p.vreg;
    /* thunk 是独立函数：不能复用父函数的虚拟寄存器缓存，必须通过 env 重新计算地址 */
    vec_init(&G->locals, sizeof(LocalPtr));
    vec_init(&G->scopes, sizeof(ScopeLocals *));
    vec_init(&G->owned, sizeof(int32_t));

    gen_expr(G, expr);
    ensure_open(G);
    YirInst *r = ei(G, YI_RET);
    r->a = -1;

    /* 恢复 */
    G->f = saved_f;
    G->locals = saved_locals;
    G->scopes = saved_scopes;
    G->owned = saved_owned;
    G->in_thunk = saved_thunk;
    G->env = saved_env;
    G->f = saved_f;
}

static void gen_defer(Gen *G, Node *d) {
    char name[128];
    snprintf(name, sizeof(name), "__yi_defer_%s_%d", G->fn_prefix ? G->fn_prefix : "f",
             G->thunk_seq++);
    const char *thunk = arena_strdup(G->S->a, name);
    gen_defer_thunk(G, d->a, thunk);
    int32_t envv = nv(G, ty_ptr(G->S, G->S->t_void));
    YirInst *fa = ei(G, YI_FRAME_ADDR);
    fa->dst = envv;
    fa->type = ty_ptr(G->S, G->S->t_void);
    YirInst *cp = ei(G, YI_CLEANUP_PUSH);
    cp->str = thunk;
    cp->a = envv;
}

static void gen_var_decl(Gen *G, Node *d) {
    Sym *s = (Sym *)d->sym;
    if (!s) return;
    if (s->is_global) {
        /* 全局变量在模块级处理 */
        if (d->b) gen_expr(G, d->b);
        return;
    }
    Type *t = s->type;
    int32_t addr = local_ptr(G, s);
    add_local(G, s, addr);
    if (d->b) {
        if (d->b->kind == N_STRUCT_LIT) d->b->type = t;
        int32_t v = gen_expr(G, d->b);
        Type *vt = (Type *)d->b->type;
        int32_t cv = convert(G, v, vt, t);
        store_value(G, addr, cv, t, false);
    }
    scope_add_local(G, s);
}

static void gen_if(Gen *G, Node *s) {
    int32_t cond = gen_expr(G, s->a);
    int32_t blk_then = new_block(G);
    int32_t blk_else = new_block(G);
    int32_t blk_end = new_block(G);
    YirInst *c = ei(G, YI_CONDBR);
    c->a = cond;
    c->label = blk_then;
    c->label2 = s->c ? blk_else : blk_end;
    set_block(G, blk_then);
    gen_stmt(G, s->b);
    if (!blk_terminated(G)) {
        YirInst *b = ei(G, YI_BR);
        b->label = blk_end;
    }
    if (s->c) {
        set_block(G, blk_else);
        gen_stmt(G, s->c);
        if (!blk_terminated(G)) {
            YirInst *b = ei(G, YI_BR);
            b->label = blk_end;
        }
    }
    set_block(G, blk_end);
}

static void gen_while(Gen *G, Node *s) {
    int32_t blk_cond = new_block(G);
    int32_t blk_body = new_block(G);
    int32_t blk_end = new_block(G);
    YirInst *b0 = ei(G, YI_BR);
    b0->label = blk_cond;
    set_block(G, blk_cond);
    int32_t cond = gen_expr(G, s->a);
    YirInst *c = ei(G, YI_CONDBR);
    c->a = cond;
    c->label = blk_body;
    c->label2 = blk_end;
    set_block(G, blk_body);
    *(int32_t *)vec_push(&G->breaks) = blk_end;
    *(int32_t *)vec_push(&G->continues) = blk_cond;
    gen_stmt(G, s->b);
    if (!blk_terminated(G)) {
        YirInst *b = ei(G, YI_BR);
        b->label = blk_cond;
    }
    G->breaks.len--;
    G->continues.len--;
    set_block(G, blk_end);
}

static void gen_for(Gen *G, Node *s) {
    scope_push(G);
    if (s->a) {
        if (s->a->kind == N_VAR_DECL) gen_var_decl(G, s->a);
        else gen_stmt(G, s->a);
    }
    int32_t blk_cond = new_block(G);
    int32_t blk_body = new_block(G);
    int32_t blk_step = new_block(G);
    int32_t blk_end = new_block(G);
    YirInst *b0 = ei(G, YI_BR);
    b0->label = blk_cond;
    set_block(G, blk_cond);
    if (s->b) {
        int32_t cond = gen_expr(G, s->b);
        YirInst *c = ei(G, YI_CONDBR);
        c->a = cond;
        c->label = blk_body;
        c->label2 = blk_end;
    } else {
        YirInst *c = ei(G, YI_BR);
        c->label = blk_body;
    }
    set_block(G, blk_body);
    *(int32_t *)vec_push(&G->breaks) = blk_end;
    *(int32_t *)vec_push(&G->continues) = blk_step;
    gen_stmt(G, s->d);
    if (!blk_terminated(G)) {
        YirInst *b = ei(G, YI_BR);
        b->label = blk_step;
    }
    G->breaks.len--;
    G->continues.len--;
    set_block(G, blk_step);
    if (s->c) gen_expr(G, s->c);
    YirInst *b2 = ei(G, YI_BR);
    b2->label = blk_cond;
    set_block(G, blk_end);
    scope_pop(G);
}

static void gen_foreach(Gen *G, Node *s) {
    Type *it = (Type *)s->b->type;
    Node *v1 = s->a;
    Node *v2 = v1 ? v1->next : NULL;
    Type *vt = v1 ? (Type *)v1->type : G->S->t_any;

    if (s->b->kind == N_RANGE) {
        int32_t lo = gen_expr(G, s->b->a);
        int32_t hi = gen_expr(G, s->b->b);
        int32_t iaddr = local_ptr(G, (Sym *)v1->sym);
        add_local(G, (Sym *)v1->sym, iaddr);
        emit_store(G, iaddr, lo, G->S->t_int);
        int32_t blk_cond = new_block(G);
        int32_t blk_body = new_block(G);
        int32_t blk_step = new_block(G);
        int32_t blk_end = new_block(G);
        YirInst *b0 = ei(G, YI_BR);
        b0->label = blk_cond;
        set_block(G, blk_cond);
        int32_t iv = emit_load(G, iaddr, G->S->t_int);
        int32_t cc = nv(G, G->S->t_bool);
        YirInst *cmp = ei(G, YI_ICMP);
        cmp->dst = cc;
        cmp->a = iv;
        cmp->b = hi;
        cmp->str = (s->b->flags & NF_INCLUSIVE) ? "sle" : "slt";
        cmp->type = G->S->t_bool;
        YirInst *cbr = ei(G, YI_CONDBR);
        cbr->a = cc;
        cbr->label = blk_body;
        cbr->label2 = blk_end;
        set_block(G, blk_body);
        *(int32_t *)vec_push(&G->breaks) = blk_end;
        *(int32_t *)vec_push(&G->continues) = blk_step;
        gen_stmt(G, s->c);
        if (!blk_terminated(G)) {
            YirInst *to_step = ei(G, YI_BR);
            to_step->label = blk_step;
        }
        set_block(G, blk_step);
        {
            int32_t cur = emit_load(G, iaddr, G->S->t_int);
            int32_t nxt = nv(G, G->S->t_int);
            int32_t one = emit_const_i(G, G->S->t_int, 1);
            YirInst *add = ei(G, YI_ADD);
            add->dst = nxt;
            add->a = cur;
            add->b = one;
            add->type = G->S->t_int;
            emit_store(G, iaddr, nxt, G->S->t_int);
            YirInst *b = ei(G, YI_BR);
            b->label = blk_cond;
        }
        G->breaks.len--;
        G->continues.len--;
        set_block(G, blk_end);
        return;
    }

    /* 集合 / 字符串迭代：使用索引循环 */
    int32_t coll_mark = G->owned.len;
    int32_t coll = gen_expr(G, s->b);
    int32_t orig_coll = coll;
    /* 集合表达式产生的临时（数组字面量 / 函数返回 / map.keys()）必须活过整个循环：
     * 循环体里每条语句后的 owned_flush 会把它们提前 release，导致第二次迭代读到
     * 已释放的容器。这里把它们从 owned 取出，改在循环结束后统一释放。 */
    int32_t loop_temps[8];
    int32_t loop_temp_count = 0;
    for (int32_t k = coll_mark; k < G->owned.len && loop_temp_count < 8; k++) {
        loop_temps[loop_temp_count++] = *(int32_t *)vec_at(&G->owned, k);
    }
    G->owned.len = coll_mark;
    const char *lenfn = "yi_array_len";
    const char *getfn = "yi_array_get_box";
    bool is_map = it && it->kind == TY_CLASS && it->cls && it->cls->builtin == BI_MAP;
    bool is_str = it && it->kind == TY_STRING;
    if (is_str) {
        lenfn = "yi_string_len";
        getfn = NULL;
    }
    if (is_map) {
        /* Map 迭代：先取键数组，再用键查值 */
        int32_t a[1] = {coll};
        coll = call_c(G, "yi_map_keys", G->S->t_any, a, 1);
    }
    int32_t lenslot = emit_alloca(G, G->S->t_int, 0);
    int32_t args1[1] = {coll};
    int32_t lenv = call_c(G, lenfn, G->S->t_i64, args1, 1);
    emit_store(G, lenslot, lenv, G->S->t_int);
    int32_t idxslot = emit_alloca(G, G->S->t_int, 0);
    emit_store(G, idxslot, emit_const_i(G, G->S->t_int, 0), G->S->t_int);
    int32_t iv1 = local_ptr(G, (Sym *)v1->sym);
    add_local(G, (Sym *)v1->sym, iv1);
    int32_t iv2 = -1;
    if (v2) {
        iv2 = local_ptr(G, (Sym *)v2->sym);
        add_local(G, (Sym *)v2->sym, iv2);
    }
    int32_t blk_cond = new_block(G);
    int32_t blk_body = new_block(G);
    int32_t blk_end = new_block(G);
    YirInst *b0 = ei(G, YI_BR);
    b0->label = blk_cond;
    set_block(G, blk_cond);
    int32_t iv = emit_load(G, idxslot, G->S->t_int);
    int32_t lv = emit_load(G, lenslot, G->S->t_int);
    int32_t cc = nv(G, G->S->t_bool);
    YirInst *cmp = ei(G, YI_ICMP);
    cmp->dst = cc;
    cmp->a = iv;
    cmp->b = lv;
    cmp->str = "slt";
    cmp->type = G->S->t_bool;
    YirInst *cbr = ei(G, YI_CONDBR);
    cbr->a = cc;
    cbr->label = blk_body;
    cbr->label2 = blk_end;
    set_block(G, blk_body);
    /* 取元素 */
    if (is_str) {
        int32_t a2[2] = {coll, iv};
        int32_t sv = call_c(G, "yi_string_at", G->S->t_string, a2, 2);
        owned_add(G, sv);
        store_value(G, iv1, sv, vt, false);
    } else if (getfn) {
        int32_t a2[2] = {coll, iv};
        int32_t box = call_c(G, getfn, G->S->t_any, a2, 2);
        if (is_map && v2) {
            int32_t kb = box < 0 ? 0 : box;
            int32_t kk = unbox_value(G, kb, vt);
            store_value(G, iv1, kk, vt, false);
            /* 用键查值 */
            int32_t keybox = nv(G, G->S->t_any);
            YirInst *bx = ei(G, YI_BOX);
            bx->dst = keybox;
            bx->a = kk;
            bx->type = vt;
            int32_t a3[2] = {orig_coll, keybox};
            int32_t vb = call_c(G, "yi_map_get_box", G->S->t_any, a3, 2);
            Type *v2t = (Type *)v2->type;
            int32_t vv = unbox_value(G, vb, v2t ? v2t : G->S->t_any);
            store_value(G, iv2, vv, v2t ? v2t : G->S->t_any, false);
        } else {
            int32_t ev = unbox_value(G, box, vt);
            store_value(G, iv1, ev, vt, false);
        }
    }
    *(int32_t *)vec_push(&G->breaks) = blk_end;
    int32_t blk_step2 = new_block(G);
    *(int32_t *)vec_push(&G->continues) = blk_step2;
    gen_stmt(G, s->c);
    if (!blk_terminated(G)) {
        YirInst *to_step = ei(G, YI_BR);
        to_step->label = blk_step2;
    }
    set_block(G, blk_step2);
    {
        int32_t cur = emit_load(G, idxslot, G->S->t_int);
        int32_t nxt = nv(G, G->S->t_int);
        int32_t one = emit_const_i(G, G->S->t_int, 1);
        YirInst *add = ei(G, YI_ADD);
        add->dst = nxt;
        add->a = cur;
        add->b = one;
        add->type = G->S->t_int;
        emit_store(G, idxslot, nxt, G->S->t_int);
        YirInst *b = ei(G, YI_BR);
        b->label = blk_cond;
    }
    G->breaks.len--;
    G->continues.len--;
    set_block(G, blk_end);
    /* 循环结束：释放集合表达式产生的临时 */
    for (int32_t k = 0; k < loop_temp_count; k++) {
        YirInst *r = ei(G, YI_RELEASE);
        r->a = loop_temps[k];
    }
}

static void gen_switch(Gen *G, Node *s) {
    /* 编译为 if-else 链 */
    Type *st = (Type *)s->a->type;
    int32_t subj = gen_expr(G, s->a);
    int32_t subj_slot = emit_alloca(G, st ? st : G->S->t_int, 0);
    emit_store(G, subj_slot, subj, st ? st : G->S->t_int);
    int32_t blk_end = new_block(G);
    *(int32_t *)vec_push(&G->breaks) = blk_end;
    Node *defcase = NULL;
    for (Node *c = s->b; c; c = c->next) {
        if (!c->a) {
            defcase = c;
            continue;
        }
        for (Node *v = c->a; v; v = v->next) {
            int32_t blk_hit = new_block(G);
            int32_t blk_next = new_block(G);
            int32_t sv = emit_load(G, subj_slot, st ? st : G->S->t_int);
            int32_t cond;
            if (v->kind == N_STRING) {
                const char *lit = yir_add_string(G->m, v->str ? v->str : "");
                int32_t lv = nv(G, G->S->t_string);
                YirInst *ci = ei(G, YI_CONST_STR);
                ci->dst = lv;
                ci->str = lit;
                ci->type = G->S->t_string;
                int32_t a2[2] = {sv, lv};
                int32_t eq = call_c(G, "yi_string_eq", G->S->t_i64, a2, 2);
                cond = nv(G, G->S->t_bool);
                int32_t zero = emit_const_i(G, G->S->t_i64, 0);
                YirInst *cmp = ei(G, YI_ICMP);
                cmp->dst = cond;
                cmp->a = eq;
                cmp->b = zero;
                cmp->str = "ne";
                cmp->type = G->S->t_bool;
            } else {
                int32_t lit = v->ival;
                cond = nv(G, G->S->t_bool);
                int32_t litv = emit_const_i(G, st ? st : G->S->t_int, lit);
                YirInst *cmp = ei(G, YI_ICMP);
                cmp->dst = cond;
                cmp->a = sv;
                cmp->b = litv;
                cmp->str = "eq";
                cmp->type = G->S->t_bool;
            }
            YirInst *cbr = ei(G, YI_CONDBR);
            cbr->a = cond;
            cbr->label = blk_hit;
            cbr->label2 = blk_next;
            set_block(G, blk_hit);
            for (Node *b = c->b; b; b = b->next) gen_stmt(G, b);
            if (!blk_terminated(G)) {
                YirInst *b = ei(G, YI_BR);
                b->label = blk_end;
            }
            set_block(G, blk_next);
        }
    }
    if (defcase) {
        for (Node *b = defcase->b; b; b = b->next) gen_stmt(G, b);
        if (!blk_terminated(G)) {
            YirInst *b = ei(G, YI_BR);
            b->label = blk_end;
        }
    } else {
        YirInst *b = ei(G, YI_BR);
        b->label = blk_end;
    }
    G->breaks.len--;
    set_block(G, blk_end);
}

static void gen_try(Gen *G, Node *s) {
    int32_t mark = nv(G, G->S->t_int);
    YirInst *mk = ei(G, YI_CLEANUP_MARK);
    mk->dst = mark;
    int32_t blk_landing = new_block(G);
    YirInst *tb = ei(G, YI_TRY_BEGIN);
    tb->label = blk_landing;
    G->active_trys++;
    gen_stmt(G, s->a);
    /* 正常路径 */
    YirInst *run = ei(G, YI_CLEANUP_RUN);
    run->a = mark;
    YirInst *te = ei(G, YI_TRY_END);
    G->active_trys--;
    if (s->c) gen_stmt(G, s->c);
    int32_t blk_end = new_block(G);
    YirInst *b = ei(G, YI_BR);
    b->label = blk_end;

    set_block(G, blk_landing);
    YirInst *run2 = ei(G, YI_CLEANUP_RUN);
    run2->a = mark;
    int32_t err = nv(G, G->S->t_any);
    YirInst *le = ei(G, YI_LOAD_ERR);
    le->dst = err;
    le->type = G->S->t_any;
    if (s->b) {
        for (Node *c = s->b; c; c = c->next) {
            Type *ct = (Type *)c->type;
            int32_t cond = nv(G, G->S->t_bool);
            YirInst *isi = ei(G, YI_IS_INSTANCE);
            isi->dst = cond;
            isi->a = err;
            isi->str = ct && ct->cls ? type_desc_label(G->S, ct->cls) : "0";
            isi->type = G->S->t_bool;
            int32_t blk_catch = new_block(G);
            int32_t blk_next = new_block(G);
            YirInst *cbr = ei(G, YI_CONDBR);
            cbr->a = cond;
            cbr->label = blk_catch;
            cbr->label2 = blk_next;
            set_block(G, blk_catch);
            YirInst *tep = ei(G, YI_TRY_END);
            (void)tep;
            G->active_trys--;
            Sym *cs = (Sym *)c->sym;
            if (cs) {
                int32_t addr = local_ptr(G, cs);
                add_local(G, cs, addr);
                YirInst *r = ei(G, YI_RETAIN);
                r->a = err;
                emit_store(G, addr, err, cs->type ? cs->type : G->S->t_any);
            }
            gen_stmt(G, c->b);
            if (s->c) gen_stmt(G, s->c);
            if (!blk_terminated(G)) {
                YirInst *bb = ei(G, YI_BR);
                bb->label = blk_end;
            }
            set_block(G, blk_next);
        }
    }
    /* 未匹配：执行 finally 后重新抛出 */
    if (s->c) gen_stmt(G, s->c);
    if (G->active_trys > 0) {
        G->active_trys--;
    }
    YirInst *re = ei(G, YI_RETHROW);
    (void)re;
    set_block(G, blk_end);
}

static void gen_stmt(Gen *G, Node *s) {
    if (!s) return;
    ensure_open(G);
    switch (s->kind) {
        case N_BLOCK: {
            scope_push(G);
            for (Node *st = s->a; st; st = st->next) {
                gen_stmt(G, st);
                owned_flush(G);
            }
            scope_pop(G);
            break;
        }
        case N_VAR_DECL: gen_var_decl(G, s); break;
        case N_EXPR_STMT: gen_expr(G, s->a); break;
        case N_IF: gen_if(G, s); break;
        case N_WHILE: gen_while(G, s); break;
        case N_FOR: gen_for(G, s); break;
        case N_FOREACH: gen_foreach(G, s); break;
        case N_SWITCH: gen_switch(G, s); break;
        case N_BREAK: {
            if (G->breaks.len > 0) {
                int32_t target = *(int32_t *)vec_at(&G->breaks, G->breaks.len - 1);
                YirInst *b = ei(G, YI_BR);
                b->label = target;
            }
            break;
        }
        case N_CONTINUE: {
            if (G->continues.len > 0) {
                int32_t target = *(int32_t *)vec_at(&G->continues, G->continues.len - 1);
                YirInst *b = ei(G, YI_BR);
                b->label = target;
            }
            break;
        }
        case N_RETURN: {
            Type *rt = (Type *)G->f->ret;
            int32_t v = -1;
            if (s->a) {
                if (s->a->kind == N_STRUCT_LIT && rt) s->a->type = rt;
                v = gen_expr(G, s->a);
                v = convert(G, v, (Type *)s->a->type, rt);
                if (rt && type_is_object(rt)) {
                    YirInst *r = ei(G, YI_RETAIN);
                    r->a = v;
                }
            }
            if (G->base_mark >= 0) {
                YirInst *run = ei(G, YI_CLEANUP_RUN);
                run->a = G->base_mark;
            }
            for (int32_t k = 0; k < G->active_trys; k++) {
                ei(G, YI_TRY_END);
            }
            release_all_locals(G);
            YirInst *r = ei(G, YI_RET);
            r->a = v;
            break;
        }
        case N_THROW: {
            int32_t v = gen_expr(G, s->a);
            YirInst *ti = ei(G, YI_THROW);
            ti->a = v;
            break;
        }
        case N_TRY: gen_try(G, s); break;
        case N_DEFER: gen_defer(G, s); break;
        case N_USING: {
            gen_var_decl(G, s->a);
            /* 合成 dispose 调用 thunk */
            Node *call = node_new(G->a, N_CALL, s->line, s->col);
            Node *mem = node_new(G->a, N_MEMBER, s->line, s->col);
            Node *idn = node_new(G->a, N_IDENT, s->line, s->col);
            idn->name = s->a->name;
            idn->sym = s->a->sym;
            idn->type = (Type *)s->a->type;
            mem->a = idn;
            mem->name = "dispose";
            call->a = mem;
            call->type = G->S->t_void;
            /* 语义已在 sema 检查，这里直接按成员调用生成 */
            Sym *vs = (Sym *)s->a->sym;
            Type *vt = vs ? vs->type : G->S->t_any;
            if (vt && vt->kind == TY_CLASS && vt->cls) {
                MethodInfo *m = sema_class_find_method(vt->cls, "dispose");
                if (m) mem->info2 = m;
            }
            char name[128];
            snprintf(name, sizeof(name), "__yi_using_%s_%d", G->fn_prefix ? G->fn_prefix : "f",
                     G->thunk_seq++);
            const char *thunk = arena_strdup(G->S->a, name);
            gen_defer_thunk(G, call, thunk);
            int32_t envv = nv(G, ty_ptr(G->S, G->S->t_void));
            YirInst *fa = ei(G, YI_FRAME_ADDR);
            fa->dst = envv;
            fa->type = ty_ptr(G->S, G->S->t_void);
            YirInst *cp = ei(G, YI_CLEANUP_PUSH);
            cp->str = thunk;
            cp->a = envv;
            scope_push(G);
            gen_stmt(G, s->b);
            scope_pop(G);
            break;
        }
        case N_UNSAFE: gen_stmt(G, s->a); break;
        default: gen_expr(G, s); break;
    }
}

/* ============================================================ 函数生成 */

static void add_param(YirFunc *f, Type *t) {
    YirParam p;
    p.type = t;
    p.vreg = yir_new_vreg(f, t);
    *(YirParam *)vec_push(&f->params) = p;
}

static void gen_function(Gen *G, Node *decl, ClassInfo *owner, const char *sym_override) {
    const char *sym = sym_override;
    if (!sym) sym = owner ? sema_method_symbol(G->S, owner, decl) : sema_func_symbol(G->S, decl);
    Type *ft = (Type *)decl->type;
    YirFunc *f = yir_func_new(G->a, G->m, sym, decl->name, ft ? ft->ret : G->S->t_void);
    f->is_export = (decl->flags & NF_EXPORT) != 0;

    /* 保存 */
    YirFunc *saved_f = G->f;
    Vec saved_locals = G->locals;
    Vec saved_scopes = G->scopes;
    Vec saved_owned = G->owned;
    Vec saved_breaks = G->breaks;
    Vec saved_continues = G->continues;
    ClassInfo *saved_owner = G->owner;
    Node *saved_fn = G->fn;
    int32_t saved_mark = G->base_mark;
    int32_t saved_trys = G->active_trys;
    bool saved_thunk = G->in_thunk;
    int32_t saved_env = G->env;

    G->f = f;
    vec_init(&G->locals, sizeof(LocalPtr));
    vec_init(&G->scopes, sizeof(ScopeLocals *));
    vec_init(&G->owned, sizeof(int32_t));
    vec_init(&G->breaks, sizeof(int32_t));
    vec_init(&G->continues, sizeof(int32_t));
    G->owner = owner;
    G->fn = decl;
    G->base_mark = -1;
    G->active_trys = 0;
    G->in_thunk = false;
    G->env = -1;
    G->fn_prefix = arena_printf(G->S->a, "%s_%s", G->S->module ? G->S->module : "m", decl->name);

    /* 参数 */
    Sym *self_sym = NULL;
    if (owner && !(decl->flags & NF_STATIC)) {
        add_param(f, owner->type);
        self_sym = (Sym *)decl->info2;
    }
    Node *p = decl->a;
    for (; p; p = p->next) {
        Type *pt = (Type *)p->type ? (Type *)p->type : G->S->t_any;
        if (p->flags & NF_VARARGS) pt = G->S->t_any;
        add_param(f, pt);
    }
    scope_push(G);
    if (self_sym) {
        int32_t addr = local_ptr(G, self_sym);
        add_local(G, self_sym, addr);
        emit_store(G, addr, f->params.len > 0 ? ((YirParam *)vec_at(&f->params, 0))->vreg : 0,
                   self_sym->type);
    }
    int32_t base = self_sym ? 1 : 0;
    int32_t k = base;
    for (p = decl->a; p; p = p->next, k++) {
        Sym *s = (Sym *)p->info;
        if (!s) continue;
        int32_t addr = local_ptr(G, s);
        add_local(G, s, addr);
        int32_t pv = ((YirParam *)vec_at(&f->params, k))->vreg;
        if (type_is_aggregate(s->type)) {
            YirInst *mc = ei(G, YI_MEMCPY);
            mc->a = addr;
            mc->b = pv;
            mc->imm = type_size(s->type);
        } else {
            emit_store(G, addr, pv, s->type);
        }
        if (type_is_object(s->type)) {
            YirInst *r = ei(G, YI_RETAIN);
            r->a = pv;
            r->type = s->type;
        }
        scope_add_local(G, s);
    }

    /* 函数级清理帧（存在 defer / using / try 时） */
    bool needs_frame = node_has_defer(decl->c);
    int32_t mkv = -1;
    if (needs_frame) {
        mkv = nv(G, G->S->t_int);
        YirInst *mk = ei(G, YI_CLEANUP_MARK);
        mk->dst = mkv;
        G->base_mark = mkv;
        int32_t blk_landing = new_block(G);
        YirInst *tb = ei(G, YI_TRY_BEGIN);
        tb->label = blk_landing;
        G->active_trys++;
        G->landing_blk = blk_landing;
    }
    /* 函数体：与函数顶层作用域合并，保证清理在释放局部对象之前执行 */
    Node *body = decl->c;
    scope_push(G);
    if (body && body->kind == N_BLOCK) {
        for (Node *st = body->a; st; st = st->next) {
            gen_stmt(G, st);
            owned_flush(G);
        }
    } else {
        gen_stmt(G, body);
    }
    if (!blk_terminated(G)) {
        if (needs_frame) {
            YirInst *run = ei(G, YI_CLEANUP_RUN);
            run->a = mkv;
        }
        scope_pop(G);
        if (needs_frame) {
            (void)ei(G, YI_TRY_END);
            G->active_trys--;
        }
        YirInst *r = ei(G, YI_RET);
        r->a = -1;
    }
    pop_scopes_silent(G);
    if (needs_frame) {
        set_block(G, G->landing_blk);
        YirInst *run2 = ei(G, YI_CLEANUP_RUN);
        run2->a = mkv;
        (void)ei(G, YI_TRY_END);
        (void)ei(G, YI_RETHROW);
    }

    /* 恢复 */
    G->f = saved_f;
    G->locals = saved_locals;
    G->scopes = saved_scopes;
    G->owned = saved_owned;
    G->breaks = saved_breaks;
    G->continues = saved_continues;
    G->owner = saved_owner;
    G->fn = saved_fn;
    G->base_mark = saved_mark;
    G->active_trys = saved_trys;
    G->in_thunk = saved_thunk;
    G->env = saved_env;
}

/* 类初始化函数：字段默认值 + 用户 init 体 */
static void gen_init_function(Gen *G, ClassInfo *ci, Node *init_decl) {
    const char *sym = init_decl ? sema_method_symbol(G->S, ci, init_decl)
                                : arena_printf(G->S->a, "_YI_M_%s_init", ci->mangled);
    YirFunc *f = yir_func_new(G->a, G->m, sym, "__init", G->S->t_void);

    YirFunc *saved_f = G->f;
    Vec saved_locals = G->locals;
    Vec saved_scopes = G->scopes;
    Vec saved_owned = G->owned;
    ClassInfo *saved_owner = G->owner;
    Node *saved_fn = G->fn;
    int32_t saved_mark = G->base_mark;
    int32_t saved_trys = G->active_trys;
    const char *saved_prefix = G->fn_prefix;

    G->f = f;
    vec_init(&G->locals, sizeof(LocalPtr));
    vec_init(&G->scopes, sizeof(ScopeLocals *));
    vec_init(&G->owned, sizeof(int32_t));
    G->owner = ci;
    G->fn = init_decl;
    G->base_mark = -1;
    G->active_trys = 0;
    G->fn_prefix = arena_printf(G->S->a, "%s_init", ci->mangled);

    add_param(f, ci->type);
    int32_t self_v = 0;
    Node *ip = init_decl ? init_decl->a : NULL;
    for (; ip; ip = ip->next) {
        Type *pt = (Type *)ip->type ? (Type *)ip->type : G->S->t_any;
        add_param(f, pt);
    }
    scope_push(G);
    Sym *self_sym = init_decl ? (Sym *)init_decl->info2 : NULL;
    Sym self_fallback;
    if (!self_sym) {
        memset(&self_fallback, 0, sizeof(self_fallback));
        self_fallback.name = "this";
        self_fallback.kind = SYM_VAR;
        self_fallback.type = ci->type;
        self_fallback.slot = sema_alloc_slot(G->S, 8, 8);
        self_sym = &self_fallback;
    }
    int32_t self_addr = local_ptr(G, self_sym);
    add_local(G, self_sym, self_addr);
    emit_store(G, self_addr, self_v, ci->type);
    /* 参数落栈 */
    int32_t pk = 1;
    for (ip = init_decl ? init_decl->a : NULL; ip; ip = ip->next, pk++) {
        Sym *ps = (Sym *)ip->info;
        if (!ps) continue;
        int32_t addr = local_ptr(G, ps);
        add_local(G, ps, addr);
        int32_t pv = ((YirParam *)vec_at(&f->params, pk))->vreg;
        if (type_is_aggregate(ps->type)) {
            YirInst *mc = ei(G, YI_MEMCPY);
            mc->a = addr;
            mc->b = pv;
            mc->imm = type_size(ps->type);
        } else {
            emit_store(G, addr, pv, ps->type);
        }
    }
    /* 字段默认值 */
    for (int32_t i = 0; i < ci->fields.len; i++) {
        FieldInfo *fi = *(FieldInfo **)vec_at(&ci->fields, i);
        if (!fi->decl || !fi->decl->b) continue;
        int32_t obj = emit_load(G, self_addr, ci->type);
        int32_t faddr = emit_gep(G, obj, fi->offset, fi->type);
        int32_t v = gen_expr(G, fi->decl->b);
        int32_t cv = convert(G, v, (Type *)fi->decl->b->type, fi->type);
        store_value(G, faddr, cv, fi->type, false);
    }
    if (init_decl && init_decl->c) {
        gen_stmt(G, init_decl->c);
    }
    pop_scopes_silent(G);
    if (!blk_terminated(G)) {
        YirInst *r = ei(G, YI_RET);
        r->a = -1;
    }

    G->f = saved_f;
    G->locals = saved_locals;
    G->scopes = saved_scopes;
    G->owned = saved_owned;
    G->owner = saved_owner;
    G->fn = saved_fn;
    G->base_mark = saved_mark;
    G->active_trys = saved_trys;
    G->fn_prefix = saved_prefix;
}

/* 析构函数：用户 deinit + 释放对象字段 */
static void gen_dtor(Gen *G, ClassInfo *ci) {
    const char *sym = sema_dtor_symbol(G->S, ci);
    YirFunc *f = yir_func_new(G->a, G->m, sym, "__dtor", G->S->t_void);

    YirFunc *saved_f = G->f;
    Vec saved_locals = G->locals;
    Vec saved_scopes = G->scopes;
    Vec saved_owned = G->owned;
    ClassInfo *saved_owner = G->owner;
    Node *saved_fn = G->fn;
    int32_t saved_mark = G->base_mark;
    const char *saved_prefix = G->fn_prefix;

    G->f = f;
    vec_init(&G->locals, sizeof(LocalPtr));
    vec_init(&G->scopes, sizeof(ScopeLocals *));
    vec_init(&G->owned, sizeof(int32_t));
    G->owner = ci;
    G->fn = NULL;
    G->base_mark = -1;
    G->fn_prefix = arena_printf(G->S->a, "%s_dtor", ci->mangled);

    add_param(f, ci->type);
    int32_t self_v = 0;
    scope_push(G);
    Node *deinit = NULL;
    for (int32_t i = 0; i < ci->methods.len; i++) {
        MethodInfo *m = *(MethodInfo **)vec_at(&ci->methods, i);
        if ((m->decl->flags & NF_DEINIT) && m->owner == ci) deinit = m->decl;
    }
    Sym *self_sym = deinit ? (Sym *)deinit->info2 : NULL;
    Sym self_fallback;
    if (!self_sym) {
        memset(&self_fallback, 0, sizeof(self_fallback));
        self_fallback.name = "this";
        self_fallback.kind = SYM_VAR;
        self_fallback.type = ci->type;
        self_fallback.slot = sema_alloc_slot(G->S, 8, 8);
        self_sym = &self_fallback;
    }
    int32_t self_addr = local_ptr(G, self_sym);
    add_local(G, self_sym, self_addr);
    emit_store(G, self_addr, self_v, ci->type);

    /* 用户 deinit 体 */
    if (deinit && deinit->c) {
        G->fn = deinit;
        gen_stmt(G, deinit->c);
    }
    /* 释放对象字段 */
    for (int32_t i = 0; i < ci->fields.len; i++) {
        FieldInfo *fi = *(FieldInfo **)vec_at(&ci->fields, i);
        if (!type_is_object(fi->type)) continue;
        int32_t obj = emit_load(G, self_addr, ci->type);
        int32_t faddr = emit_gep(G, obj, fi->offset, fi->type);
        int32_t v = emit_load(G, faddr, fi->type);
        YirInst *r = ei(G, YI_RELEASE);
        r->a = v;
        r->type = fi->type;
    }
    pop_scopes_silent(G);
    if (!blk_terminated(G)) {
        YirInst *r = ei(G, YI_RET);
        r->a = -1;
    }

    G->f = saved_f;
    G->locals = saved_locals;
    G->scopes = saved_scopes;
    G->owned = saved_owned;
    G->owner = saved_owner;
    G->fn = saved_fn;
    G->base_mark = saved_mark;
    G->fn_prefix = saved_prefix;
}

/* ============================================================ 模块级 */

static void emit_type_descs(Gen *G) {
    for (int32_t i = 0; i < G->S->classes.len; i++) {
        ClassInfo *ci = *(ClassInfo **)vec_at(&G->S->classes, i);
        if (ci->is_builtin) continue;
        if (!ci->resolved) continue;
        YirTypeDesc *td = (YirTypeDesc *)arena_calloc(G->a, 1, sizeof(YirTypeDesc));
        td->label = type_desc_label(G->S, ci);
        td->name = ci->name;
        td->parent = ci->parent ? (YirTypeDesc *)NULL : NULL;
        td->parent_label = ci->parent ? type_desc_label(G->S, ci->parent) : NULL;
        td->size = ci->size;
        td->kind = ci->is_struct ? 2 : ci->is_iface ? 3 : 1;
        td->dtor = NULL;
        if (!ci->is_iface && !ci->is_struct) td->dtor = sema_dtor_symbol(G->S, ci);
        vec_init(&td->iface_ids, sizeof(int32_t));
        vec_init(&td->iface_labels, sizeof(const char *));
        vec_init(&td->vtable_syms, sizeof(const char *));
        td->vtable_count = ci->vtable_count;
        for (int32_t k = 0; k < ci->vtable_count; k++) {
            const char *ms = method_sym_for_slot(G, ci, k);
            *(const char **)vec_push(&td->vtable_syms) = ms;
        }
        *(YirTypeDesc **)vec_push(&G->m->type_descs) = td;
    }
}

static void emit_iface_tables(Gen *G) {
    /* 从 sema 的接口表映射生成 */
    for (int32_t idx = 0; idx < G->S->iface_tabs.cap; idx++) {
        int32_t n = map_next(&G->S->iface_tabs, idx);
        if (n < 0) break;
        idx = n;
        const char *key = G->S->iface_tabs.entries[n].key;
        const char *label = (const char *)G->S->iface_tabs.entries[n].value;
        if (!key || !label) continue;
        /* key 形如 "Cls|Iface" */
        const char *bar = strchr(key, '|');
        if (!bar) continue;
        char clsname[128];
        size_t cl = (size_t)(bar - key);
        if (cl >= sizeof(clsname)) cl = sizeof(clsname) - 1;
        memcpy(clsname, key, cl);
        clsname[cl] = '\0';
        const char *ifname = bar + 1;
        ClassInfo *cls = sema_find_class(G->S, clsname);
        ClassInfo *iface = sema_find_class(G->S, ifname);
        if (!cls || !iface) continue;
        YirItab *it = (YirItab *)arena_calloc(G->a, 1, sizeof(YirItab));
        it->label = label;
        it->iface_id = iface->iface_id;
        vec_init(&it->syms, sizeof(const char *));
        for (int32_t k = 0; k < iface->methods_flat.len; k++) {
            MethodInfo *im = *(MethodInfo **)vec_at(&iface->methods_flat, k);
            MethodInfo *cm = sema_class_find_method(cls, im->name);
            const char *s = cm ? sema_method_symbol(G->S, cm->owner ? cm->owner : cls, cm->decl)
                               : "__yi_missing_method";
            *(const char **)vec_push(&it->syms) = s;
        }
        *(YirItab **)vec_push(&G->m->itabs) = it;
        /* 把接口 id 挂到类型描述符 */
        for (int32_t t = 0; t < G->m->type_descs.len; t++) {
            YirTypeDesc *td = *(YirTypeDesc **)vec_at(&G->m->type_descs, t);
            if (strcmp(td->name, cls->name) == 0) {
                *(int32_t *)vec_push(&td->iface_ids) = iface->iface_id;
                *(const char **)vec_push(&td->iface_labels) = label;
            }
        }
    }
}

static void emit_globals(Gen *G, Node *program) {
    for (Node *d = program->a; d; d = d->next) {
        Node *decl = d;
        if (d->kind == N_EXPORT || d->kind == N_EXTERN_DECL) decl = d->a;
        if (!decl || decl->kind != N_VAR_DECL) continue;
        if (decl->flags & NF_EXTERN) continue;
        Sym *s = (Sym *)decl->sym;
        if (!s) {
            s = (Sym *)sema_lookup(G->S, G->S->global, decl->name);
        }
        YirGlobal *g = (YirGlobal *)arena_calloc(G->a, 1, sizeof(YirGlobal));
        g->name = decl->name;
        g->type = (Type *)decl->type;
        g->is_const = (decl->flags & NF_CONST) != 0;
        g->label = decl->name;
        if (decl->b) {
            if (decl->b->kind == N_INT) g->init_i = decl->b->ival;
            else if (decl->b->kind == N_FLOAT) g->init_f = decl->b->fval;
            else if (decl->b->kind == N_BOOL) g->init_i = decl->b->ival;
            else if (decl->b->kind == N_STRING) g->init_str = yir_add_string(G->m, decl->b->str);
        }
        *(YirGlobal **)vec_push(&G->m->globals) = g;
    }
}

/* 静态成员存储 */
static void emit_static_globals(Gen *G) {
    for (int32_t i = 0; i < G->S->classes.len; i++) {
        ClassInfo *ci = *(ClassInfo **)vec_at(&G->S->classes, i);
        if (ci->is_builtin || !ci->resolved) continue;
        for (int32_t k = 0; k < ci->statics.len; k++) {
            FieldInfo *f = *(FieldInfo **)vec_at(&ci->statics, k);
            YirGlobal *g = (YirGlobal *)arena_calloc(G->a, 1, sizeof(YirGlobal));
            g->name = static_field_symbol(G->S, f);
            g->label = g->name;
            g->type = f->type;
            g->is_const = (f->flags & NF_CONST) != 0;
            if (f->decl && f->decl->b) {
                Node *init = f->decl->b;
                if (init->kind == N_INT) g->init_i = init->ival;
                else if (init->kind == N_BOOL) g->init_i = init->ival;
                else if (init->kind == N_FLOAT) g->init_f = init->fval;
                else if (init->kind == N_STRING) g->init_str = yir_add_string(G->m, init->str);
            }
            *(YirGlobal **)vec_push(&G->m->globals) = g;
        }
    }
}

/* 常量初值（int/float/bool/string/nil）直接写进数据段；其余需要运行期求值。 */
static bool global_init_is_static(Node *init) {
    if (!init) return true;
    return init->kind == N_INT || init->kind == N_FLOAT || init->kind == N_BOOL ||
           init->kind == N_STRING || init->kind == N_NIL;
}

/* 模块初始化：全局变量的"非字面量"初值（new Map() / [..] / 函数调用）
 * 必须有一个运行期入口按顺序求值，否则它们永远是 nil。
 * 生成的函数名固定为 _YI_I_<模块>，由入口桩在 main 之前调用。 */
static void emit_global_init_fn(Gen *G, Node *program, const char *sym) {
    bool any = false;
    for (Node *d = program->a; d; d = d->next) {
        Node *decl = d;
        if (d->kind == N_EXPORT || d->kind == N_EXTERN_DECL) decl = d->a;
        if (!decl || decl->kind != N_VAR_DECL) continue;
        if (decl->flags & NF_EXTERN) continue;
        if (!global_init_is_static(decl->b)) {
            any = true;
            break;
        }
    }
    if (!any) return;

    YirFunc *f = yir_func_new(G->a, G->m, sym, "__modinit", G->S->t_void);
    YirFunc *saved_f = G->f;
    Vec saved_locals = G->locals;
    Vec saved_scopes = G->scopes;
    Vec saved_owned = G->owned;
    ClassInfo *saved_owner = G->owner;
    Node *saved_fn = G->fn;
    int32_t saved_mark = G->base_mark;
    int32_t saved_trys = G->active_trys;
    const char *saved_prefix = G->fn_prefix;
    int32_t saved_env = G->env;

    G->f = f;
    G->owner = NULL;
    G->fn = NULL;
    G->base_mark = -1;
    G->active_trys = 0;
    G->env = -1;
    G->fn_prefix = sym;
    vec_init(&G->locals, sizeof(LocalPtr));
    vec_init(&G->scopes, sizeof(ScopeLocals *));
    vec_init(&G->owned, sizeof(int32_t));
    scope_push(G);

    for (Node *d = program->a; d; d = d->next) {
        Node *decl = d;
        if (d->kind == N_EXPORT || d->kind == N_EXTERN_DECL) decl = d->a;
        if (!decl || decl->kind != N_VAR_DECL) continue;
        if (decl->flags & NF_EXTERN) continue;
        if (global_init_is_static(decl->b)) continue;
        Type *t = (Type *)decl->type;
        if (!t) continue;
        int32_t v = gen_expr(G, decl->b);
        int32_t cv = convert(G, v, (Type *)decl->b->type, t);
        int32_t gaddr = nv(G, t);
        YirInst *ga = ei(G, YI_GLOBAL_ADDR);
        ga->dst = gaddr;
        ga->str = decl->name;
        ga->type = t;
        store_value(G, gaddr, cv, t, false);
        owned_flush(G);
    }
    pop_scopes_silent(G);
    if (!blk_terminated(G)) {
        YirInst *r = ei(G, YI_RET);
        r->a = -1;
    }

    G->f = saved_f;
    G->locals = saved_locals;
    G->scopes = saved_scopes;
    G->owned = saved_owned;
    G->owner = saved_owner;
    G->fn = saved_fn;
    G->base_mark = saved_mark;
    G->active_trys = saved_trys;
    G->fn_prefix = saved_prefix;
    G->env = saved_env;
}

YirModule *gen_module(Arena *a, Sema *S, Node *program, bool include_tests) {    YirModule *m = yir_module_new(a, S->module);
    Gen G;
    memset(&G, 0, sizeof(G));
    G.a = a;
    G.S = S;
    G.m = m;
    G.base_mark = -1;
    G.env = -1;
    vec_init(&G.locals, sizeof(LocalPtr));
    vec_init(&G.scopes, sizeof(ScopeLocals *));
    vec_init(&G.owned, sizeof(int32_t));
    vec_init(&G.breaks, sizeof(int32_t));
    vec_init(&G.continues, sizeof(int32_t));
    vec_init(&G.loop_marks, sizeof(int32_t));

    emit_globals(&G, program);
    emit_static_globals(&G);
    emit_global_init_fn(&G, program, arena_printf(a, "_YI_I_%s", S->module ? S->module : "m"));
    emit_type_descs(&G);

    /* 顶层函数 */
    for (int32_t i = 0; i < S->funcs.len; i++) {
        Node *fn = *(Node **)vec_at(&S->funcs, i);
        if (!fn->c) continue;
        if (!fn->type) continue;
        /* Lambda 使用了预先分配的符号 */
        if (fn->str && strncmp(fn->str, "_YI_L_", 6) == 0)
            gen_function(&G, fn, NULL, fn->str);
        else
            gen_function(&G, fn, NULL, NULL);
    }

    /* 类：init、dtor、方法体 */
    for (int32_t i = 0; i < S->classes.len; i++) {
        ClassInfo *ci = *(ClassInfo **)vec_at(&S->classes, i);
        if (ci->is_builtin || !ci->resolved || ci->is_iface || ci->is_struct) continue;
        if (!ci->decl) {
            /* 内建 Error 体系：只需析构函数释放 message 字段 */
            gen_dtor(&G, ci);
            continue;
        }
        Node *init_decl = NULL;
        for (Node *mem = ci->decl->a; mem; mem = mem->next) {
            if (mem->kind != N_METHOD_DECL) continue;
            if (mem->flags & NF_INIT) {
                if (!init_decl) init_decl = mem;
                /* 非默认构造：生成独立符号 */
                if (init_decl != mem) {
                    gen_function(&G, mem, ci, NULL);
                }
            } else if ((mem->flags & NF_DEINIT) || (mem->flags & NF_GET) || (mem->flags & NF_SET)) {
                /* 属性访问器与 deinit 作为普通函数生成 */
                if (mem->c) gen_function(&G, mem, ci, NULL);
            } else if (mem->c) {
                gen_function(&G, mem, ci, NULL);
            }
        }
        if (!init_decl) {
            gen_init_function(&G, ci, NULL);
        } else {
            gen_init_function(&G, ci, init_decl);
        }
        gen_dtor(&G, ci);
    }

    emit_iface_tables(&G);

    /* 测试入口 */
    if (include_tests) {
        for (int32_t i = 0; i < S->tests.len; i++) {
            Node *t = *(Node **)vec_at(&S->tests, i);
            Node *fn = node_new(a, N_FUNC_DECL, t->line, t->col);
            fn->name = arena_printf(a, "__test_%d", i);
            fn->c = t->a;
            fn->b = NULL;
            Type *ft = ty_new(S, TY_FUNC);
            ft->ret = S->t_void;
            fn->type = ft;
            fn->flags |= NF_STATIC;
            gen_function(&G, fn, NULL, arena_printf(a, "__test_%d", i));
            /* 注册到全局测试函数表 */
            YirFunc *yf = *(YirFunc **)vec_at(&m->funcs, m->funcs.len - 1);
            yf->display_name = t->str;
        }
    }
    return m;
}
