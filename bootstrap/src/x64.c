#include "x64.h"

#include "sema.h"

static const char *kIntRegs[4] = {"%rcx", "%rdx", "%r8", "%r9"};

typedef struct X64 {
    StrBuf *out;
    YirFunc *f;
    int32_t *voff;         /* 虚拟寄存器 → 帧偏移（负数） */
    int32_t frame;         /* 已分配字节数（正） */
    int32_t fid;
    bool uses_ovf;
    bool uses_div0;
    bool uses_null;
    Diag *diag;
    Sema *S;
} X64;

static void o(X64 *X, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    sb_printf(X->out, fmt, ap);
    va_end(ap);
}

static void of(X64 *X, const char *fmt, ...) {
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
    char *buf = (char *)yi_xmalloc((size_t)n + 1);
    vsnprintf(buf, (size_t)n + 1, fmt, ap2);
    va_end(ap2);
    sb_puts(X->out, buf);
    free(buf);
}

static int32_t alloc_bytes(X64 *X, int32_t size, int32_t align) {
    if (align < 1) align = 1;
    if (align > 16) align = 16;
    X->frame = (X->frame + align - 1) / align * align;
    X->frame += size;
    return -X->frame;
}

static int32_t slot(X64 *X, int32_t vreg) { return X->voff[vreg]; }

static Type *vtype(X64 *X, int32_t vreg) {
    if (vreg < 0) return NULL;
    return *(Type **)vec_at(&X->f->vreg_types, vreg);
}

static bool is_float_t(Type *t) { return t && t->kind == TY_FLOAT; }
static bool is_agg(Type *t) {
    return t && (t->kind == TY_STRUCT || t->kind == TY_FIXED_ARRAY || t->kind == TY_ANY);
}

/* 取值为 64 位到指定寄存器（标量） */
static void ld(X64 *X, int32_t vreg, const char *reg) {
    of(X, "  movq %d(%%rbp), %s\n", slot(X, vreg), reg);
}

static void st(X64 *X, int32_t vreg, const char *reg) {
    of(X, "  movq %s, %d(%%rbp)\n", reg, slot(X, vreg));
}

static void ldxmm(X64 *X, int32_t vreg, const char *xmm) {
    of(X, "  movsd %d(%%rbp), %s\n", slot(X, vreg), xmm);
}

static void stxmm(X64 *X, int32_t vreg, const char *xmm) {
    of(X, "  movsd %s, %d(%%rbp)\n", xmm, slot(X, vreg));
}

/* 按类型宽度加载内存到 %rax */
static void load_mem(X64 *X, const char *addrreg, Type *t, const char *dst) {
    if (!t) {
        of(X, "  movq (%s), %s\n", addrreg, dst);
        return;
    }
    switch (t->kind) {
        case TY_BOOL:
        case TY_INT:
            switch (t->width) {
                case 8:
                    if (t->is_unsigned) of(X, "  movzbq (%s), %s\n", addrreg, dst);
                    else of(X, "  movsbq (%s), %s\n", addrreg, dst);
                    break;
                case 16:
                    if (t->is_unsigned) of(X, "  movzwq (%s), %s\n", addrreg, dst);
                    else of(X, "  movswq (%s), %s\n", addrreg, dst);
                    break;
                case 32:
                    if (t->is_unsigned) of(X, "  movl (%s), %%eax\n  movq %%rax, %s\n", addrreg,
                                           dst);
                    else of(X, "  movslq (%s), %s\n", addrreg, dst);
                    break;
                default: of(X, "  movq (%s), %s\n", addrreg, dst); break;
            }
            break;
        case TY_FLOAT:
            if (t->width == 32) {
                of(X, "  movss (%s), %%xmm0\n  cvtss2sd %%xmm0, %%xmm0\n", addrreg);
                of(X, "  movq %%xmm0, %s\n", dst);
            } else {
                of(X, "  movsd (%s), %%xmm0\n  movq %%xmm0, %s\n", addrreg, dst);
            }
            break;
        case TY_ENUM: of(X, "  movslq (%s), %s\n", addrreg, dst); break;
        default: of(X, "  movq (%s), %s\n", addrreg, dst); break;
    }
}

/* 按类型宽度存储 %rax 到内存 */
static void store_mem(X64 *X, const char *addrreg, Type *t, const char *src) {
    /* src 只使用 %rax，按宽度取子寄存器 */
    const char *r8 = "%al";
    const char *r16 = "%ax";
    const char *r32 = "%eax";
    const char *r64 = "%rax";
    if (strcmp(src, "%rax") != 0) {
        r8 = r16 = r32 = r64 = src;
    }
    if (!t) {
        of(X, "  movq %s, (%s)\n", r64, addrreg);
        return;
    }
    switch (t->kind) {
        case TY_BOOL: of(X, "  movb %s, (%s)\n", r8, addrreg); break;
        case TY_INT:
            switch (t->width) {
                case 8: of(X, "  movb %s, (%s)\n", r8, addrreg); break;
                case 16: of(X, "  movw %s, (%s)\n", r16, addrreg); break;
                case 32: of(X, "  movl %s, (%s)\n", r32, addrreg); break;
                default: of(X, "  movq %s, (%s)\n", r64, addrreg); break;
            }
            break;
        case TY_FLOAT:
            if (t->width == 32) {
                of(X, "  movd %s, %%xmm0\n  cvtsd2ss %%xmm0, %%xmm0\n  movss %%xmm0, (%s)\n", r64,
                   addrreg);
            } else {
                of(X, "  movq %s, %%xmm0\n  movsd %%xmm0, (%s)\n", r64, addrreg);
            }
            break;
        case TY_ENUM: of(X, "  movl %s, (%s)\n", r32, addrreg); break;
        default: of(X, "  movq %s, (%s)\n", r64, addrreg); break;
    }
}

