#include "lexer.h"

#include <ctype.h>

typedef struct Lexer {
    Arena *a;
    SourceFile *sf;
    Diag *diag;
    const char *p;
    int32_t line;
    int32_t col;
    Vec toks;
    bool nl;
    bool space;
} Lexer;

typedef struct KwEntry {
    const char *name;
    TokKind kind;
} KwEntry;

static const KwEntry kKeywords[] = {
    {"var", TK_VAR},          {"let", TK_LET},
    {"const", TK_CONST},      {"function", TK_FUNCTION},
    {"return", TK_RETURN},    {"alias", TK_ALIAS},
    {"extern", TK_EXTERN},    {"if", TK_IF},
    {"else", TK_ELSE},        {"switch", TK_SWITCH},
    {"case", TK_CASE},        {"default", TK_DEFAULT},
    {"for", TK_FOR},          {"while", TK_WHILE},
    {"break", TK_BREAK},      {"continue", TK_CONTINUE},
    {"in", TK_IN},            {"class", TK_CLASS},
    {"extends", TK_EXTENDS},  {"interface", TK_INTERFACE},
    {"this", TK_THIS},        {"super", TK_SUPER},
    {"new", TK_NEW},          {"public", TK_PUBLIC},
    {"private", TK_PRIVATE},  {"protected", TK_PROTECTED},
    {"static", TK_STATIC},    {"override", TK_OVERRIDE},
    {"weak", TK_WEAK},        {"struct", TK_STRUCT},
    {"enum", TK_ENUM},        {"async", TK_ASYNC},
    {"await", TK_AWAIT},      {"run", TK_RUN},
    {"try", TK_TRY},          {"catch", TK_CATCH},
    {"finally", TK_FINALLY},  {"throw", TK_THROW},
    {"defer", TK_DEFER},      {"using", TK_USING},
    {"import", TK_IMPORT},    {"export", TK_EXPORT},
    {"is", TK_IS},            {"as", TK_AS},
    {"unsafe", TK_UNSAFE},    {"test", TK_TEST},
    {"true", TK_TRUE},        {"false", TK_FALSE},
    {"nil", TK_NIL},          {"void", TK_VOID},
};

static const char *kKindNames[TK_COUNT] = {
    "eof",        "ident",     "int",         "float",      "string",
    "var",        "let",       "const",       "function",   "return",
    "alias",      "extern",    "if",          "else",       "switch",
    "case",       "default",   "for",         "while",      "break",
    "continue",   "in",        "class",       "extends",    "interface",
    "this",       "super",     "new",         "public",     "private",
    "protected",  "static",    "override",    "weak",       "struct",
    "enum",       "async",     "await",       "run",        "try",
    "catch",      "finally",   "throw",       "defer",      "using",
    "import",     "export",    "is",          "as",         "unsafe",
    "test",       "true",      "false",       "nil",        "void",
    "(",          ")",         "{",           "}",          "[",
    "]",          ",",         ":",           ";",          ".",
    "->",         "=>",          "?",         "?.",          "?[",         "??",
    "+",          "-",         "*",           "/",          "%",
    "++",         "--",        "=",           "==",         "!=",
    "<",          ">",         "<=",          ">=",         "&&",
    "||",         "!",         "&",           "|",          "^",
    "~",          "<<",        ">>",          "+=",         "-=",
    "*=",         "/=",        "%=",          "&=",         "|=",
    "^=",         "<<=",       ">>=",         "..",         "..=",
};

const char *token_kind_name(TokKind k) {
    if (k < 0 || k >= TK_COUNT) return "?";
    return kKindNames[k];
}

const char *token_kind_text(TokKind k) {
    if (k >= TK_LPAREN && k < TK_COUNT) return kKindNames[k];
    return NULL;
}

static char cur(Lexer *L) { return *L->p; }
static char at(Lexer *L, int32_t off) { return L->p[off]; }
static bool eof(Lexer *L) { return *L->p == '\0'; }

static void advance(Lexer *L) {
    if (*L->p == '\0') return;
    if (*L->p == '\n') {
        L->line++;
        L->col = 1;
    } else {
        L->col++;
    }
    L->p++;
}

static void advance_n(Lexer *L, int32_t n) {
    for (int32_t i = 0; i < n; i++) advance(L);
}

