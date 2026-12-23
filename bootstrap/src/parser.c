#include "parser.h"

typedef struct Parser {
    Arena *a;
    SourceFile *sf;
    Diag *diag;
    Token *toks;
    int32_t count;
    int32_t pos;
    int32_t pending_gt;
    int32_t silent;   /* > 0 时抑制诊断输出（用于回溯） */
} Parser;

/* ------------------------------------------------------------- 词法辅助 */

static Token *cur(Parser *P) { return &P->toks[P->pos]; }
static Token *peek(Parser *P, int32_t n) {
    int32_t i = P->pos + n;
    if (i >= P->count) i = P->count - 1;
    return &P->toks[i];
}
static bool check(Parser *P, TokKind k) { return cur(P)->kind == k; }

static Token *adv(Parser *P) {
    Token *t = &P->toks[P->pos];
    if (P->pos < P->count - 1) P->pos++;
    return t;
}

static bool match(Parser *P, TokKind k) {
    if (check(P, k)) {
        adv(P);
        return true;
    }
    return false;
}

static void err_at(Parser *P, Token *t, const char *code, const char *fmt, ...) {
    if (P->silent > 0) return;
    va_list ap;
    va_start(ap, fmt);
    char buf[512];
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    diag_error(P->diag, P->sf, t->line, t->col, code, "%s", buf);
}

static Token *expect(Parser *P, TokKind k, const char *what) {
    if (check(P, k)) return adv(P);
    Token *t = cur(P);
    const char *got = token_kind_name(t->kind);
    err_at(P, t, "E2002", "期望%s，实际是 '%s'", what, got);
    return t;
}

static bool at_nl(Parser *P) { return cur(P)->nl_before; }
static bool at_end(Parser *P) { return check(P, TK_EOF) || check(P, TK_RBRACE); }

/* 语句结束：';' 或换行 */
static void end_stmt(Parser *P) {
    if (match(P, TK_SEMI)) return;
    if (at_end(P) || at_nl(P)) return;
    err_at(P, cur(P), "E2001", "语句末尾需要换行或 ';'");
    while (!at_end(P) && !at_nl(P)) adv(P);
}

static Node *node_at(Parser *P, NodeKind k, Token *t) {
    return node_new(P->a, k, t->line, t->col);
}

/* --------------------------------------------------------------- 类型 */

static Node *parse_type(Parser *P);
static Node *parse_expr(Parser *P);
static Node *parse_block(Parser *P);
static Node *parse_stmt(Parser *P);
static Node *parse_param(Parser *P);
static Node *parse_type_params(Parser *P);

static bool at_gt(Parser *P) { return check(P, TK_GT) || P->pending_gt > 0; }

static void eat_gt(Parser *P) {
    if (P->pending_gt > 0) {
        P->pending_gt--;
        return;
    }
    if (check(P, TK_GT)) {
        adv(P);
        return;
    }
    if (check(P, TK_SHR)) {
        adv(P);
        P->pending_gt++;   /* 拆分 '>>'，剩余一个 '>' */
        return;
    }
    err_at(P, cur(P), "E2003", "期望 '>'");
}

static Node *parse_type_args(Parser *P) {
    /* '(' 之前的 '<' 已经消费 */
    Node *list = NULL;
    for (;;) {
        Node *t = parse_type(P);
        if (!t) break;
        node_list_push(&list, t);
        if (match(P, TK_COMMA)) continue;
        break;
    }
    eat_gt(P);
    return list;
}

static Node *parse_type(Parser *P) {
    Node *t = NULL;
    Token *tk = cur(P);
    if (match(P, TK_FUNCTION)) {
        t = node_at(P, N_TYPE_FUNC, tk);
        expect(P, TK_LPAREN, "'('");
        Node *params = NULL;
        if (!check(P, TK_RPAREN)) {
            for (;;) {
                Node *pt = parse_type(P);
                if (!pt) break;
                node_list_push(&params, pt);
                if (!match(P, TK_COMMA)) break;
            }
        }
        expect(P, TK_RPAREN, "')'");
        t->a = params;
        if (match(P, TK_COLON)) t->b = parse_type(P);
        return t;
    }
    if (check(P, TK_IDENT) || check(P, TK_VOID) || check(P, TK_NIL)) {
        Token *id = adv(P);
        const char *name = id->kind == TK_VOID ? "void" : id->kind == TK_NIL ? "nil" : id->text;
        /* 模块限定类型名（fs.File / crypto.Hash）：stage-0 的 import 只是伪命名空间，
         * 类型本身按裸名注册，这里逐段向后吸收，最后只保留末段。 */
        while (check(P, TK_DOT) && peek(P, 1)->kind == TK_IDENT) {
            adv(P);
            name = adv(P)->text;
        }
        if (check(P, TK_LT)) {
            adv(P);
            Node *args = parse_type_args(P);
            t = node_at(P, N_TYPE_GENERIC, id);
            t->name = name;
            t->a = args;
        } else {
            t = node_at(P, N_TYPE_NAME, id);
            t->name = name;
        }
    } else {
        err_at(P, tk, "E2004", "期望类型，实际是 '%s'", token_kind_name(tk->kind));
        return NULL;
    }
    /* 后缀固定长度数组 */
    while (check(P, TK_LBRACKET)) {
        Token *lb = adv(P);
        Node *arr = node_at(P, N_TYPE_ARRAY, lb);
        arr->a = t;
        if (check(P, TK_INT)) {
            arr->ival = adv(P)->ival;
        } else if (check(P, TK_RBRACKET)) {
            arr->ival = 0;
        } else {
            err_at(P, cur(P), "E2005", "固定长度数组需要编译期常量长度");
            while (!at_end(P) && !check(P, TK_RBRACKET)) adv(P);
        }
        expect(P, TK_RBRACKET, "']'");
        t = arr;
    }
    return t;
}

/* --------------------------------------------------------------- 表达式 */