/* ============================================================ 第一遍：帧布局 */

static void layout(X64 *X) {
    YirFunc *f = X->f;
    int32_t n = f->vreg_count;
    X->voff = (int32_t *)yi_xcalloc((size_t)(n ? n : 1), sizeof(int32_t));
    /* 先统计 sema 已分配的固定局部变量区（负偏移的 alloca） */
    int32_t fixed = 0;
    for (int32_t b = 0; b < f->blocks.len; b++) {
        YirBlock *blk = *(YirBlock **)vec_at(&f->blocks, b);
        for (int32_t i = 0; i < blk->insts.len; i++) {
            YirInst *in = (YirInst *)vec_at(&blk->insts, i);
            if (in->op == YI_ALLOCA && in->imm < 0) {
                int32_t ext = (int32_t)(-in->imm);
                if (in->type) ext = YI_MAX(ext, (int32_t)(-in->imm) + type_size(in->type));
                if (ext > fixed) fixed = ext;
            }
        }
    }
    fixed = (fixed + 15) / 16 * 16;
    X->frame = fixed;
    for (int32_t i = 0; i < n; i++) X->voff[i] = alloc_bytes(X, 8, 8);
    for (int32_t b = 0; b < f->blocks.len; b++) {
        YirBlock *blk = *(YirBlock **)vec_at(&f->blocks, b);
        for (int32_t i = 0; i < blk->insts.len; i++) {
            YirInst *in = (YirInst *)vec_at(&blk->insts, i);
            if (in->op == YI_ALLOCA && in->imm == 0) {
                Type *t = in->type;
                int32_t sz = t ? type_size(t) : 8;
                if (sz < 8) sz = 8;
                in->imm2 = alloc_bytes(X, sz, type_align(t ? t : NULL));
            } else if (in->op == YI_BOX) {
                in->imm2 = alloc_bytes(X, 16, 8);
            } else if (in->op == YI_TRY_BEGIN) {
                in->imm2 = alloc_bytes(X, 32, 16);
            }
        }
    }
    /* 出参区：栈上传参写在 32(%rsp) 起，必须比所有 spill 槽更深，
     * 否则会被覆盖（曾导致 for 循环只跑一次、局部变量莫名变值的怪现象）。 */
    int32_t max_out = 0;
    for (int32_t b = 0; b < f->blocks.len; b++) {
        YirBlock *blk = *(YirBlock **)vec_at(&f->blocks, b);
        for (int32_t i = 0; i < blk->insts.len; i++) {
            YirInst *in = (YirInst *)vec_at(&blk->insts, i);
            if (in->op == YI_CALL || in->op == YI_CALL_C || in->op == YI_CALL_VIRT ||
                in->op == YI_CALL_IFACE || in->op == YI_CALL_IND) {
                int32_t extra = in->nargs - 4;
                if (extra > max_out) max_out = extra;
            }
        }
    }
    X->frame = (X->frame + 32 + 8 * max_out + 15) / 16 * 16;
}

/* ============================================================ 调用参数编排 */

static void marshal_args(X64 *X, int32_t *args, int32_t nargs, bool self_included) {
    (void)self_included;
    /* 先处理栈上传参（从后往前，避免寄存器被覆盖） */
    for (int32_t i = nargs - 1; i >= 4; i--) {
        ld(X, args[i], "%rax");
        of(X, "  movq %%rax, %d(%%rsp)\n", 32 + 8 * (i - 4));
    }
    for (int32_t i = 0; i < nargs && i < 4; i++) {
        Type *t = vtype(X, args[i]);
        if (is_float_t(t)) {
            of(X, "  movsd %d(%%rbp), %%xmm%d\n", slot(X, args[i]), i);
        } else {
            ld(X, args[i], kIntRegs[i]);
        }
    }
}

/* ============================================================ 第二遍：指令 */