static Token *push_tok(Lexer *L, TokKind kind, int32_t line, int32_t col) {
    Token *t = (Token *)vec_push_zero(&L->toks);
    t->kind = kind;
    t->line = line;
    t->col = col;
    t->nl_before = L->nl;
    t->space_before = L->space;
    L->nl = false;
    L->space = false;
    return t;
}

static void skip_trivia(Lexer *L) {
    for (;;) {
        char c = cur(L);
        if (c == '\0') return;
        if (c == '\n') {
            L->nl = true;
            advance(L);
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\r' || c == '\f' || c == '\v') {
            L->space = true;
            advance(L);
            continue;
        }
        if (c == '/' && at(L, 1) == '/') {
            /* 单行注释（/// 文档注释同样跳过） */
            while (cur(L) && cur(L) != '\n') advance(L);
            continue;
        }
        if (c == '/' && at(L, 1) == '*') {
            int32_t sl = L->line, sc = L->col;
            advance_n(L, 2);
            bool closed = false;
            while (!eof(L)) {
                if (cur(L) == '*' && at(L, 1) == '/') {
                    advance_n(L, 2);
                    closed = true;
                    break;
                }
                if (cur(L) == '\n') L->nl = true;
                advance(L);
            }
            if (!closed) diag_error(L->diag, L->sf, sl, sc, "E1002", "注释未闭合");
            continue;
        }
        return;
    }
}

static TokKind keyword_lookup(const char *s, int32_t len) {
    for (size_t i = 0; i < sizeof(kKeywords) / sizeof(kKeywords[0]); i++) {
        if ((int32_t)strlen(kKeywords[i].name) == len && memcmp(kKeywords[i].name, s, (size_t)len) == 0)
            return kKeywords[i].kind;
    }
    return TK_IDENT;
}

static void lex_string(Lexer *L) {
    int32_t line = L->line, col = L->col;
    char quote = cur(L);
    advance(L);
    StrBuf sb;
    sb_init(&sb);
    bool closed = false;
    while (!eof(L)) {
        char c = cur(L);
        if (c == quote) {
            advance(L);
            closed = true;
            break;
        }
        if (c == '\n') break;
        if (c == '\\') {
            advance(L);
            char e = cur(L);
            switch (e) {
                case 'n': sb_putc(&sb, '\n'); advance(L); break;
                case 'r': sb_putc(&sb, '\r'); advance(L); break;
                case 't': sb_putc(&sb, '\t'); advance(L); break;
                case '0': sb_putc(&sb, '\0'); advance(L); break;
                case '\\': sb_putc(&sb, '\\'); advance(L); break;
                case '\'': sb_putc(&sb, '\''); advance(L); break;
                case '"': sb_putc(&sb, '"'); advance(L); break;
                case 'x': {
                    advance(L);
                    int v = 0, n = 0;
                    while (n < 2 && isxdigit((unsigned char)cur(L))) {
                        char h = cur(L);
                        v = v * 16 + (isdigit((unsigned char)h) ? h - '0' : (tolower(h) - 'a' + 10));
                        advance(L);
                        n++;
                    }
                    if (n == 0) {
                        diag_error(L->diag, L->sf, L->line, L->col, "E1003", "\\x 后需要十六进制数字");
                    }
                    sb_putc(&sb, (char)v);
                    break;
                }
                case 'u': {
                    /* \uXXXX 转为 UTF-8 */
                    advance(L);
                    int v = 0, n = 0;
                    while (n < 4 && isxdigit((unsigned char)cur(L))) {
                        char h = cur(L);
                        v = v * 16 + (isdigit((unsigned char)h) ? h - '0' : (tolower(h) - 'a' + 10));
                        advance(L);
                        n++;
                    }
                    if (n == 0) {
                        diag_error(L->diag, L->sf, L->line, L->col, "E1004", "\\u 后需要四位十六进制数字");
                    } else if (v < 0x80) {
                        sb_putc(&sb, (char)v);
                    } else if (v < 0x800) {
                        sb_putc(&sb, (char)(0xC0 | (v >> 6)));
                        sb_putc(&sb, (char)(0x80 | (v & 0x3F)));
                    } else {
                        sb_putc(&sb, (char)(0xE0 | (v >> 12)));
                        sb_putc(&sb, (char)(0x80 | ((v >> 6) & 0x3F)));
                        sb_putc(&sb, (char)(0x80 | (v & 0x3F)));
                    }
                    break;
                }
                default:
                    diag_error(L->diag, L->sf, L->line, L->col, "E1005", "未知转义字符 \\%c", e);
                    advance(L);
                    break;
            }
            continue;
        }
        sb_putc(&sb, c);
        advance(L);
    }
    if (!closed) {
        diag_error(L->diag, L->sf, line, col, "E1001", "字符串未闭合");
    }
    char *decoded = sb_take(&sb);
    int32_t dlen = 0;
    /* 重新计算长度（字符串可能包含 \0） */
    {
        size_t cap_len = strlen(decoded);
        dlen = (int32_t)cap_len;
    }
    char *copy = (char *)arena_alloc(L->a, (size_t)dlen + 1);
    memcpy(copy, decoded, (size_t)dlen + 1);
    free(decoded);
    Token *t = push_tok(L, TK_STRING, line, col);
    t->str = copy;
    t->str_len = dlen;
    t->text = copy;
    t->len = dlen;
}