static int32_t bin_prec(TokKind k) {
    switch (k) {
        case TK_OROR: return 1;
        case TK_ANDAND: return 2;
        case TK_PIPE: return 3;
        case TK_CARET: return 4;
        case TK_AMP: return 5;
        case TK_EQ:
        case TK_NE: return 6;
        case TK_LT:
        case TK_GT:
        case TK_LE:
        case TK_GE: return 7;
        case TK_SHL:
        case TK_SHR: return 8;
        case TK_PLUS:
        case TK_MINUS: return 9;
        case TK_STAR:
        case TK_SLASH:
        case TK_PERCENT: return 10;
        default: return 0;
    }
}

static const char *tok_op_text(TokKind k) {
    switch (k) {
        case TK_PLUS: return "+";
        case TK_MINUS: return "-";
        case TK_STAR: return "*";
        case TK_SLASH: return "/";
        case TK_PERCENT: return "%";
        case TK_EQ: return "==";
        case TK_NE: return "!=";
        case TK_LT: return "<";
        case TK_GT: return ">";
        case TK_LE: return "<=";
        case TK_GE: return ">=";
        case TK_ANDAND: return "&&";
        case TK_OROR: return "||";
        case TK_AMP: return "&";
        case TK_PIPE: return "|";
        case TK_CARET: return "^";
        case TK_SHL: return "<<";
        case TK_SHR: return ">>";
        case TK_QQ: return "??";
        case TK_ASSIGN: return "=";
        case TK_PLUS_ASSIGN: return "+=";
        case TK_MINUS_ASSIGN: return "-=";
        case TK_STAR_ASSIGN: return "*=";
        case TK_SLASH_ASSIGN: return "/=";
        case TK_PERCENT_ASSIGN: return "%=";
        case TK_AMP_ASSIGN: return "&=";
        case TK_PIPE_ASSIGN: return "|=";
        case TK_CARET_ASSIGN: return "^=";
        case TK_SHL_ASSIGN: return "<<=";
        case TK_SHR_ASSIGN: return ">>=";
        case TK_NOT: return "!";
        case TK_TILDE: return "~";
        case TK_INC: return "++";
        case TK_DEC: return "--";
        default: return "?";
    }
}

static bool is_assign_op(TokKind k) {
    switch (k) {
        case TK_ASSIGN:
        case TK_PLUS_ASSIGN:
        case TK_MINUS_ASSIGN:
        case TK_STAR_ASSIGN:
        case TK_SLASH_ASSIGN:
        case TK_PERCENT_ASSIGN:
        case TK_AMP_ASSIGN:
        case TK_PIPE_ASSIGN:
        case TK_CARET_ASSIGN:
        case TK_SHL_ASSIGN:
        case TK_SHR_ASSIGN: return true;
        default: return false;
    }
}

static Node *parse_primary(Parser *P);

/* 尝试识别 lambda 参数列表：(a: int, b: int): ret => */
static Node *try_parse_lambda(Parser *P) {
    int32_t save = P->pos;
    P->silent++;
    Node *n = NULL;
    if (!check(P, TK_LPAREN)) {
        P->silent--;
        return NULL;
    }
    Token *lp = adv(P);
    Node *params = NULL;
    bool ok = true;
    if (!check(P, TK_RPAREN)) {
        for (;;) {
            if (!check(P, TK_IDENT)) {
                ok = false;
                break;
            }
            Token *pn = adv(P);
            if (!check(P, TK_COLON)) {
                ok = false;
                break;
            }
            adv(P);
            Node *pt = parse_type(P);
            if (!pt) {
                ok = false;
                break;
            }
            Node *p = node_at(P, N_PARAM, pn);
            p->name = pn->text;
            p->a = pt;
            node_list_push(&params, p);
            if (!match(P, TK_COMMA)) break;
        }
    }
    if (ok) ok = match(P, TK_RPAREN);
    Node *ret = NULL;
    if (ok && match(P, TK_COLON)) {
        ret = parse_type(P);
        if (!ret) ok = false;
    }
    if (ok && match(P, TK_FAT_ARROW)) {
        n = node_at(P, N_LAMBDA, lp);
        n->a = params;
        n->b = ret;
        if (check(P, TK_LBRACE)) {
            n->c = parse_block(P);
            n->str = "block";
        } else {
            n->c = parse_expr(P);
            n->str = "expr";
        }
    }
    P->silent--;
    if (!n) {
        P->pos = save;
        return NULL;
    }
    return n;
}

/* 判断 '(' 后是否为类型转换 (Type)expr */
static bool looks_like_cast(Parser *P) {
    int32_t save = P->pos;
    int32_t save_gt = P->pending_gt;
    P->silent++;
    bool ok = false;
    if (check(P, TK_LPAREN)) {
        adv(P);
        Node *t = parse_type(P);
        if (t && check(P, TK_RPAREN)) ok = true;
    }
    P->silent--;
    P->pos = save;
    P->pending_gt = save_gt;
    return ok;
}

static Node *parse_call_args(Parser *P, Node **out_named) {
    Node *args = NULL;
    *out_named = NULL;
    if (check(P, TK_RPAREN)) return NULL;
    for (;;) {
        /* 命名参数：ident '=' expr */
        if (check(P, TK_IDENT) && peek(P, 1)->kind == TK_ASSIGN) {
            Token *id = adv(P);
            adv(P);
            Node *v = parse_expr(P);
            Node *named = node_at(P, N_PARAM, id);
            named->name = id->text;
            named->a = v;
            named->flags |= NF_DEFAULT;   /* 复用标志位：命名参数 */
            node_list_push(out_named, named);
        } else {
            Node *e = parse_expr(P);
            if (e) node_list_push(&args, e);
        }
        if (!match(P, TK_COMMA)) break;
        if (check(P, TK_RPAREN)) break;
    }
    return args;
}