static void emit_cmp_to_bool(X64 *X, YirInst *in, bool is_float) {
    Type *at = vtype(X, in->a);
    bool uns = at && at->kind == TY_INT && at->is_unsigned;
    const char *pred = in->str ? in->str : "eq";
    if (!is_float) {
        ld(X, in->a, "%rax");
        ld(X, in->b, "%rcx");
        of(X, "  cmpq %%rcx, %%rax\n");
        if (strcmp(pred, "eq") == 0) of(X, "  sete %%al\n");
        else if (strcmp(pred, "ne") == 0) of(X, "  setne %%al\n");
        else if (strcmp(pred, "slt") == 0) of(X, "  setl %%al\n");
        else if (strcmp(pred, "sle") == 0) of(X, "  setle %%al\n");
        else if (strcmp(pred, "sgt") == 0) of(X, "  setg %%al\n");
        else if (strcmp(pred, "sge") == 0) of(X, "  setge %%al\n");
        else if (strcmp(pred, "ult") == 0) of(X, "  setb %%al\n");
        else if (strcmp(pred, "ule") == 0) of(X, "  setbe %%al\n");
        else if (strcmp(pred, "ugt") == 0) of(X, "  seta %%al\n");
        else if (strcmp(pred, "uge") == 0) of(X, "  setae %%al\n");
        else of(X, "  sete %%al\n");
        (void)uns;
        of(X, "  movzbq %%al, %%rax\n");
    } else {
        of(X, "  movsd %d(%%rbp), %%xmm0\n", slot(X, in->a));
        of(X, "  movsd %d(%%rbp), %%xmm1\n", slot(X, in->b));
        of(X, "  ucomisd %%xmm1, %%xmm0\n");
        if (strcmp(pred, "oeq") == 0) of(X, "  sete %%al\n");
        else if (strcmp(pred, "olt") == 0) of(X, "  setb %%al\n");
        else if (strcmp(pred, "ole") == 0) of(X, "  setbe %%al\n");
        else if (strcmp(pred, "ogt") == 0) of(X, "  seta %%al\n");
        else if (strcmp(pred, "oge") == 0) of(X, "  setae %%al\n");
        else if (strcmp(pred, "one") == 0) of(X, "  setne %%al\n");
        else of(X, "  sete %%al\n");
        of(X, "  movzbq %%al, %%rax\n");
    }
    st(X, in->dst, "%rax");
}

static void emit_cast(X64 *X, YirInst *in) {
    Type *from = vtype(X, in->a);
    Type *to = in->type;
    if (!from || !to) {
        ld(X, in->a, "%rax");
        st(X, in->dst, "%rax");
        return;
    }
    bool ff = is_float_t(from);
    bool tf = is_float_t(to);
    if (ff && tf) {
        of(X, "  movsd %d(%%rbp), %%xmm0\n", slot(X, in->a));
        of(X, "  movsd %%xmm0, %d(%%rbp)\n", slot(X, in->dst));
        return;
    }
    if (!ff && tf) {
        ld(X, in->a, "%rax");
        of(X, "  cvtsi2sdq %%rax, %%xmm0\n");
        stxmm(X, in->dst, "%xmm0");
        return;
    }
    if (ff && !tf) {
        of(X, "  movsd %d(%%rbp), %%xmm0\n", slot(X, in->a));
        of(X, "  cvttsd2siq %%xmm0, %%rax\n");
    } else {
        ld(X, in->a, "%rax");
    }
    /* 规整到目标整数宽度 */
    if (to->kind == TY_INT || to->kind == TY_BOOL || to->kind == TY_ENUM) {
        int32_t w = to->kind == TY_ENUM ? 32 : to->width;
        if (w < 64) {
            if (to->kind == TY_ENUM || !to->is_unsigned) {
                int32_t sh = 64 - w;
                of(X, "  shlq $%d, %%rax\n  sarq $%d, %%rax\n", sh, sh);
            } else {
                uint64_t mask = (w == 32) ? 0xFFFFFFFFull : ((1ull << w) - 1);
                of(X, "  movabsq $%llu, %%rcx\n  andq %%rcx, %%rax\n",
                   (unsigned long long)mask);
            }
        }
    }
    st(X, in->dst, "%rax");
}

