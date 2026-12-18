#include "yir.h"

#include "sema.h"

static const char *kOpNames[] = {
    "const.i",    "const.f",   "const.str", "const.null", "alloca",    "load",
    "store",      "gep",       "add",       "sub",        "mul",       "div",
    "rem",        "neg",       "and",       "or",         "xor",       "not",
    "shl",        "shr",       "ashr",      "icmp",       "fcmp",      "cast",
    "br",         "condbr",    "ret",       "call",       "callc",     "callvirt",
    "callitab",   "callind",   "new",       "memcpy",     "retain",    "release",
    "throw",      "rethrow",   "try.begin", "try.end",    "cln.mark",  "cln.push",
    "cln.run",    "load.err",  "isinst",    "itab",       "global",    "funcaddr",
    "box",        "unbox",     "switch",
};

const char *yir_op_name(YirOp op) {
    if ((int)op < 0 || (int)op >= (int)(sizeof(kOpNames) / sizeof(kOpNames[0]))) return "?";
    return kOpNames[op];
}

YirModule *yir_module_new(Arena *a, const char *name) {
    YirModule *m = (YirModule *)arena_calloc(a, 1, sizeof(YirModule));
    m->name = name;
    vec_init(&m->funcs, sizeof(YirFunc *));
    vec_init(&m->globals, sizeof(YirGlobal *));
    vec_init(&m->type_descs, sizeof(YirTypeDesc *));
    vec_init(&m->strings, sizeof(char *));
    vec_init(&m->string_labels, sizeof(char *));
    vec_init(&m->externs, sizeof(char *));
    vec_init(&m->itabs, sizeof(YirItab *));
    return m;
}

YirFunc *yir_func_new(Arena *a, YirModule *m, const char *sym, const char *display, Type *ret) {
    YirFunc *f = (YirFunc *)arena_calloc(a, 1, sizeof(YirFunc));
    f->name = sym;
    f->display_name = display;
    f->ret = ret;
    vec_init(&f->params, sizeof(YirParam));
    vec_init(&f->blocks, sizeof(YirBlock));
    vec_init(&f->vreg_types, sizeof(Type *));
    *(YirFunc **)vec_push(&m->funcs) = f;
    /* 入口块 */
    yir_block_new(a, f);
    return f;
}

YirBlock *yir_block_new(Arena *a, YirFunc *f) {
    YirBlock *b = (YirBlock *)arena_calloc(a, 1, sizeof(YirBlock));
    b->id = f->blocks.len;
    vec_init(&b->insts, sizeof(YirInst));
    b->terminated = false;
    *(YirBlock **)vec_push(&f->blocks) = b;
    return b;
}

void yir_switch_block(YirFunc *f, int32_t block_id) {
    f->info_cur = block_id;
}

int32_t yir_new_vreg(YirFunc *f, Type *t) {
    int32_t v = f->vreg_count++;
    *(Type **)vec_push(&f->vreg_types) = t;
    return v;
}

static YirBlock *cur_block(YirFunc *f) {
    int32_t id = f->info_cur;
    if (id < 0 || id >= f->blocks.len) id = f->blocks.len - 1;
    if (id < 0) return NULL;
    return *(YirBlock **)vec_at(&f->blocks, id);
}

YirInst *yir_emit(Arena *a, YirFunc *f, YirOp op) {
    (void)a;
    YirBlock *b = cur_block(f);
    if (!b) return NULL;
    YirInst *i = (YirInst *)vec_push_zero(&b->insts);
    i->op = op;
    i->dst = -1;
    i->a = -1;
    i->b = -1;
    i->c = -1;
    i->label = -1;
    i->label2 = -1;
    i->nargs = 0;
    i->args = NULL;
    i->imm2 = 0;
    return i;
}

YirInst *yir_emit2(Arena *a, YirFunc *f, YirOp op, Type *t, int32_t dst) {
    YirInst *i = yir_emit(a, f, op);
    if (i) {
        i->type = t;
        i->dst = dst;
    }
    return i;
}

const char *yir_add_string(YirModule *m, const char *s) {
    if (!s) s = "";
    for (int32_t i = 0; i < m->strings.len; i++) {
        const char *e = *(const char **)vec_at(&m->strings, i);
        if (strcmp(e, s) == 0) return *(const char **)vec_at(&m->string_labels, i);
    }
    *(const char **)vec_push(&m->strings) = s;
    char *lab = (char *)yi_xmalloc(32);
    snprintf(lab, 32, "s%d", m->strings.len - 1);
    *(const char **)vec_push(&m->string_labels) = lab;
    return lab;
}