static Node *parse_postfix(Parser *P) {
    Node *e = parse_primary(P);
    if (!e) return NULL;
    for (;;) {
        Token *t = cur(P);
        if (check(P, TK_DOT)) {
            adv(P);
            Token *id = expect(P, TK_IDENT, "成员名");
            Node *m = node_at(P, N_MEMBER, id);
            m->a = e;
            m->name = id->text;
            e = m;
        } else if (check(P, TK_QUESTION_DOT)) {
            adv(P);
            if (check(P, TK_LBRACKET)) {
                adv(P);
                Node *idx = node_at(P, N_INDEX, t);
                idx->a = e;
                idx->b = parse_expr(P);
                idx->flags |= NF_NULLSAFE;
                expect(P, TK_RBRACKET, "']'");
                e = idx;
            } else if (check(P, TK_LPAREN)) {
                adv(P);
                Node *call = node_at(P, N_CALL, t);
                call->a = e;
                call->b = parse_call_args(P, &call->c);
                call->flags |= NF_NULLSAFE;
                expect(P, TK_RPAREN, "')'");
                e = call;
            } else {
                Token *id = expect(P, TK_IDENT, "成员名");
                Node *m = node_at(P, N_MEMBER, id);
                m->a = e;
                m->name = id->text;
                m->flags |= NF_NULLSAFE;
                e = m;
            }
        } else if (check(P, TK_ARROW)) {
            adv(P);
            Token *id = expect(P, TK_IDENT, "字段名");
            Node *m = node_at(P, N_PTR_MEMBER, id);
            m->a = e;
            m->name = id->text;
            e = m;
        } else if (check(P, TK_LBRACKET)) {
            adv(P);
            Node *idx = node_at(P, N_INDEX, t);
            idx->a = e;
            idx->b = parse_expr(P);
            expect(P, TK_RBRACKET, "']'");
            e = idx;
        } else if (check(P, TK_LPAREN)) {
            adv(P);
            Node *call = node_at(P, N_CALL, t);
            call->a = e;
            call->b = parse_call_args(P, &call->c);
            expect(P, TK_RPAREN, "')'");
            e = call;
        } else if ((check(P, TK_INC) || check(P, TK_DEC)) && !at_nl(P)) {
            /* 行首的 ++ / -- 属于下一条语句的前缀自增，不能并到这里的表达式上 */
            Token *op = adv(P);
            Node *p = node_at(P, N_POSTFIX, op);
            p->str = tok_op_text(op->kind);
            p->a = e;
            e = p;
        } else if (check(P, TK_AS)) {
            adv(P);
            Node *as = node_at(P, N_AS, t);
            as->a = e;
            as->b = parse_type(P);
            e = as;
        } else if (check(P, TK_IS)) {
            adv(P);
            Node *is = node_at(P, N_IS, t);
            is->a = e;
            is->b = parse_type(P);
            e = is;
        } else {
            break;
        }
    }
    return e;
}

static Node *parse_unary(Parser *P) {
    Token *t = cur(P);
    switch (t->kind) {
        case TK_NOT:
        case TK_TILDE:
        case TK_MINUS:
        case TK_PLUS:
        case TK_STAR:
        case TK_AMP:
        case TK_INC:
        case TK_DEC: {
            adv(P);
            Node *n = node_at(P, N_UNARY, t);
            n->str = tok_op_text(t->kind);
            n->a = parse_unary(P);
            return n;
        }
        default: return parse_postfix(P);
    }
}

static Node *parse_binary(Parser *P, int32_t min_prec) {
    Node *lhs = parse_unary(P);
    if (!lhs) return NULL;
    for (;;) {
        TokKind k = cur(P)->kind;
        /* 区间表达式：.. / ..=（优先级最低） */
        if (k == TK_DOTDOT || k == TK_DOTDOT_EQ) {
            if (min_prec > 0) break;
            Token *op = adv(P);
            Node *hi = parse_binary(P, 0);
            Node *r = node_at(P, N_RANGE, op);
            r->a = lhs;
            r->b = hi;
            if (k == TK_DOTDOT_EQ) r->flags |= NF_INCLUSIVE;
            lhs = r;
            break;
        }
        int32_t p = bin_prec(k);
        if (p == 0 || p <= min_prec) break;
        Token *op = adv(P);
        Node *rhs = parse_binary(P, p);
        Node *n = node_at(P, N_BINARY, op);
        n->str = tok_op_text(k);
        n->a = lhs;
        n->b = rhs;
        lhs = n;
    }
    return lhs;
}

static Node *parse_ternary(Parser *P) {
    Node *cond = parse_binary(P, 0);
    if (check(P, TK_QUESTION)) {
        Token *q = adv(P);
        Node *n = node_at(P, N_TERNARY, q);
        n->a = cond;
        n->b = parse_expr(P);
        expect(P, TK_COLON, "':'");
        n->c = parse_expr(P);
        return n;
    }
    return cond;
}

static Node *parse_expr(Parser *P) {
    Node *lhs = parse_ternary(P);
    if (!lhs) return NULL;
    TokKind k = cur(P)->kind;
    if (is_assign_op(k)) {
        Token *op = adv(P);
        Node *n = node_at(P, N_ASSIGN, op);
        n->str = tok_op_text(k);
        n->a = lhs;
        n->b = parse_expr(P);
        return n;
    }
    return lhs;
}

/* 聚合字面量：Map / Struct 由键的类型区分 */
static Node *parse_brace_literal(Parser *P) {
    Token *lb = adv(P);   /* '{' */
    bool is_map = false;
    if (check(P, TK_STRING)) is_map = true;
    Node *entries = NULL;
    if (!check(P, TK_RBRACE)) {
        for (;;) {
            if (check(P, TK_IDENT) || check(P, TK_STRING)) {
                Token *key = adv(P);
                expect(P, TK_COLON, "':'");
                Node *v = parse_expr(P);
                Node *e = node_at(P, is_map ? N_MAP_ENTRY : N_STRUCT_INIT, key);
                e->name = key->text;
                e->a = v;
                if (is_map) {
                    Node *kn = node_at(P, N_STRING, key);
                    kn->str = key->str;
                    kn->str_len = key->str_len;
                    e->b = kn;
                }
                node_list_push(&entries, e);
            } else {
                err_at(P, cur(P), "E2006", "聚合字面量需要 'key: value' 形式");
                while (!at_end(P) && !check(P, TK_COMMA) && !check(P, TK_RBRACE)) adv(P);
            }
            if (!match(P, TK_COMMA)) break;
            if (check(P, TK_RBRACE)) break;
        }
    }
    expect(P, TK_RBRACE, "'}'");
    Node *n = node_at(P, is_map ? N_MAP_LIT : N_STRUCT_LIT, lb);
    n->a = entries;
    return n;
}