static void emit_inst(X64 *X, YirInst *in) {
    YirFunc *f = X->f;
    switch (in->op) {
        case YI_CONST_I:
        case YI_CONST_NULL:
            if (in->imm >= -2147483647LL && in->imm <= 2147483647LL) {
                of(X, "  movq $%lld, %%rax\n", (long long)in->imm);
            } else {
                of(X, "  movabsq $%lld, %%rax\n", (long long)in->imm);
            }
            st(X, in->dst, "%rax");
            break;
        case YI_CONST_F: {
            int64_t bits;
            memcpy(&bits, &in->fimm, sizeof(bits));
            of(X, "  movabsq $%lld, %%rax\n", (long long)bits);
            st(X, in->dst, "%rax");
            break;
        }
        case YI_CONST_STR:
            of(X, "  leaq .Lstr_%s(%%rip), %%rax\n", in->str);
            st(X, in->dst, "%rax");
            break;
        case YI_ALLOCA: {
            int32_t off = in->imm != 0 ? (int32_t)in->imm : in->imm2;
            of(X, "  leaq %d(%%rbp), %%rax\n", off);
            st(X, in->dst, "%rax");
            break;
        }
        case YI_GEP:
            ld(X, in->a, "%rax");
            if (in->b >= 0) {
                ld(X, in->b, "%rcx");
                of(X, "  addq %%rcx, %%rax\n");
            } else if (in->imm != 0) {
                of(X, "  addq $%lld, %%rax\n", (long long)in->imm);
            }
            st(X, in->dst, "%rax");
            break;
        case YI_LOAD: {
            ld(X, in->a, "%rcx");
            load_mem(X, "%rcx", in->type, "%rax");
            st(X, in->dst, "%rax");
            break;
        }
        case YI_STORE: {
            ld(X, in->b, "%rax");
            ld(X, in->a, "%rcx");
            if (in->type && (in->type->kind == TY_STRUCT || in->type->kind == TY_FIXED_ARRAY)) {
                of(X, "  movq %%rax, %%rdx\n  movq $%d, %%r8\n  call memmove\n",
                   type_size(in->type));
            } else {
                store_mem(X, "%rcx", in->type, "%rax");
            }
            break;
        }
        case YI_MEMCPY: {
            if (in->imm == 0) {
                int32_t sz = in->type ? type_size(in->type) : 8;
                ld(X, in->a, "%rcx");
                of(X, "  xorl %%edx, %%edx\n  movq $%d, %%r8\n  call memset\n", sz);
            } else {
                ld(X, in->a, "%rcx");
                ld(X, in->b, "%rdx");
                of(X, "  movq $%lld, %%r8\n  call memmove\n", (long long)in->imm);
            }
            break;
        }
        case YI_FRAME_ADDR:
            of(X, "  movq %%rbp, %%rax\n");
            st(X, in->dst, "%rax");
            break;
        case YI_BOX: {
            Type *src = in->type;
            int64_t tag = 2;
            if (src) {
                if (src->kind == TY_BOOL) tag = 1;
                else if (src->kind == TY_INT || src->kind == TY_ENUM)
                    tag = (src->kind == TY_INT && src->is_unsigned) ? 3 : 2;
                else if (src->kind == TY_FLOAT) tag = 4;
                else if (type_is_object(src)) tag = 5;
                else if (src->kind == TY_NIL) tag = 0;
                else tag = 5;
            }
            of(X, "  movq $%lld, %d(%%rbp)\n", (long long)tag, in->imm2);
            ld(X, in->a, "%rax");
            of(X, "  movq %%rax, %d(%%rbp)\n", in->imm2 + 8);
            of(X, "  leaq %d(%%rbp), %%rax\n", in->imm2);
            st(X, in->dst, "%rax");
            break;
        }
        case YI_UNBOX:
            ld(X, in->a, "%rax");
            of(X, "  movq 8(%%rax), %%rax\n");
            st(X, in->dst, "%rax");
            break;
        case YI_ADD:
        case YI_SUB:
        case YI_MUL: {
            if (is_float_t(in->type)) {
                of(X, "  movsd %d(%%rbp), %%xmm0\n", slot(X, in->a));
                of(X, "  movsd %d(%%rbp), %%xmm1\n", slot(X, in->b));
                const char *mn = in->op == YI_ADD ? "addsd" : in->op == YI_SUB ? "subsd" : "mulsd";
                of(X, "  %s %%xmm1, %%xmm0\n", mn);
                stxmm(X, in->dst, "%xmm0");
                break;
            }
            ld(X, in->a, "%rax");
            ld(X, in->b, "%rcx");
            const char *mn = in->op == YI_ADD ? "addq" : in->op == YI_SUB ? "subq" : "imulq";
            of(X, "  %s %%rcx, %%rax\n", mn);
            st(X, in->dst, "%rax");
            /* 溢出检查（有符号运算） */
            Type *t = in->type;
            if (t && (t->kind == TY_INT || t->kind == TY_ENUM) && !t->is_unsigned) {
                X->uses_ovf = true;
                of(X, "  jo .Lovf_%d\n", X->fid);
            }
            break;
        }
        case YI_DIV:
        case YI_REM: {
            if (is_float_t(in->type)) {
                of(X, "  movsd %d(%%rbp), %%xmm0\n", slot(X, in->a));
                of(X, "  movsd %d(%%rbp), %%xmm1\n", slot(X, in->b));
                of(X, "  divsd %%xmm1, %%xmm0\n");
                stxmm(X, in->dst, "%xmm0");
                break;
            }
            ld(X, in->a, "%rax");
            ld(X, in->b, "%rcx");
            of(X, "  testq %%rcx, %%rcx\n");
            X->uses_div0 = true;
            of(X, "  je .Ldiv0_%d\n", X->fid);
            of(X, "  cqto\n  idivq %%rcx\n");
            if (in->op == YI_REM) of(X, "  movq %%rdx, %%rax\n");
            st(X, in->dst, "%rax");
            break;
        }
        case YI_NEG:
            if (is_float_t(in->type)) {
                of(X, "  xorpd %%xmm1, %%xmm1\n  movsd %d(%%rbp), %%xmm0\n  subsd %%xmm0, %%xmm1\n",
                   slot(X, in->a));
                stxmm(X, in->dst, "%xmm1");
            } else {
                ld(X, in->a, "%rax");
                of(X, "  negq %%rax\n");
                st(X, in->dst, "%rax");
            }
            break;
        case YI_AND:
        case YI_OR:
        case YI_XOR: {
            ld(X, in->a, "%rax");
            ld(X, in->b, "%rcx");
            const char *mn = in->op == YI_AND ? "andq" : in->op == YI_OR ? "orq" : "xorq";
            of(X, "  %s %%rcx, %%rax\n", mn);
            st(X, in->dst, "%rax");
            break;
        }
        case YI_NOT:
            ld(X, in->a, "%rax");
            of(X, "  notq %%rax\n");
            st(X, in->dst, "%rax");
            break;
        case YI_SHL:
        case YI_SHR:
        case YI_ASHR: {
            ld(X, in->a, "%rax");
            ld(X, in->b, "%rcx");
            if (in->op == YI_SHL) of(X, "  shlq %%cl, %%rax\n");
            else if (in->op == YI_ASHR) of(X, "  sarq %%cl, %%rax\n");
            else {
                Type *t = in->type;
                if (t && (t->kind == TY_INT || t->kind == TY_ENUM) && !t->is_unsigned)
                    of(X, "  sarq %%cl, %%rax\n");
                else of(X, "  shrq %%cl, %%rax\n");
            }
            st(X, in->dst, "%rax");
            break;
        }
        case YI_ICMP: emit_cmp_to_bool(X, in, false); break;
        case YI_FCMP: emit_cmp_to_bool(X, in, true); break;
        case YI_CAST: emit_cast(X, in); break;
        case YI_BR: of(X, "  jmp .L%d_%d\n", X->fid, in->label); break;
        case YI_CONDBR:
            ld(X, in->a, "%rax");
            of(X, "  testq %%rax, %%rax\n  jne .L%d_%d\n  jmp .L%d_%d\n", X->fid, in->label,
               X->fid, in->label2);
            break;
        case YI_RET:
            if (in->a >= 0) {
                Type *rt = f->ret;
                if (is_float_t(rt)) {
                    of(X, "  movsd %d(%%rbp), %%xmm0\n", slot(X, in->a));
                } else {
                    ld(X, in->a, "%rax");
                }
            }
            of(X, "  leave\n  ret\n");
            break;
        case YI_CALL:
        case YI_CALL_C: {
            marshal_args(X, in->args, in->nargs, false);
            of(X, "  call %s\n", in->str);
            if (in->dst >= 0) {
                if (is_float_t(in->type)) stxmm(X, in->dst, "%xmm0");
                else st(X, in->dst, "%rax");
            }
            break;
        }
        case YI_CALL_VIRT: {
            /* 先取虚表入口到 r11 */
            ld(X, in->a, "%rax");
            of(X, "  movq (%%rax), %%rcx\n  movq (%%rcx), %%rcx\n");
            of(X, "  movq %lld(%%rcx), %%r11\n", (long long)in->imm * 8);
            marshal_args(X, in->args, in->nargs, true);
            of(X, "  call *%%r11\n");
            if (in->dst >= 0) {
                if (is_float_t(in->type)) stxmm(X, in->dst, "%xmm0");
                else st(X, in->dst, "%rax");
            }
            break;
        }
        case YI_CALL_IFACE: {
            ld(X, in->a, "%rcx");
            of(X, "  movq $%lld, %%rdx\n", (long long)in->imm);
            of(X, "  call yi_itab\n");
            of(X, "  movq %d(%%rax), %%r11\n", in->imm2 * 8);
            marshal_args(X, in->args, in->nargs, true);
            of(X, "  call *%%r11\n");
            if (in->dst >= 0) {
                if (is_float_t(in->type)) stxmm(X, in->dst, "%xmm0");
                else st(X, in->dst, "%rax");
            }
            break;
        }
        case YI_CALL_IND: {
            ld(X, in->a, "%r11");
            marshal_args(X, in->args, in->nargs, false);
            of(X, "  call *%%r11\n");
            if (in->dst >= 0) {
                if (is_float_t(in->type)) stxmm(X, in->dst, "%xmm0");
                else st(X, in->dst, "%rax");
            }
            break;
        }
        case YI_NEW:
            of(X, "  leaq %s(%%rip), %%rcx\n", in->str);
            of(X, "  call yi_new_object\n");
            st(X, in->dst, "%rax");
            break;
        case YI_RETAIN:
            ld(X, in->a, "%rcx");
            of(X, "  call yi_retain\n");
            break;
        case YI_RELEASE:
            ld(X, in->a, "%rcx");
            of(X, "  call yi_release\n");
            break;
        case YI_THROW:
            ld(X, in->a, "%rcx");
            of(X, "  call yi_throw\n");
            break;
        case YI_RETHROW:
            of(X, "  call yi_rethrow\n");
            break;
        case YI_TRY_BEGIN:
            of(X, "  leaq %d(%%rbp), %%rax\n", in->imm2);
            of(X, "  movq %%rsp, 8(%%rax)\n");
            of(X, "  movq %%rbp, 16(%%rax)\n");
            of(X, "  leaq .L%d_%d(%%rip), %%rcx\n", X->fid, in->label);
            of(X, "  movq %%rcx, 24(%%rax)\n");
            of(X, "  movq %%rax, %%rcx\n");
            of(X, "  call yi_try_push\n");
            break;
        case YI_TRY_END:
            of(X, "  call yi_try_pop\n");
            break;
        case YI_CLEANUP_MARK:
            of(X, "  call yi_cleanup_mark\n");
            st(X, in->dst, "%rax");
            break;
        case YI_CLEANUP_PUSH:
            of(X, "  leaq %s(%%rip), %%rcx\n", in->str);
            ld(X, in->a, "%rdx");
            of(X, "  call yi_cleanup_push\n");
            break;
        case YI_CLEANUP_RUN:
            ld(X, in->a, "%rcx");
            of(X, "  call yi_cleanup_run\n");
            break;
        case YI_LOAD_ERR:
            of(X, "  call yi_current_error\n");
            st(X, in->dst, "%rax");
            break;
        case YI_IS_INSTANCE:
            ld(X, in->a, "%rcx");
            of(X, "  leaq %s(%%rip), %%rdx\n", in->str);
            of(X, "  call yi_is_instance\n");
            st(X, in->dst, "%rax");
            break;
        case YI_ITAB:
            ld(X, in->a, "%rcx");
            of(X, "  movq $%lld, %%rdx\n", (long long)in->imm);
            of(X, "  call yi_itab\n");
            st(X, in->dst, "%rax");
            break;
        case YI_GLOBAL_ADDR:
        case YI_FUNC_ADDR:
            of(X, "  leaq %s(%%rip), %%rax\n", in->str);
            st(X, in->dst, "%rax");
            break;
        default: break;
    }
}

