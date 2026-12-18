#include "ast.h"

static const char *kNodeNames[] = {
    "program",    "import",     "import-item", "export",     "var",
    "func",       "param",      "type-param",  "class",      "struct",
    "enum",       "enum-item",  "iface",       "alias",      "extern",
    "field",      "method",     "block",       "if",         "while",
    "for",        "foreach",    "switch",      "case",       "break",
    "continue",   "return",     "throw",       "try",        "catch",
    "defer",      "using",      "unsafe",      "test",       "expr-stmt",
    "int",        "float",      "string",      "bool",       "nil",
    "ident",      "this",       "super",       "binary",     "unary",
    "postfix",    "assign",     "ternary",     "call",       "index",
    "member",     "ptr-member", "new",         "cast",       "as",
    "is",         "array-lit",  "map-lit",     "map-entry",  "struct-lit",
    "struct-init","lambda",     "range",       "sizeof",     "offsetof",
    "group",      "type-name",  "type-generic","type-array", "type-ptr",
    "type-func",
};

const char *node_kind_name(NodeKind k) {
    if ((int)k < 0 || (int)k >= (int)(sizeof(kNodeNames) / sizeof(kNodeNames[0]))) return "?";
    return kNodeNames[k];
}

Node *node_new(Arena *a, NodeKind kind, int32_t line, int32_t col) {
    Node *n = (Node *)arena_calloc(a, 1, sizeof(Node));
    n->kind = kind;
    n->line = line;
    n->col = col;
    return n;
}

void node_list_push(Node **head, Node *n) {
    if (!n) return;
    if (!*head) {
        *head = n;
        return;
    }
    Node *p = *head;
    while (p->next) p = p->next;
    p->next = n;
}

int32_t node_list_len(Node *head) {
    int32_t n = 0;
    for (Node *p = head; p; p = p->next) n++;
    return n;
}

/* ============================================================ AST 打印 */

static void indent(int32_t n) {
    for (int32_t i = 0; i < n; i++) fputs("  ", stdout);
}

static void dump_node(Node *n, int32_t depth);

static void dump_children(int32_t depth, Node *first) {
    for (Node *p = first; p; p = p->next) dump_node(p, depth);
}

static void dump_type(Node *t, int32_t depth) {
    if (!t) {
        printf(" <none>");
        return;
    }
    dump_node(t, depth);
}

static void dump_node(Node *n, int32_t depth) {
    if (!n) return;
    indent(depth);
    printf("(%s", node_kind_name(n->kind));
    switch (n->kind) {
        case N_INT: printf(" %lld", (long long)n->ival); break;
        case N_FLOAT: printf(" %g", n->fval); break;
        case N_STRING: printf(" \"%s\"", n->str ? n->str : ""); break;
        case N_BOOL: printf(" %s", n->ival ? "true" : "false"); break;
        case N_IDENT:
        case N_MEMBER:
        case N_PTR_MEMBER:
        case N_TYPE_NAME:
        case N_TYPE_GENERIC:
        case N_ALIAS_DECL:
            printf(" %s", n->name ? n->name : "?");
            break;
        default:
            if (n->name) printf(" %s", n->name);
            break;
    }
    if (n->kind == N_BINARY || n->kind == N_UNARY || n->kind == N_ASSIGN ||
        n->kind == N_POSTFIX) {
        printf(" %s", n->str ? n->str : "?");
    }
    if (n->flags & NF_CONST) printf(" const");
    if (n->flags & NF_STATIC) printf(" static");
    if (n->flags & NF_PRIVATE) printf(" private");
    if (n->flags & NF_PROTECTED) printf(" protected");
    if (n->flags & NF_OVERRIDE) printf(" override");
    if (n->flags & NF_WEAK) printf(" weak");
    if (n->flags & NF_EXPORT) printf(" export");
    if (n->flags & NF_EXTERN) printf(" extern");
    if (n->flags & NF_ASYNC) printf(" async");
    if (n->flags & NF_VARARGS) printf(" ...");
    if (n->flags & NF_INCLUSIVE) printf(" inclusive");
    printf("\n");

    switch (n->kind) {
        case N_IMPORT:
            if (n->str) {
                indent(depth + 1);
                printf("path \"%s\"\n", n->str);
            }
            if (n->a) {
                indent(depth + 1);
                printf("(items\n");
                dump_children(depth + 2, n->a);
                indent(depth + 1);
                printf(")\n");
            }
            break;
        case N_TYPE_ARRAY:
            dump_type(n->a, depth + 1);
            indent(depth + 1);
            printf("size %lld\n", (long long)n->ival);
            break;
        case N_TYPE_FUNC:
            indent(depth + 1);
            printf("(params\n");
            dump_children(depth + 2, n->a);
            indent(depth + 1);
            printf(")\n");
            indent(depth + 1);
            printf("(ret\n");
            dump_type(n->b, depth + 2);
            indent(depth + 1);
            printf(")\n");
            break;
        default:
            if (n->a) dump_children(depth + 1, n->a);
            if (n->b) dump_node(n->b, depth + 1);
            if (n->c) dump_node(n->c, depth + 1);
            if (n->d) dump_node(n->d, depth + 1);
            break;
    }
    indent(depth);
    printf(")\n");
}

void ast_dump(SourceFile *sf, Node *root) {
    if (sf) printf("; file %s\n", sf->path);
    dump_children(0, root);
}