/* 单引号字符字面量：'a' / '\n' / '\\' / '\''，产出 ASCII 码（TK_INT） */
static void lex_char(Lexer *L) {
    int32_t line = L->line, col = L->col;
    advance(L);
    int32_t code = 0;
    if (eof(L) || cur(L) == '\n') {
        diag_error(L->diag, L->sf, line, col, "E1008", "字符字面量未闭合");
        Token *t = push_tok(L, TK_INT, line, col);
        t->ival = 0;
        t->text = arena_strndup(L->a, "0", 1);
        t->len = 1;
        return;
    }
    if (cur(L) == '\\') {
        advance(L);
        char e = cur(L);
        switch (e) {
            case 'n': code = 10; advance(L); break;
            case 'r': code = 13; advance(L); break;
            case 't': code = 9; advance(L); break;
            case '0': code = 0; advance(L); break;
            case '\\': code = 92; advance(L); break;
            case '\'': code = 39; advance(L); break;
            case '"': code = 34; advance(L); break;
            default:
                code = (unsigned char)e;
                if (!eof(L)) advance(L);
                break;
        }
    } else {
        code = (unsigned char)cur(L);
        advance(L);
    }
    if (!eof(L) && cur(L) == '\'') {
        advance(L);
    } else {
        diag_error(L->diag, L->sf, line, col, "E1009", "字符字面量只能包含一个字符");
        while (!eof(L) && cur(L) != '\'' && cur(L) != '\n') advance(L);
        if (!eof(L) && cur(L) == '\'') advance(L);
    }
    char buf[16];
    int n = snprintf(buf, sizeof(buf), "%d", (int)code);
    Token *t = push_tok(L, TK_INT, line, col);
    t->ival = code;
    t->text = arena_strndup(L->a, buf, (size_t)n);
    t->len = n;
}