/* ============================================================ 函数输出 */

static void emit_func(X64 *X, YirFunc *f) {
    X->f = f;
    layout(X);
    /* 预留：局部变量区（sema 已分配）+ 影子空间 */
    int32_t frame = X->frame;
    frame += 8;   /* 保险对齐 */
    frame = (frame + 15) / 16 * 16;
    frame += 32;  /* 影子空间 */
    f->frame_slots = frame;

    of(X, "\n  .globl %s\n", f->name);
    if (f->is_export) of(X, "  .globl %s\n", f->name);
    of(X, "%s:\n", f->name);
    of(X, "  pushq %%rbp\n  movq %%rsp, %%rbp\n");
    /* 大栈帧逐页触碰：系统按页扩展栈，一次 sub 跨过栈保护页会访问未提交页
     * （相当于手写 __chkstk），否则深递归时会随机崩溃。 */
    {
        int32_t pages = frame / 4096;
        for (int32_t i = 0; i < pages; i++) {
            of(X, "  subq $4096, %%rsp\n  movq %%rax, (%%rsp)\n");
        }
        if (frame - pages * 4096 > 0) {
            of(X, "  subq $%d, %%rsp\n", frame - pages * 4096);
        }
    }
    /* 参数落槽 */
    for (int32_t i = 0; i < f->params.len; i++) {
        YirParam *p = (YirParam *)vec_at(&f->params, i);
        if (is_float_t(p->type)) {
            of(X, "  movsd %%xmm%d, %d(%%rbp)\n", i, slot(X, p->vreg));
        } else if (i < 4) {
            of(X, "  movq %s, %d(%%rbp)\n", kIntRegs[i], slot(X, p->vreg));
        } else {
            of(X, "  movq %d(%%rbp), %%rax\n  movq %%rax, %d(%%rbp)\n", 48 + 8 * (i - 4),
               slot(X, p->vreg));
        }
    }

    for (int32_t b = 0; b < f->blocks.len; b++) {
        YirBlock *blk = *(YirBlock **)vec_at(&f->blocks, b);
        of(X, ".L%d_%d:\n", X->fid, blk->id);
        for (int32_t i = 0; i < blk->insts.len; i++) {
            YirInst *in = (YirInst *)vec_at(&blk->insts, i);
            emit_inst(X, in);
        }
    }
    /* 兜底返回 */
    of(X, "  leave\n  ret\n");
    if (X->uses_ovf) {
        of(X, ".Lovf_%d:\n  call yi_throw_overflow\n  leave\n  ret\n", X->fid);
    }
    if (X->uses_div0) {
        of(X, ".Ldiv0_%d:\n  call yi_throw_div0\n  leave\n  ret\n", X->fid);
    }
    if (X->uses_null) {
        of(X, ".Lnull_%d:\n  call yi_throw_null\n  leave\n  ret\n", X->fid);
    }
    free(X->voff);
    X->voff = NULL;
}