static Node *parse_primary(Parser *P) {
    Token *t = cur(P);
    switch (t->kind) {
        case TK_INT: {
            adv(P);
            Node *n = node_at(P, N_INT, t);
            n->ival = t->ival;
            return n;
        }
        case TK_FLOAT: {
            adv(P);
            Node *n = node_at(P, N_FLOAT, t);
            n->fval = t->fval;
            return n;
        }
        case TK_STRING: {
            adv(P);
            Node *n = node_at(P, N_STRING, t);
            n->str = t->str;
            n->str_len = t->str_len;
            return n;
        }
        case TK_TRUE:
        case TK_FALSE: {
            adv(P);
            Node *n = node_at(P, N_BOOL, t);
            n->ival = t->kind == TK_TRUE;
            return n;
        }
        case TK_NIL: {
            adv(P);
            return node_at(P, N_NIL, t);
        }
        case TK_THIS: {
            adv(P);
            return node_at(P, N_THIS, t);
        }
        case TK_SUPER: {
            adv(P);
            return node_at(P, N_SUPER, t);
        }
        case TK_LPAREN: {
            Node *lam = try_parse_lambda(P);
            if (lam) return lam;
            if (looks_like_cast(P)) {
                adv(P);
                Node *ty = parse_type(P);
                expect(P, TK_RPAREN, "')'");
                Node *n = node_at(P, N_CAST, t);
                n->a = ty;
                n->b = parse_unary(P);
                return n;
            }
            adv(P);
            Node *inner = parse_expr(P);
            expect(P, TK_RPAREN, "')'");
            Node *g = node_at(P, N_GROUP, t);
            g->a = inner;
            return g;
        }
        case TK_LBRACKET: {
            adv(P);
            Node *n = node_at(P, N_ARRAY_LIT, t);
            Node *elems = NULL;
            if (!check(P, TK_RBRACKET)) {
                for (;;) {
                    Node *e = parse_expr(P);
                    if (!e) break;
                    node_list_push(&elems, e);
                    if (!match(P, TK_COMMA)) break;
                    if (check(P, TK_RBRACKET)) break;
                }
            }
            expect(P, TK_RBRACKET, "']'");
            n->a = elems;
            return n;
        }
        case TK_LBRACE: return parse_brace_literal(P);
        case TK_NEW: {
            adv(P);
            Node *n = node_at(P, N_NEW, t);
            n->a = parse_type(P);
            expect(P, TK_LPAREN, "'('");
            n->b = parse_call_args(P, &n->c);
            expect(P, TK_RPAREN, "')'");
            return n;
        }
        case TK_FUNCTION: {
            /* 完整形式 Lambda：function(params): ret { } */
            adv(P);
            Node *n = node_at(P, N_LAMBDA, t);
            expect(P, TK_LPAREN, "'('");
            Node *params = NULL;
            if (!check(P, TK_RPAREN)) {
                for (;;) {
                    Node *p = parse_param(P);
                    if (!p) break;
                    node_list_push(&params, p);
                    if (!match(P, TK_COMMA)) break;
                }
            }
            expect(P, TK_RPAREN, "')'");
            n->a = params;
            if (match(P, TK_COLON)) n->b = parse_type(P);
            n->c = parse_block(P);
            n->str = "block";
            return n;
        }
        case TK_IDENT: {
            /* sizeof / offsetof 特殊处理 */
            if (t->len == 6 && memcmp(t->text, "sizeof", 6) == 0 && peek(P, 1)->kind == TK_LPAREN) {
                adv(P);
                adv(P);
                Node *n = node_at(P, N_SIZEOF, t);
                n->a = parse_type(P);
                expect(P, TK_RPAREN, "')'");
                return n;
            }
            if (t->len == 8 && memcmp(t->text, "offsetof", 8) == 0 && peek(P, 1)->kind == TK_LPAREN) {
                adv(P);
                adv(P);
                Node *n = node_at(P, N_OFFSETOF, t);
                n->a = parse_type(P);
                expect(P, TK_COMMA, "','");
                Token *f = expect(P, TK_IDENT, "字段名");
                n->name = f->text;
                expect(P, TK_RPAREN, "')'");
                return n;
            }
            adv(P);
            Node *n = node_at(P, N_IDENT, t);
            n->name = t->text;
            /* 显式泛型实参：ident<...>( */
            if (check(P, TK_LT)) {
                int32_t save = P->pos;
                int32_t save_gt = P->pending_gt;
                P->silent++;
                adv(P);
                Node *args = parse_type_args(P);
                P->silent--;
                if (args && check(P, TK_LPAREN)) {
                    n->a = args;
                } else {
                    P->pos = save;
                    P->pending_gt = save_gt;
                }
            }
            return n;
        }
        default:
            err_at(P, t, "E2007", "期望表达式，实际是 '%s'", token_kind_name(t->kind));
            adv(P);
            return NULL;
    }
}

/* --------------------------------------------------------------- 语句 */

static Node *parse_var_decl(Parser *P, int32_t flags) {
    Token *kw = adv(P);   /* var / let / const */
    if (kw->kind == TK_CONST) flags |= NF_CONST;
    Token *id = expect(P, TK_IDENT, "变量名");
    Node *n = node_at(P, N_VAR_DECL, id);
    n->name = id->text;
    n->flags |= flags;
    if (match(P, TK_COLON)) n->a = parse_type(P);
    if (match(P, TK_ASSIGN)) n->b = parse_expr(P);
    return n;
}