static void lex_number(Lexer *L) {
    int32_t line = L->line, col = L->col;
    const char *start = L->p;
    bool is_float = false;
    uint64_t iv = 0;
    bool overflow = false;

    if (cur(L) == '0' && (at(L, 1) == 'x' || at(L, 1) == 'X')) {
        advance_n(L, 2);
        int n = 0;
        while (isxdigit((unsigned char)cur(L)) || cur(L) == '_') {
            if (cur(L) == '_') {
                advance(L);
                continue;
            }
            char h = cur(L);
            int d = isdigit((unsigned char)h) ? h - '0' : (tolower(h) - 'a' + 10);
            if (iv > (0x7FFFFFFFFFFFFFFFull - (uint64_t)d) / 16) overflow = true;
            iv = iv * 16 + (uint64_t)d;
            advance(L);
            n++;
        }
        if (n == 0) diag_error(L->diag, L->sf, line, col, "E1006", "十六进制字面量缺少数字");
        Token *t = push_tok(L, TK_INT, line, col);
        if (overflow) {
            diag_error(L->diag, L->sf, line, col, "E1007", "整数字面量超出 int64 范围");
            iv = 0;
        }
        t->ival = (int64_t)iv;
        t->text = arena_strndup(L->a, start, (size_t)(L->p - start));
        t->len = (int32_t)(L->p - start);
        return;
    }
    if (cur(L) == '0' && (at(L, 1) == 'b' || at(L, 1) == 'B')) {
        advance_n(L, 2);
        int n = 0;
        while (cur(L) == '0' || cur(L) == '1' || cur(L) == '_') {
            if (cur(L) == '_') {
                advance(L);
                continue;
            }
            iv = iv * 2 + (uint64_t)(cur(L) - '0');
            advance(L);
            n++;
        }
        if (n == 0) diag_error(L->diag, L->sf, line, col, "E1006", "二进制字面量缺少数字");
        Token *t = push_tok(L, TK_INT, line, col);
        t->ival = (int64_t)iv;
        t->text = arena_strndup(L->a, start, (size_t)(L->p - start));
        t->len = (int32_t)(L->p - start);
        return;
    }

    while (isdigit((unsigned char)cur(L)) || cur(L) == '_') {
        if (cur(L) == '_') {
            advance(L);
            continue;
        }
        int d = cur(L) - '0';
        if (iv > (0x7FFFFFFFFFFFFFFFull - (uint64_t)d) / 10) overflow = true;
        iv = iv * 10 + (uint64_t)d;
        advance(L);
    }
    if (cur(L) == '.' && at(L, 1) != '.') {
        is_float = true;
        advance(L);
        while (isdigit((unsigned char)cur(L)) || cur(L) == '_') advance(L);
    }
    if (cur(L) == 'e' || cur(L) == 'E') {
        char n1 = at(L, 1);
        if (isdigit((unsigned char)n1) || ((n1 == '+' || n1 == '-') && isdigit((unsigned char)at(L, 2)))) {
            is_float = true;
            advance(L);
            if (cur(L) == '+' || cur(L) == '-') advance(L);
            while (isdigit((unsigned char)cur(L))) advance(L);
        }
    }

    Token *t;
    if (is_float) {
        char *tmp = arena_strndup(L->a, start, (size_t)(L->p - start));
        t = push_tok(L, TK_FLOAT, line, col);
        t->fval = strtod(tmp, NULL);
        t->text = tmp;
        t->len = (int32_t)(L->p - start);
    } else {
        t = push_tok(L, TK_INT, line, col);
        if (overflow) {
            diag_error(L->diag, L->sf, line, col, "E1007", "整数字面量超出 int64 范围");
            iv = 0;
        }
        t->ival = (int64_t)iv;
        t->text = arena_strndup(L->a, start, (size_t)(L->p - start));
        t->len = (int32_t)(L->p - start);
    }
}

static void lex_ident(Lexer *L) {
    int32_t line = L->line, col = L->col;
    const char *start = L->p;
    while (isalnum((unsigned char)cur(L)) || cur(L) == '_') advance(L);
    int32_t len = (int32_t)(L->p - start);
    TokKind k = keyword_lookup(start, len);
    Token *t = push_tok(L, k, line, col);
    t->text = arena_strndup(L->a, start, (size_t)len);
    t->len = len;
}