/* ============================================================ 数据输出 */

static void emit_data(X64 *X, YirModule *m) {
    /* 字符串常量 */
    of(X, "\n  .section .rdata,\"dr\"\n");
    for (int32_t i = 0; i < m->strings.len; i++) {
        const char *s = *(const char **)vec_at(&m->strings, i);
        const char *lab = *(const char **)vec_at(&m->string_labels, i);
        of(X, ".Lstr_%s:\n", lab);
        of(X, "  .quad yi_string_type\n  .quad -1\n  .quad 1\n  .quad %d\n  .quad .Lstrdata_%s\n",
           (int)strlen(s), lab);
        of(X, ".Lstrdata_%s:\n  .asciz \"", lab);
        for (const char *p = s; *p; p++) {
            unsigned char c = (unsigned char)*p;
            if (c == '"') of(X, "\\\"");
            else if (c == '\\') of(X, "\\\\");
            else if (c == '\n') of(X, "\\n");
            else if (c == '\r') of(X, "\\r");
            else if (c == '\t') of(X, "\\t");
            else if (c < 32 || c > 126) of(X, "\\%03o", c);
            else of(X, "%c", c);
        }
        of(X, "\"\n");
    }

    /* 类型描述符 */
    for (int32_t i = 0; i < m->type_descs.len; i++) {
        YirTypeDesc *td = *(YirTypeDesc **)vec_at(&m->type_descs, i);
        of(X, "\n  .globl %s\n%s:\n", td->label, td->label);
        of(X, "  .quad .Lvtab_%s\n", td->label);
        if (td->dtor) of(X, "  .quad %s\n", td->dtor);
        else of(X, "  .quad 0\n");
        if (td->parent_label) of(X, "  .quad %s\n", td->parent_label);
        else of(X, "  .quad 0\n");
        of(X, "  .quad %lld\n", (long long)td->size);
        of(X, "  .quad .Ltname_%s\n", td->label);
        of(X, "  .quad %d\n", td->iface_ids.len);
        if (td->iface_ids.len) of(X, "  .quad .Lifaces_%s\n", td->label);
        else of(X, "  .quad 0\n");
        of(X, "  .quad %lld\n", (long long)td->kind);
        of(X, ".Ltname_%s:\n  .asciz \"%s\"\n", td->label, td->name ? td->name : "");
        of(X, ".Lvtab_%s:\n", td->label);
        if (td->vtable_count == 0) of(X, "  .quad 0\n");
        for (int32_t k = 0; k < td->vtable_syms.len; k++) {
            const char *s = *(const char **)vec_at(&td->vtable_syms, k);
            of(X, "  .quad %s\n", s);
        }
        if (td->iface_ids.len) {
            of(X, ".Lifaces_%s:\n", td->label);
            for (int32_t k = 0; k < td->iface_ids.len; k++) {
                int32_t id = *(int32_t *)vec_at(&td->iface_ids, k);
                const char *lab = *(const char **)vec_at(&td->iface_labels, k);
                of(X, "  .quad %d\n  .quad %s\n", id, lab);
            }
        }
    }

    /* 接口表 */
    for (int32_t i = 0; i < m->itabs.len; i++) {
        YirItab *it = *(YirItab **)vec_at(&m->itabs, i);
        of(X, "\n%s:\n", it->label);
        if (it->syms.len == 0) of(X, "  .quad 0\n");
        for (int32_t k = 0; k < it->syms.len; k++) {
            of(X, "  .quad %s\n", *(const char **)vec_at(&it->syms, k));
        }
    }

    /* 全局变量 */
    if (m->globals.len) {
        of(X, "\n  .data\n");
        for (int32_t i = 0; i < m->globals.len; i++) {
            YirGlobal *g = *(YirGlobal **)vec_at(&m->globals, i);
            of(X, "  .globl %s\n%s:\n", g->label, g->label);
            if (g->init_str) {
                of(X, "  .quad .Lstr_%s\n", g->init_str);
            } else if (g->type && g->type->kind == TY_FLOAT) {
                int64_t bits;
                memcpy(&bits, &g->init_f, sizeof(bits));
                of(X, "  .quad %lld\n", (long long)bits);
            } else if (g->type && (g->type->kind == TY_STRUCT || g->type->kind == TY_FIXED_ARRAY)) {
                int32_t sz = type_size(g->type);
                of(X, "  .zero %d\n", sz);
            } else {
                of(X, "  .quad %lld\n", (long long)g->init_i);
            }
        }
    }
}