static Node *parse_if(Parser *P) {
    Token *kw = adv(P);
    Node *n = node_at(P, N_IF, kw);
    n->a = parse_expr(P);
    n->b = parse_block(P);
    if (match(P, TK_ELSE)) {
        if (check(P, TK_IF)) {
            n->c = parse_if(P);
        } else {
            n->c = parse_block(P);
        }
    }
    return n;
}

static Node *parse_while(Parser *P) {
    Token *kw = adv(P);
    Node *n = node_at(P, N_WHILE, kw);
    n->a = parse_expr(P);
    n->b = parse_block(P);
    return n;
}

static bool scan_for_in(Parser *P) {
    int32_t i = P->pos;
    int32_t depth = 0;
    for (; i < P->count; i++) {
        TokKind k = P->toks[i].kind;
        if (k == TK_LPAREN || k == TK_LBRACKET) depth++;
        else if (k == TK_RPAREN || k == TK_RBRACKET) depth--;
        else if (depth == 0) {
            if (k == TK_IN) return true;
            if (k == TK_SEMI || k == TK_LBRACE || k == TK_EOF) return false;
        }
    }
    return false;
}

static Node *parse_for(Parser *P) {
    Token *kw = adv(P);
    Node *n = node_at(P, N_FOR, kw);
    bool foreach = scan_for_in(P);
    if (foreach) {
        Node *vars = NULL;
        if (check(P, TK_VAR) || check(P, TK_LET) || check(P, TK_CONST)) {
            int32_t f = check(P, TK_CONST) ? NF_CONST : 0;
            adv(P);
            Token *id = expect(P, TK_IDENT, "迭代变量");
            Node *v = node_at(P, N_VAR_DECL, id);
            v->name = id->text;
            v->flags |= f;
            if (match(P, TK_COLON)) v->a = parse_type(P);
            node_list_push(&vars, v);
        } else {
            Token *id = expect(P, TK_IDENT, "迭代变量");
            Node *v = node_at(P, N_VAR_DECL, id);
            v->name = id->text;
            node_list_push(&vars, v);
        }
        if (match(P, TK_COMMA)) {
            Token *id = expect(P, TK_IDENT, "迭代变量");
            Node *v = node_at(P, N_VAR_DECL, id);
            v->name = id->text;
            if (match(P, TK_COLON)) v->a = parse_type(P);
            node_list_push(&vars, v);
        }
        expect(P, TK_IN, "'in'");
        Node *it = parse_expr(P);
        Node *fn = node_at(P, N_FOREACH, kw);
        fn->a = vars;
        fn->b = it;
        fn->c = parse_block(P);
        return fn;
    }

    /* C 风格 for：init; cond; step */
    if (check(P, TK_VAR) || check(P, TK_LET) || check(P, TK_CONST)) {
        n->a = parse_var_decl(P, 0);
    } else if (!check(P, TK_SEMI)) {
        Token *st = cur(P);
        Node *es = node_at(P, N_EXPR_STMT, st);
        es->a = parse_expr(P);
        n->a = es;
    }
    expect(P, TK_SEMI, "';'");
    if (!check(P, TK_SEMI)) n->b = parse_expr(P);
    expect(P, TK_SEMI, "';'");
    if (!check(P, TK_LBRACE)) n->c = parse_expr(P);
    n->d = parse_block(P);
    return n;
}

static Node *parse_switch(Parser *P) {
    Token *kw = adv(P);
    Node *n = node_at(P, N_SWITCH, kw);
    n->a = parse_expr(P);
    expect(P, TK_LBRACE, "'{'");
    Node *cases = NULL;
    while (!at_end(P)) {
        if (match(P, TK_SEMI)) continue;
        Token *ct = cur(P);
        Node *c = NULL;
        if (match(P, TK_CASE)) {
            c = node_at(P, N_CASE, ct);
            Node *vals = NULL;
            for (;;) {
                /* case 常量：整数/字符串/标识符（Enum 成员） */
                Token *v = cur(P);
                if (check(P, TK_INT)) {
                    adv(P);
                    Node *lit = node_at(P, N_INT, v);
                    lit->ival = v->ival;
                    node_list_push(&vals, lit);
                } else if (check(P, TK_STRING)) {
                    adv(P);
                    Node *lit = node_at(P, N_STRING, v);
                    lit->str = v->str;
                    lit->str_len = v->str_len;
                    node_list_push(&vals, lit);
                } else if (check(P, TK_IDENT)) {
                    adv(P);
                    Node *id = node_at(P, N_IDENT, v);
                    id->name = v->text;
                    while (check(P, TK_DOT)) {
                        adv(P);
                        Token *m = expect(P, TK_IDENT, "枚举成员");
                        Node *me = node_at(P, N_MEMBER, m);
                        me->a = id;
                        me->name = m->text;
                        id = me;
                    }
                    node_list_push(&vals, id);
                } else {
                    err_at(P, v, "E2008", "case 需要编译期常量");
                    break;
                }
                if (!match(P, TK_COMMA)) break;
            }
            expect(P, TK_COLON, "':'");
            c->a = vals;
        } else if (match(P, TK_DEFAULT)) {
            c = node_at(P, N_CASE, ct);
            expect(P, TK_COLON, "':'");
            c->a = NULL;
        } else {
            err_at(P, cur(P), "E2009", "switch 内只能是 case 或 default");
            adv(P);
            continue;
        }
        /* case 体：直到下一个 case/default 或 '}' */
        Node *body = NULL;
        while (!at_end(P) && !check(P, TK_CASE) && !check(P, TK_DEFAULT)) {
            if (match(P, TK_SEMI)) continue;
            Node *s = parse_stmt(P);
            if (!s) break;
            node_list_push(&body, s);
        }
        c->b = body;
        node_list_push(&cases, c);
    }
    expect(P, TK_RBRACE, "'}'");
    n->b = cases;
    return n;
}