static void lex_punct(Lexer *L) {
    int32_t line = L->line, col = L->col;
    char c = cur(L);
    char n = at(L, 1);
    char n2 = at(L, 2);
    TokKind k = TK_EOF;
    int32_t len = 1;

    switch (c) {
        case '(': k = TK_LPAREN; break;
        case ')': k = TK_RPAREN; break;
        case '{': k = TK_LBRACE; break;
        case '}': k = TK_RBRACE; break;
        case '[': k = TK_LBRACKET; break;
        case ']': k = TK_RBRACKET; break;
        case ',': k = TK_COMMA; break;
        case ';': k = TK_SEMI; break;
        case '~': k = TK_TILDE; break;
        case '?':
            if (n == '?') { k = TK_QQ; len = 2; }
            else if (n == '.') { k = TK_QUESTION_DOT; len = 2; }
            else { k = TK_QUESTION; }
            break;
        case ':': k = TK_COLON; break;
        case '.':
            if (n == '.') {
                if (n2 == '=') { k = TK_DOTDOT_EQ; len = 3; }
                else { k = TK_DOTDOT; len = 2; }
            } else {
                k = TK_DOT;
            }
            break;
        case '+':
            if (n == '+') { k = TK_INC; len = 2; }
            else if (n == '=') { k = TK_PLUS_ASSIGN; len = 2; }
            else { k = TK_PLUS; }
            break;
        case '-':
            if (n == '-') { k = TK_DEC; len = 2; }
            else if (n == '=') { k = TK_MINUS_ASSIGN; len = 2; }
            else if (n == '>') { k = TK_ARROW; len = 2; }
            else { k = TK_MINUS; }
            break;
        case '*':
            if (n == '=') { k = TK_STAR_ASSIGN; len = 2; }
            else { k = TK_STAR; }
            break;
        case '/':
            if (n == '=') { k = TK_SLASH_ASSIGN; len = 2; }
            else { k = TK_SLASH; }
            break;
        case '%':
            if (n == '=') { k = TK_PERCENT_ASSIGN; len = 2; }
            else { k = TK_PERCENT; }
            break;
        case '=':
            if (n == '>') { k = TK_FAT_ARROW; len = 2; }
            else if (n == '=') { k = TK_EQ; len = 2; }
            else { k = TK_ASSIGN; }
            break;
        case '!':
            if (n == '=') { k = TK_NE; len = 2; }
            else { k = TK_NOT; }
            break;
        case '<':
            if (n == '<' && n2 == '=') { k = TK_SHL_ASSIGN; len = 3; }
            else if (n == '<') { k = TK_SHL; len = 2; }
            else if (n == '=') { k = TK_LE; len = 2; }
            else { k = TK_LT; }
            break;
        case '>':
            if (n == '>' && n2 == '=') { k = TK_SHR_ASSIGN; len = 3; }
            else if (n == '>') { k = TK_SHR; len = 2; }
            else if (n == '=') { k = TK_GE; len = 2; }
            else { k = TK_GT; }
            break;
        case '&':
            if (n == '&') { k = TK_ANDAND; len = 2; }
            else if (n == '=') { k = TK_AMP_ASSIGN; len = 2; }
            else { k = TK_AMP; }
            break;
        case '|':
            if (n == '|') { k = TK_OROR; len = 2; }
            else if (n == '=') { k = TK_PIPE_ASSIGN; len = 2; }
            else { k = TK_PIPE; }
            break;
        case '^':
            if (n == '=') { k = TK_CARET_ASSIGN; len = 2; }
            else { k = TK_CARET; }
            break;
        default:
            diag_error(L->diag, L->sf, line, col, "E1008", "非法字符 '%c' (0x%02X)", c,
                       (unsigned)(unsigned char)c);
            advance(L);
            return;
    }
    advance_n(L, len);
    Token *t = push_tok(L, k, line, col);
    t->text = token_kind_text(k);
    t->len = len;
}

LexResult *lex_source(Arena *a, SourceFile *sf, bool color) {
    Lexer L;
    memset(&L, 0, sizeof(L));
    L.a = a;
    L.sf = sf;
    L.diag = (Diag *)yi_xcalloc(1, sizeof(Diag));
    L.diag->color = color;
    L.p = sf->src;
    L.line = 1;
    L.col = 1;
    vec_init(&L.toks, sizeof(Token));

    for (;;) {
        skip_trivia(&L);
        if (eof(&L)) break;
        char c = cur(&L);
        if (isalpha((unsigned char)c) || c == '_') {
            lex_ident(&L);
        } else if (isdigit((unsigned char)c)) {
            lex_number(&L);
        } else if (c == '"') {
            lex_string(&L);
        } else if (c == '\'') {
            lex_char(&L);
        } else {
            lex_punct(&L);
        }
    }
    push_tok(&L, TK_EOF, L.line, L.col);

    LexResult *r = (LexResult *)arena_calloc(a, 1, sizeof(LexResult));
    r->count = L.toks.len;
    r->tokens = (Token *)arena_alloc(a, (size_t)L.toks.len * sizeof(Token));
    memcpy(r->tokens, L.toks.data, (size_t)L.toks.len * sizeof(Token));
    vec_free(&L.toks);
    memcpy(&r->diag, L.diag, sizeof(Diag));
    free(L.diag);
    return r;
}