static void emit_main_wrapper(X64 *X, YirModule *m, const char *main_sym) {
    of(X, "\n  .globl main\nmain:\n");
    of(X, "  pushq %%rbp\n  movq %%rsp, %%rbp\n  subq $64, %%rsp\n");
    /* 保存 argc/argv（Win64: rcx/rdx）以注入运行时 */
    of(X, "  movq %%rcx, -8(%%rbp)\n  movq %%rdx, -16(%%rbp)\n");
    /* 运行时错误描述符绑定 */
    of(X, "  leaq _YI_T_RuntimeError(%%rip), %%rcx\n");
    of(X, "  leaq _YI_T_RangeError(%%rip), %%rdx\n");
    of(X, "  leaq _YI_T_TypeError(%%rip), %%r8\n");
    of(X, "  leaq _YI_T_AssertionError(%%rip), %%r9\n");
    of(X, "  leaq _YI_T_IOError(%%rip), %%rax\n  movq %%rax, 32(%%rsp)\n");
    of(X, "  leaq _YI_T_OverflowError(%%rip), %%rax\n  movq %%rax, 40(%%rsp)\n");
    of(X, "  call yi_set_error_descs\n");
    of(X, "  movq -8(%%rbp), %%rcx\n  movq -16(%%rbp), %%rdx\n");
    of(X, "  call yi_rt_set_args\n");
    /* 全局变量的运行期初值（new Map() / [..] / 函数调用）在这里补上 */
    if (m) {
        for (int32_t i = 0; i < m->funcs.len; i++) {
            YirFunc *f = *(YirFunc **)vec_at(&m->funcs, i);
            if (f->name && strncmp(f->name, "_YI_I_", 6) == 0) {
                of(X, "  call %s\n", f->name);
            }
        }
        /* 模块级初始化函数（源码里的 function init()）：语言规定在 main 之前
         * 自动运行，用于给全局量赋运行期初值（编码器寄存器常量等）。漏掉它们
         * 会让全局保持 0，生成出来的机器码全部错编（例：sub %rsp 编成 sub %rax）。 */
        for (int32_t i = 0; i < m->funcs.len; i++) {
            YirFunc *f = *(YirFunc **)vec_at(&m->funcs, i);
            if (!f->name || !f->display_name) continue;
            if (strcmp(f->display_name, "init") != 0) continue;
            if (strncmp(f->name, "_YI_F_", 6) != 0) continue;
            of(X, "  call %s\n", f->name);
        }
    }
    of(X, "  call %s\n", main_sym);
    of(X, "  xorl %%eax, %%eax\n  leave\n  ret\n");
}