static Node *parse_try(Parser *P) {
    Token *kw = adv(P);
    Node *n = node_at(P, N_TRY, kw);
    n->a = parse_block(P);
    while (check(P, TK_CATCH)) {
        Token *ct = adv(P);
        Node *c = node_at(P, N_CATCH, ct);
        expect(P, TK_LPAREN, "'('");
        Token *id = expect(P, TK_IDENT, "异常变量");
        c->name = id->text;
        expect(P, TK_COLON, "':'");
        c->a = parse_type(P);
        expect(P, TK_RPAREN, "')'");
        c->b = parse_block(P);
        node_list_push(&n->b, c);
    }
    if (match(P, TK_FINALLY)) n->c = parse_block(P);
    return n;
}

static Node *parse_stmt(Parser *P) {
    Token *t = cur(P);
    switch (t->kind) {
        case TK_LBRACE: return parse_block(P);
        case TK_VAR:
        case TK_LET:
        case TK_CONST: {
            int32_t f = 0;
            Node *d = parse_var_decl(P, f);
            end_stmt(P);
            return d;
        }
        case TK_IF: return parse_if(P);
        case TK_WHILE: return parse_while(P);
        case TK_FOR: return parse_for(P);
        case TK_SWITCH: return parse_switch(P);
        case TK_TRY: return parse_try(P);
        case TK_BREAK: {
            adv(P);
            Node *n = node_at(P, N_BREAK, t);
            end_stmt(P);
            return n;
        }
        case TK_CONTINUE: {
            adv(P);
            Node *n = node_at(P, N_CONTINUE, t);
            end_stmt(P);
            return n;
        }
        case TK_RETURN: {
            adv(P);
            Node *n = node_at(P, N_RETURN, t);
            if (!at_nl(P) && !check(P, TK_RBRACE) && !check(P, TK_SEMI) && !check(P, TK_EOF))
                n->a = parse_expr(P);
            end_stmt(P);
            return n;
        }
        case TK_THROW: {
            adv(P);
            Node *n = node_at(P, N_THROW, t);
            n->a = parse_expr(P);
            end_stmt(P);
            return n;
        }
        case TK_DEFER: {
            adv(P);
            Node *n = node_at(P, N_DEFER, t);
            n->a = parse_expr(P);
            end_stmt(P);
            return n;
        }
        case TK_USING: {
            adv(P);
            Node *n = node_at(P, N_USING, t);
            Token *id = expect(P, TK_IDENT, "资源变量名");
            Node *d = node_at(P, N_VAR_DECL, id);
            d->name = id->text;
            if (match(P, TK_COLON)) d->a = parse_type(P);
            expect(P, TK_ASSIGN, "'='");
            d->b = parse_expr(P);
            n->a = d;
            n->b = parse_block(P);
            return n;
        }
        case TK_UNSAFE: {
            adv(P);
            Node *n = node_at(P, N_UNSAFE, t);
            n->a = parse_block(P);
            return n;
        }
        /* 前缀 ++ / -- 作为独立语句（`++i`）：先构造一元节点再包成表达式语句。
         * 走 default 分支时会被当成"只有一个 ++ 的表达式"，语句末尾报错。 */
        case TK_INC:
        case TK_DEC: {
            adv(P);
            Node *unary = node_at(P, N_UNARY, t);
            unary->str = tok_op_text(t->kind);
            unary->a = parse_unary(P);
            Node *stmt = node_at(P, N_EXPR_STMT, t);
            stmt->a = unary;
            end_stmt(P);
            return stmt;
        }
        case TK_SEMI: {
            adv(P);
            return NULL;
        }
        default: {
            Node *e = parse_expr(P);
            if (!e) {
                adv(P);
                return NULL;
            }
            Node *n = node_at(P, N_EXPR_STMT, t);
            n->a = e;
            end_stmt(P);
            return n;
        }
    }
}

static Node *parse_block(Parser *P) {
    Token *lb = expect(P, TK_LBRACE, "'{'");
    Node *n = node_at(P, N_BLOCK, lb);
    Node *stmts = NULL;
    while (!at_end(P)) {
        if (match(P, TK_SEMI)) continue;
        int32_t before = P->pos;
        Node *s = parse_stmt(P);
        if (s) node_list_push(&stmts, s);
        if (P->pos == before) adv(P);
    }
    expect(P, TK_RBRACE, "'}'");
    n->a = stmts;
    return n;
}

/* --------------------------------------------------------------- 声明 */

static int32_t parse_modifiers(Parser *P) {
    int32_t f = 0;
    for (;;) {
        if (match(P, TK_PUBLIC)) f |= NF_PUBLIC;
        else if (match(P, TK_PRIVATE)) f |= NF_PRIVATE;
        else if (match(P, TK_PROTECTED)) f |= NF_PROTECTED;
        else if (match(P, TK_STATIC)) f |= NF_STATIC;
        else if (match(P, TK_OVERRIDE)) f |= NF_OVERRIDE;
        else if (match(P, TK_WEAK)) f |= NF_WEAK;
        else if (match(P, TK_ASYNC)) f |= NF_ASYNC;
        else break;
    }
    return f;
}

static Node *parse_type_params(Parser *P) {
    /* '<' 已消费 */
    Node *list = NULL;
    for (;;) {
        Token *id = expect(P, TK_IDENT, "类型参数名");
        Node *tp = node_at(P, N_TYPE_PARAM, id);
        tp->name = id->text;
        if (match(P, TK_COLON)) {
            Node *cons = NULL;
            for (;;) {
                Node *c = parse_type(P);
                if (!c) break;
                node_list_push(&cons, c);
                if (!match(P, TK_PLUS)) break;
            }
            tp->a = cons;
        }
        node_list_push(&list, tp);
        if (!match(P, TK_COMMA)) break;
    }
    eat_gt(P);
    return list;
}

static Node *parse_param(Parser *P) {
    bool varargs = false;
    /* '...' 在词法上表现为 ".." + "."，此处按组合识别 */
    if (check(P, TK_DOTDOT) && peek(P, 1)->kind == TK_DOT) {
        adv(P);
        adv(P);
        varargs = true;
    }
    Token *id = expect(P, TK_IDENT, "参数名");
    Node *p = node_at(P, N_PARAM, id);
    p->name = id->text;
    if (varargs) p->flags |= NF_VARARGS;
    if (match(P, TK_COLON)) p->a = parse_type(P);
    if (match(P, TK_ASSIGN)) p->b = parse_expr(P);
    return p;
}