void yir_add_extern(YirModule *m, const char *sym) {
    for (int32_t i = 0; i < m->externs.len; i++) {
        if (strcmp(*(const char **)vec_at(&m->externs, i), sym) == 0) return;
    }
    *(const char **)vec_push(&m->externs) = sym;
}

/* ============================================================ 校验 */

bool yir_verify(YirModule *m, Diag *diag) {
    int32_t errors = 0;
    for (int32_t fi = 0; fi < m->funcs.len; fi++) {
        YirFunc *f = *(YirFunc **)vec_at(&m->funcs, fi);
        if (!f->name) {
            diag_error_nosrc(diag, "E5001", "函数缺少符号名");
            errors++;
            continue;
        }
        for (int32_t bi = 0; bi < f->blocks.len; bi++) {
            YirBlock *b = *(YirBlock **)vec_at(&f->blocks, bi);
            if (b->insts.len == 0) continue;
            YirInst *last = (YirInst *)vec_at(&b->insts, b->insts.len - 1);
            if (last->op != YI_BR && last->op != YI_CONDBR && last->op != YI_RET &&
                last->op != YI_RETHROW) {
                diag_error_nosrc(diag, "E5002", "函数 '%s' 的基本块 %d 未终止", f->name, bi);
                errors++;
            }
            for (int32_t ii = 0; ii < b->insts.len; ii++) {
                YirInst *in = (YirInst *)vec_at(&b->insts, ii);
                if (in->a >= f->vreg_count || in->b >= f->vreg_count || in->c >= f->vreg_count) {
                    diag_error_nosrc(diag, "E5003", "函数 '%s' 块 %d 指令 %d 虚拟寄存器越界",
                                     f->name, bi, ii);
                    errors++;
                }
                if (in->label >= f->blocks.len || in->label2 >= f->blocks.len) {
                    diag_error_nosrc(diag, "E5004", "函数 '%s' 块 %d 指令 %d 跳转标签越界",
                                     f->name, bi, ii);
                    errors++;
                }
                if (in->dst >= f->vreg_count) {
                    diag_error_nosrc(diag, "E5005", "函数 '%s' 块 %d 指令 %d 结果寄存器越界",
                                     f->name, bi, ii);
                    errors++;
                }
            }
        }
        if (f->ret && f->ret->kind != TY_VOID) {
            bool has_ret = false;
            for (int32_t bi = 0; bi < f->blocks.len; bi++) {
                YirBlock *b = *(YirBlock **)vec_at(&f->blocks, bi);
                for (int32_t ii = 0; ii < b->insts.len; ii++) {
                    YirInst *in = (YirInst *)vec_at(&b->insts, ii);
                    if (in->op == YI_RET && in->a >= 0) has_ret = true;
                }
            }
            if (!has_ret) {
                diag_error_nosrc(diag, "E5006", "函数 '%s' 缺少返回值指令", f->name);
                errors++;
            }
        }
    }
    return errors == 0;
}

/* ============================================================ 打印 */

static void print_type(FILE *out, Type *t) {
    fprintf(out, "%s", t ? type_display(t) : "void");
}