/* --test：所有 test "..." { } 块被生成为 __test_N 函数，
 * 这里生成 main 依次调用它们并打印结果。 */
static void emit_test_wrapper(X64 *X, YirModule *m) {
    int32_t n = 0;
    for (int32_t i = 0; i < m->funcs.len; i++) {
        YirFunc *f = *(YirFunc **)vec_at(&m->funcs, i);
        if (f->name && strncmp(f->name, "__test_", 7) == 0) n++;
    }
    if (n == 0) return;
    of(X, "\n  .globl main\nmain:\n");
    of(X, "  pushq %%rbp\n  movq %%rsp, %%rbp\n  subq $64, %%rsp\n");
    of(X, "  movq %%rcx, -8(%%rbp)\n  movq %%rdx, -16(%%rbp)\n");
    of(X, "  leaq _YI_T_RuntimeError(%%rip), %%rcx\n");
    of(X, "  leaq _YI_T_RangeError(%%rip), %%rdx\n");
    of(X, "  leaq _YI_T_TypeError(%%rip), %%r8\n");
    of(X, "  leaq _YI_T_AssertionError(%%rip), %%r9\n");
    of(X, "  leaq _YI_T_IOError(%%rip), %%rax\n  movq %%rax, 32(%%rsp)\n");
    of(X, "  leaq _YI_T_OverflowError(%%rip), %%rax\n  movq %%rax, 40(%%rsp)\n");
    of(X, "  call yi_set_error_descs\n");
    of(X, "  movq -8(%%rbp), %%rcx\n  movq -16(%%rbp), %%rdx\n");
    of(X, "  call yi_rt_set_args\n");
    of(X, "  movq $%d, %%rcx\n  call yi_test_begin\n", n);
    for (int32_t i = 0; i < m->funcs.len; i++) {
        YirFunc *f = *(YirFunc **)vec_at(&m->funcs, i);
        if (!f->name || strncmp(f->name, "__test_", 7) != 0) continue;
        of(X, "  call %s\n  call yi_test_step\n", f->name);
    }
    of(X, "  call yi_test_end\n");
    of(X, "  xorl %%eax, %%eax\n  leave\n  ret\n");
}

bool x64_emit(YirModule *m, const char *main_sym, StrBuf *out, Diag *diag) {
    X64 X;
    memset(&X, 0, sizeof(X));
    X.out = out;
    X.diag = diag;
    of(&X, "  .text\n");
    for (int32_t i = 0; i < m->funcs.len; i++) {
        YirFunc *f = *(YirFunc **)vec_at(&m->funcs, i);
        X.fid = i;
        X.uses_ovf = false;
        X.uses_div0 = false;
        X.uses_null = false;
        emit_func(&X, f);
    }
    emit_data(&X, m);
    if (main_sym) {
        of(&X, "\n  .text\n");
        emit_main_wrapper(&X, m, main_sym);
    } else {
        of(&X, "\n  .text\n");
        emit_test_wrapper(&X, m);
    }
    return true;
}