static Node *parse_params(Parser *P) {
    Node *params = NULL;
    expect(P, TK_LPAREN, "'('");
    if (!check(P, TK_RPAREN)) {
        for (;;) {
            Node *p = parse_param(P);
            if (!p) break;
            node_list_push(&params, p);
            if (!match(P, TK_COMMA)) break;
            if (check(P, TK_RPAREN)) break;
        }
    }
    expect(P, TK_RPAREN, "')'");
    return params;
}

static Node *parse_func_decl(Parser *P, int32_t flags, Token *kw) {
    Token *name_tok = expect(P, TK_IDENT, "函数名");
    Node *n = node_at(P, N_FUNC_DECL, kw);
    n->name = name_tok->text;
    n->flags |= flags;
    if (check(P, TK_LT)) {
        adv(P);
        n->d = parse_type_params(P);
    }
    n->a = parse_params(P);
    if (match(P, TK_COLON)) n->b = parse_type(P);
    if (check(P, TK_LBRACE)) n->c = parse_block(P);
    if (match(P, TK_AS)) {
        Token *s = expect(P, TK_STRING, "外部符号名字符串");
        n->str = s->str;
    }
    return n;
}

static Node *parse_field(Parser *P, int32_t flags) {
    Token *kw = adv(P);   /* var / let / const */
    if (kw->kind == TK_CONST) flags |= NF_CONST;
    Token *id = expect(P, TK_IDENT, "字段名");
    Node *n = node_at(P, N_FIELD_DECL, id);
    n->name = id->text;
    n->flags |= flags;
    if (match(P, TK_COLON)) n->a = parse_type(P);
    if (match(P, TK_ASSIGN)) n->b = parse_expr(P);
    end_stmt(P);
    return n;
}

static Node *parse_method(Parser *P, int32_t flags, Token *name_tok, Node *params) {
    Node *n = node_at(P, N_METHOD_DECL, name_tok);
    n->name = name_tok->text;
    n->flags |= flags;
    n->a = params;
    if (match(P, TK_COLON)) n->b = parse_type(P);
    if (check(P, TK_LBRACE)) n->c = parse_block(P);
    return n;
}

/* 类/接口成员 */
static Node *parse_class_member(Parser *P, bool is_iface) {
    int32_t flags = parse_modifiers(P);
    if (check(P, TK_VAR) || check(P, TK_LET) || check(P, TK_CONST))
        return parse_field(P, flags);

    Token *t = cur(P);
    if (t->kind != TK_IDENT) {
        err_at(P, t, "E2010", "类成员声明非法：'%s'", token_kind_name(t->kind));
        adv(P);
        return NULL;
    }

    /* init / deinit */
    if (t->len == 4 && memcmp(t->text, "init", 4) == 0 &&
        (peek(P, 1)->kind == TK_LPAREN)) {
        adv(P);
        Node *n = parse_method(P, flags | NF_INIT, t, parse_params(P));
        return n;
    }
    if (t->len == 6 && memcmp(t->text, "deinit", 6) == 0 &&
        (peek(P, 1)->kind == TK_LBRACE)) {
        adv(P);
        Node *n = parse_method(P, flags | NF_DEINIT, t, NULL);
        return n;
    }
    /* get / set 属性访问器 */
    if (t->len == 3 && memcmp(t->text, "get", 3) == 0 && peek(P, 1)->kind == TK_IDENT) {
        adv(P);
        Token *prop = adv(P);
        Node *params = NULL;
        if (check(P, TK_LPAREN)) params = parse_params(P);
        Node *n = parse_method(P, flags | NF_GET, prop, params);
        return n;
    }
    if (t->len == 3 && memcmp(t->text, "set", 3) == 0 && peek(P, 1)->kind == TK_IDENT) {
        adv(P);
        Token *prop = adv(P);
        Node *n = node_at(P, N_METHOD_DECL, prop);
        n->name = prop->text;
        n->flags |= flags | NF_SET;
        n->a = parse_params(P);
        if (check(P, TK_LBRACE)) n->c = parse_block(P);
        return n;
    }

    /* 接口内的内嵌接口：单个标识符（后面不是 '('） */
    if (is_iface && peek(P, 1)->kind != TK_LPAREN && peek(P, 1)->kind != TK_LT) {
        adv(P);
        Node *n = node_at(P, N_TYPE_NAME, t);
        n->name = t->text;
        return n;
    }

    adv(P);
    Node *params = NULL;
    if (check(P, TK_LPAREN)) params = parse_params(P);
    Node *n = parse_method(P, flags, t, params);
    return n;
}

static Node *parse_class_like(Parser *P, NodeKind kind, Token *kw) {
    Token *name_tok = expect(P, TK_IDENT, "类型名");
    Node *n = node_at(P, kind, kw);
    n->name = name_tok->text;
    if (check(P, TK_LT)) {
        adv(P);
        n->c = parse_type_params(P);
    }
    if (match(P, TK_EXTENDS)) n->b = parse_type(P);
    /* implements A, B —— 接口实现按结构匹配，这里只消费语法 */
    if (check(P, TK_IDENT) && cur(P)->len == 10 &&
        memcmp(cur(P)->text, "implements", 10) == 0) {
        adv(P);
        for (;;) {
            expect(P, TK_IDENT, "接口名");
            if (!match(P, TK_COMMA)) break;
        }
    }
    expect(P, TK_LBRACE, "'{'");
    Node *members = NULL;
    bool is_iface = kind == N_IFACE_DECL;
    while (!at_end(P)) {
        if (match(P, TK_SEMI)) continue;
        int32_t before = P->pos;
        Node *m = parse_class_member(P, is_iface);
        if (m) node_list_push(&members, m);
        if (P->pos == before) adv(P);
    }
    expect(P, TK_RBRACE, "'}'");
    n->a = members;
    return n;
}

