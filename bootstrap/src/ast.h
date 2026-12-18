/*
 * YI AST：统一的节点结构（标签联合的扁平表示），由 arena 分配
 */
#ifndef YI_AST_H
#define YI_AST_H

#include "common.h"

typedef enum NodeKind {
    N_PROGRAM = 0,
    N_IMPORT,
    N_IMPORT_ITEM,
    N_EXPORT,
    N_VAR_DECL,
    N_FUNC_DECL,
    N_PARAM,
    N_TYPE_PARAM,
    N_CLASS_DECL,
    N_STRUCT_DECL,
    N_ENUM_DECL,
    N_ENUM_ITEM,
    N_IFACE_DECL,
    N_ALIAS_DECL,
    N_EXTERN_DECL,
    N_FIELD_DECL,
    N_METHOD_DECL,
    N_BLOCK,
    N_IF,
    N_WHILE,
    N_FOR,
    N_FOREACH,
    N_SWITCH,
    N_CASE,
    N_BREAK,
    N_CONTINUE,
    N_RETURN,
    N_THROW,
    N_TRY,
    N_CATCH,
    N_DEFER,
    N_USING,
    N_UNSAFE,
    N_TEST_DECL,
    N_EXPR_STMT,

    /* 表达式 */
    N_INT,
    N_FLOAT,
    N_STRING,
    N_BOOL,
    N_NIL,
    N_IDENT,
    N_THIS,
    N_SUPER,
    N_BINARY,
    N_UNARY,
    N_POSTFIX,
    N_ASSIGN,
    N_TERNARY,
    N_CALL,
    N_INDEX,
    N_MEMBER,
    N_PTR_MEMBER,
    N_NEW,
    N_CAST,
    N_AS,
    N_IS,
    N_ARRAY_LIT,
    N_MAP_LIT,
    N_MAP_ENTRY,
    N_STRUCT_LIT,
    N_STRUCT_INIT,
    N_LAMBDA,
    N_RANGE,
    N_SIZEOF,
    N_OFFSETOF,
    N_GROUP,

    /* 类型表达式 */
    N_TYPE_NAME,
    N_TYPE_GENERIC,
    N_TYPE_ARRAY,
    N_TYPE_PTR,
    N_TYPE_FUNC,
} NodeKind;

/* 声明/成员标志位 */
enum {
    NF_CONST = 1 << 0,
    NF_STATIC = 1 << 1,
    NF_PUBLIC = 1 << 2,
    NF_PRIVATE = 1 << 3,
    NF_PROTECTED = 1 << 4,
    NF_OVERRIDE = 1 << 5,
    NF_WEAK = 1 << 6,
    NF_EXPORT = 1 << 7,
    NF_EXTERN = 1 << 8,
    NF_ASYNC = 1 << 9,
    NF_VARARGS = 1 << 10,
    NF_GET = 1 << 11,
    NF_SET = 1 << 12,
    NF_INIT = 1 << 13,
    NF_DEINIT = 1 << 14,
    NF_NULLSAFE = 1 << 15,
    NF_INCLUSIVE = 1 << 16,
    NF_DEFAULT = 1 << 17,   /* default 参数 / 默认构造 */
};

typedef struct Node Node;
struct Node {
    NodeKind kind;
    int32_t line;
    int32_t col;
    int32_t flags;
    int64_t ival;      /* 整数字面量 / 固定数组长度 */
    double fval;       /* 浮点字面量 */
    const char *name;  /* 标识符 / 成员名 / 字段名 / 标签 */
    const char *str;   /* 运算符文本 / 模块路径 / 符号名 / 字符串值 */
    int32_t str_len;   /* 字符串字节长度 */
    Node *a;           /* 子节点（语义随 kind 变化） */
    Node *b;
    Node *c;
    Node *d;
    Node *next;        /* 兄弟节点（列表） */

    /* 语义阶段回填 */
    void *type;        /* Type* */
    void *sym;         /* Sym* */
    void *info;        /* 后端附加信息 */
    void *info2;
};

Node *node_new(Arena *a, NodeKind kind, int32_t line, int32_t col);
void node_list_push(Node **head, Node *n);
int32_t node_list_len(Node *head);
const char *node_kind_name(NodeKind k);
void ast_dump(SourceFile *sf, Node *root);   /* 输出到 stdout，便于调试 */

#endif /* YI_AST_H */
