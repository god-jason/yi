/*
 * YIR：YI 唯一中间表示（三地址、基本块、虚拟寄存器）
 * 局部变量与聚合值通过 alloca/load/store 显式建模，语义全部在 IR 中表达。
 */
#ifndef YI_YIR_H
#define YI_YIR_H

#include "common.h"

typedef struct Type Type;

typedef enum YirOp {
    YI_CONST_I = 0,
    YI_CONST_F,
    YI_CONST_STR,
    YI_CONST_NULL,
    YI_ALLOCA,
    YI_LOAD,
    YI_STORE,
    YI_GEP,        /* dst = a + imm(字节偏移) */
    YI_ADD,
    YI_SUB,
    YI_MUL,
    YI_DIV,
    YI_REM,
    YI_NEG,
    YI_AND,
    YI_OR,
    YI_XOR,
    YI_NOT,
    YI_SHL,
    YI_SHR,
    YI_ASHR,
    YI_ICMP,
    YI_FCMP,
    YI_CAST,
    YI_BR,
    YI_CONDBR,
    YI_RET,
    YI_CALL,
    YI_CALL_C,
    YI_CALL_VIRT,
    YI_CALL_IFACE,
    YI_CALL_IND,
    YI_NEW,
    YI_MEMCPY,
    YI_RETAIN,
    YI_RELEASE,
    YI_THROW,
    YI_RETHROW,
    YI_TRY_BEGIN,
    YI_TRY_END,
    YI_CLEANUP_MARK,
    YI_CLEANUP_PUSH,
    YI_CLEANUP_RUN,
    YI_LOAD_ERR,
    YI_IS_INSTANCE,
    YI_ITAB,
    YI_GLOBAL_ADDR,
    YI_FUNC_ADDR,
    YI_BOX,        /* 装箱：dst = box(a) */
    YI_UNBOX,      /* 拆箱：dst = unbox(a) */
    YI_FRAME_ADDR, /* dst = 当前帧基址（rbp），用于 defer 环境 */
    YI_SWITCH,     /* 多路跳转（字符串/整数由前置比较实现，此指令用于整数表） */
} YirOp;

typedef struct YirInst {
    YirOp op;
    Type *type;        /* 结果类型 */
    int32_t dst;       /* 结果虚拟寄存器，-1 表示无 */
    int32_t a;
    int32_t b;
    int32_t c;
    int64_t imm;
    int32_t imm2;
    double fimm;
    const char *str;   /* 字符串常量 / 符号名 / 谓词 / 清理函数名 */
    int32_t label;     /* 目标基本块 */
    int32_t label2;
    int32_t nargs;
    int32_t *args;
    int32_t line;
} YirInst;

typedef struct YirBlock {
    int32_t id;
    Vec insts;         /* YirInst */
    bool terminated;
} YirBlock;

typedef struct YirParam {
    int32_t vreg;
    Type *type;
} YirParam;

typedef struct YirFunc {
    const char *name;        /* 符号名（已修饰） */
    const char *display_name;/* 源码名，用于调试 */
    Type *ret;
    Vec params;              /* YirParam */
    Vec blocks;              /* YirBlock */
    int32_t vreg_count;
    Vec vreg_types;          /* Type* */
    bool is_thunk;           /* defer 清理 thunk：首参数为环境指针 */
    bool is_export;
    bool uses_cleanup;
    bool uses_try;
    int32_t frame_slots;     /* 由后端回填 */
    int32_t info_cur;        /* 当前基本块编号（构建期使用） */
} YirFunc;

typedef struct YirGlobal {
    const char *name;
    Type *type;
    bool is_const;
    int64_t init_i;
    double init_f;
    const char *init_str;
    const char *label;       /* 汇编标签 */
} YirGlobal;

typedef struct YirTypeDesc {
    const char *label;
    const char *name;
    const char *parent_label;   /* 父类描述符标签，NULL 表示无 */
    struct YirTypeDesc *parent;
    int64_t size;
    int64_t kind;
    int32_t iface_count;
    Vec iface_ids;           /* int32_t */
    Vec iface_labels;        /* const char* 接口表标签 */
    const char *dtor;        /* 析构函数符号，可为 NULL */
    int32_t vtable_count;
    Vec vtable_syms;         /* const char* 虚表槽 */
} YirTypeDesc;

typedef struct YirItab {
    const char *label;
    Vec syms;      /* const char* 方法符号，按接口方法顺序 */
    int64_t iface_id;
} YirItab;

typedef struct YirModule {
    Vec funcs;        /* YirFunc* */
    Vec globals;      /* YirGlobal* */
    Vec type_descs;   /* YirTypeDesc* */
    Vec strings;      /* const char*：字符串字面量文本 */
    Vec string_labels;/* const char*：与 strings 对应的汇编标签 */
    Vec externs;      /* const char* 外部符号 */
    Vec itabs;        /* YirItab* */
    const char *name;
} YirModule;

YirModule *yir_module_new(Arena *a, const char *name);
YirFunc *yir_func_new(Arena *a, YirModule *m, const char *sym, const char *display, Type *ret);
YirBlock *yir_block_new(Arena *a, YirFunc *f);
void yir_switch_block(YirFunc *f, int32_t block_id);
int32_t yir_new_vreg(YirFunc *f, Type *t);
YirInst *yir_emit(Arena *a, YirFunc *f, YirOp op);
YirInst *yir_emit2(Arena *a, YirFunc *f, YirOp op, Type *t, int32_t dst);
const char *yir_add_string(YirModule *m, const char *s);
void yir_add_extern(YirModule *m, const char *sym);
bool yir_verify(YirModule *m, Diag *diag);
void yir_print(FILE *out, YirModule *m, Type **all_types, int32_t ntypes);
const char *yir_op_name(YirOp op);

#endif /* YI_YIR_H */