static Node *parse_struct_decl(Parser *P) {
    Token *kw = adv(P);
    Token *name_tok = expect(P, TK_IDENT, "结构体名");
    Node *n = node_at(P, N_STRUCT_DECL, kw);
    n->name = name_tok->text;
    expect(P, TK_LBRACE, "'{'");
    Node *fields = NULL;
    while (!at_end(P)) {
        if (match(P, TK_SEMI) || match(P, TK_COMMA)) continue;
        int32_t before = P->pos;
        Token *id = expect(P, TK_IDENT, "字段名");
        if (P->pos == before) {
            adv(P);
            continue;
        }
        Node *f = node_at(P, N_FIELD_DECL, id);
        f->name = id->text;
        expect(P, TK_COLON, "':'");
        f->a = parse_type(P);
        if (match(P, TK_ASSIGN)) f->b = parse_expr(P);
        node_list_push(&fields, f);
        if (check(P, TK_COMMA)) adv(P);
    }
    expect(P, TK_RBRACE, "'}'");
    n->a = fields;
    return n;
}

static Node *parse_enum_decl(Parser *P) {
    Token *kw = adv(P);
    Token *name_tok = expect(P, TK_IDENT, "枚举名");
    Node *n = node_at(P, N_ENUM_DECL, kw);
    n->name = name_tok->text;
    if (match(P, TK_COLON)) n->b = parse_type(P);
    expect(P, TK_LBRACE, "'{'");
    Node *items = NULL;
    while (!at_end(P)) {
        if (match(P, TK_COMMA) || match(P, TK_SEMI)) continue;
        int32_t before = P->pos;
        Token *id = expect(P, TK_IDENT, "枚举成员");
        if (P->pos == before) {
            adv(P);
            continue;
        }
        Node *it = node_at(P, N_ENUM_ITEM, id);
        it->name = id->text;
        if (match(P, TK_ASSIGN)) it->a = parse_expr(P);
        node_list_push(&items, it);
        if (check(P, TK_COMMA)) adv(P);
    }
    expect(P, TK_RBRACE, "'}'");
    n->a = items;
    return n;
}

static Node *parse_alias_decl(Parser *P) {
    Token *kw = adv(P);
    Token *id = expect(P, TK_IDENT, "别名");
    Node *n = node_at(P, N_ALIAS_DECL, kw);
    n->name = id->text;
    n->a = parse_type(P);
    end_stmt(P);
    return n;
}

static Node *parse_import_decl(Parser *P) {
    Token *kw = adv(P);
    Node *n = node_at(P, N_IMPORT, kw);
    /* import "路径" [as 别名] */
    Token *path = expect(P, TK_STRING, "模块路径字符串");
    n->str = path->str;
    if (check(P, TK_AS)) {
        adv(P);
        Token *a = expect(P, TK_IDENT, "模块别名");
        n->name = a->text;
    }
    end_stmt(P);
    return n;
}

static Node *parse_test_decl(Parser *P) {
    Token *kw = adv(P);
    Token *name = expect(P, TK_STRING, "测试名");
    Node *n = node_at(P, N_TEST_DECL, kw);
    n->str = name->str;
    n->a = parse_block(P);
    return n;
}

static Node *parse_top_decl(Parser *P) {
    int32_t flags = 0;
    for (;;) {
        if (match(P, TK_EXPORT)) flags |= NF_EXPORT;
        else if (match(P, TK_EXTERN)) flags |= NF_EXTERN;
        else if (match(P, TK_ASYNC)) flags |= NF_ASYNC;
        else break;
    }
    Token *t = cur(P);
    Node *decl = NULL;
    switch (t->kind) {
        case TK_FUNCTION:
            adv(P);
            decl = parse_func_decl(P, flags, t);
            break;
        case TK_VAR:
        case TK_LET:
        case TK_CONST:
            decl = parse_var_decl(P, flags);
            end_stmt(P);
            break;
        case TK_CLASS:
            adv(P);
            decl = parse_class_like(P, N_CLASS_DECL, t);
            break;
        case TK_STRUCT:
            decl = parse_struct_decl(P);
            break;
        case TK_ENUM:
            decl = parse_enum_decl(P);
            break;
        case TK_INTERFACE:
            adv(P);
            decl = parse_class_like(P, N_IFACE_DECL, t);
            break;
        case TK_ALIAS:
            decl = parse_alias_decl(P);
            break;
        case TK_IMPORT:
            decl = parse_import_decl(P);
            break;
        case TK_TEST:
            decl = parse_test_decl(P);
            break;
        default:
            err_at(P, t, "E2011", "顶层只能出现声明，实际是 '%s'", token_kind_name(t->kind));
            adv(P);
            return NULL;
    }
    if (!decl) return NULL;
    if (flags & NF_EXPORT) decl->flags |= NF_EXPORT;
    if ((flags & NF_EXTERN) && !(flags & NF_EXPORT)) {
        Node *ex = node_new(P->a, N_EXTERN_DECL, t->line, t->col);
        ex->a = decl;
        ex->flags |= NF_EXTERN;
        return ex;
    }
    return decl;
}

ParseResult *parse_source(Arena *a, SourceFile *sf, LexResult *lex, bool color) {
    Parser P;
    memset(&P, 0, sizeof(P));
    P.a = a;
    P.sf = sf;
    P.diag = (Diag *)yi_xcalloc(1, sizeof(Diag));
    P.diag->color = color;
    P.toks = lex->tokens;
    P.count = lex->count;

    Node *prog = node_new(a, N_PROGRAM, 1, 1);
    Node *decls = NULL;
    while (!check(&P, TK_EOF)) {
        if (match(&P, TK_SEMI)) continue;
        int32_t before = P.pos;
        Node *d = parse_top_decl(&P);
        if (d) node_list_push(&decls, d);
        if (P.pos == before) adv(&P);
    }
    prog->a = decls;

    ParseResult *r = (ParseResult *)arena_calloc(a, 1, sizeof(ParseResult));
    r->program = prog;
    memcpy(&r->diag, P.diag, sizeof(Diag));
    r->diag.errors += lex->diag.errors;
    free(P.diag);
    return r;
}