void yir_print(FILE *out, YirModule *m, Type **all_types, int32_t ntypes) {
    (void)all_types;
    (void)ntypes;
    fprintf(out, "; module %s\n\n", m->name ? m->name : "?");
    for (int32_t i = 0; i < m->strings.len; i++) {
        const char *s = *(const char **)vec_at(&m->strings, i);
        fprintf(out, "@str.%d = \"", i);
        for (const char *p = s; *p; p++) {
            if (*p == '\n') fprintf(out, "\\n");
            else if (*p == '"') fprintf(out, "\\\"");
            else fputc(*p, out);
        }
        fprintf(out, "\"\n");
    }
    if (m->strings.len) fprintf(out, "\n");
    for (int32_t i = 0; i < m->globals.len; i++) {
        YirGlobal *g = *(YirGlobal **)vec_at(&m->globals, i);
        fprintf(out, "@%s : ", g->name);
        print_type(out, g->type);
        if (g->init_str) fprintf(out, " = \"%s\"", g->init_str);
        else if (g->type && g->type->kind == TY_FLOAT) fprintf(out, " = %g", g->init_f);
        else fprintf(out, " = %lld", (long long)g->init_i);
        fprintf(out, "\n");
    }
    if (m->globals.len) fprintf(out, "\n");

    for (int32_t fi = 0; fi < m->funcs.len; fi++) {
        YirFunc *f = *(YirFunc **)vec_at(&m->funcs, fi);
        fprintf(out, "define ");
        print_type(out, f->ret);
        fprintf(out, " @%s(", f->name);
        for (int32_t i = 0; i < f->params.len; i++) {
            YirParam *p = (YirParam *)vec_at(&f->params, i);
            if (i) fprintf(out, ", ");
            print_type(out, p->type);
            fprintf(out, " %%%d", p->vreg);
        }
        fprintf(out, ") {\n");
        for (int32_t bi = 0; bi < f->blocks.len; bi++) {
            YirBlock *b = *(YirBlock **)vec_at(&f->blocks, bi);
            fprintf(out, "block.%d:\n", b->id);
            for (int32_t ii = 0; ii < b->insts.len; ii++) {
                YirInst *in = (YirInst *)vec_at(&b->insts, ii);
                fprintf(out, "  ");
                if (in->dst >= 0) fprintf(out, "%%%d = ", in->dst);
                fprintf(out, "%s", yir_op_name(in->op));
                switch (in->op) {
                    case YI_CONST_I:
                    case YI_CONST_NULL: fprintf(out, " %lld", (long long)in->imm); break;
                    case YI_CONST_F: fprintf(out, " %g", in->fimm); break;
                    case YI_CONST_STR: fprintf(out, " \"%s\"", in->str ? in->str : ""); break;
                    case YI_ALLOCA: fprintf(out, " size=%lld", (long long)in->imm); break;
                    case YI_GEP: fprintf(out, " %%%d, %lld", in->a, (long long)in->imm); break;
                    case YI_LOAD: fprintf(out, " %%%d", in->a); break;
                    case YI_STORE: fprintf(out, " %%%d, %%%d", in->a, in->b); break;
                    case YI_ICMP:
                    case YI_FCMP: fprintf(out, " %s %%%d, %%%d", in->str, in->a, in->b); break;
                    case YI_BR: fprintf(out, " block.%d", in->label); break;
                    case YI_CONDBR: fprintf(out, " %%%d, block.%d, block.%d", in->a, in->label,
                                            in->label2);
                        break;
                    case YI_RET:
                        if (in->a >= 0) fprintf(out, " %%%d", in->a);
                        break;
                    case YI_CALL:
                    case YI_CALL_C:
                        fprintf(out, " @%s(", in->str);
                        for (int32_t k = 0; k < in->nargs; k++)
                            fprintf(out, "%s%%%d", k ? ", " : "", in->args[k]);
                        fprintf(out, ")");
                        break;
                    case YI_CALL_VIRT: fprintf(out, " %%%d, slot %lld", in->a, (long long)in->imm);
                        break;
                    case YI_CALL_IFACE:
                        fprintf(out, " %%%d, iface %lld slot %d", in->a, (long long)in->imm,
                                in->imm2);
                        break;
                    case YI_CALL_IND: fprintf(out, " %%%d", in->a); break;
                    case YI_NEW: fprintf(out, " %s", in->str); break;
                    case YI_MEMCPY: fprintf(out, " %%%d, %%%d, %lld", in->a, in->b,
                                            (long long)in->imm);
                        break;
                    case YI_TRY_BEGIN: fprintf(out, " block.%d", in->label); break;
                    case YI_CLEANUP_PUSH: fprintf(out, " @%s", in->str); break;
                    case YI_CLEANUP_RUN: fprintf(out, " %%%d", in->a); break;
                    case YI_IS_INSTANCE: fprintf(out, " %%%d, %s", in->a, in->str); break;
                    case YI_ITAB: fprintf(out, " %%%d, %lld", in->a, (long long)in->imm); break;
                    case YI_GLOBAL_ADDR: fprintf(out, " @%s", in->str); break;
                    case YI_FUNC_ADDR: fprintf(out, " @%s", in->str); break;
                    case YI_BOX: fprintf(out, " %%%d as %s", in->a, in->str ? in->str : "?"); break;
                    case YI_UNBOX: fprintf(out, " %%%d", in->a); break;
                    default:
                        if (in->a >= 0) fprintf(out, " %%%d", in->a);
                        if (in->b >= 0) fprintf(out, " %%%d", in->b);
                        break;
                }
                fprintf(out, "\n");
            }
        }
        fprintf(out, "}\n\n");
    }
}
