/*
 * YI 词法分析：Token 定义与 Lexer 接口
 */
#ifndef YI_LEXER_H
#define YI_LEXER_H

#include "common.h"

typedef enum TokKind {
    TK_EOF = 0,
    TK_IDENT,
    TK_INT,
    TK_FLOAT,
    TK_STRING,

    /* ---- 关键字 ---- */
    TK_VAR,
    TK_LET,
    TK_CONST,
    TK_FUNCTION,
    TK_RETURN,
    TK_ALIAS,
    TK_EXTERN,
    TK_IF,
    TK_ELSE,
    TK_SWITCH,
    TK_CASE,
    TK_DEFAULT,
    TK_FOR,
    TK_WHILE,
    TK_BREAK,
    TK_CONTINUE,
    TK_IN,
    TK_CLASS,
    TK_EXTENDS,
    TK_INTERFACE,
    TK_THIS,
    TK_SUPER,
    TK_NEW,
    TK_PUBLIC,
    TK_PRIVATE,
    TK_PROTECTED,
    TK_STATIC,
    TK_OVERRIDE,
    TK_WEAK,
    TK_STRUCT,
    TK_ENUM,
    TK_ASYNC,
    TK_AWAIT,
    TK_RUN,
    TK_TRY,
    TK_CATCH,
    TK_FINALLY,
    TK_THROW,
    TK_DEFER,
    TK_USING,
    TK_IMPORT,
    TK_EXPORT,
    TK_IS,
    TK_AS,
    TK_UNSAFE,
    TK_TEST,
    TK_TRUE,
    TK_FALSE,
    TK_NIL,
    TK_VOID,

    /* ---- 标点与运算符 ---- */
    TK_LPAREN,
    TK_RPAREN,
    TK_LBRACE,
    TK_RBRACE,
    TK_LBRACKET,
    TK_RBRACKET,
    TK_COMMA,
    TK_COLON,
    TK_SEMI,
    TK_DOT,
    TK_ARROW,
    TK_FAT_ARROW,
    TK_QUESTION,
    TK_QUESTION_DOT,
    TK_QUESTION_LBRACKET,
    TK_QQ,
    TK_PLUS,
    TK_MINUS,
    TK_STAR,
    TK_SLASH,
    TK_PERCENT,
    TK_INC,
    TK_DEC,
    TK_ASSIGN,
    TK_EQ,
    TK_NE,
    TK_LT,
    TK_GT,
    TK_LE,
    TK_GE,
    TK_ANDAND,
    TK_OROR,
    TK_NOT,
    TK_AMP,
    TK_PIPE,
    TK_CARET,
    TK_TILDE,
    TK_SHL,
    TK_SHR,
    TK_PLUS_ASSIGN,
    TK_MINUS_ASSIGN,
    TK_STAR_ASSIGN,
    TK_SLASH_ASSIGN,
    TK_PERCENT_ASSIGN,
    TK_AMP_ASSIGN,
    TK_PIPE_ASSIGN,
    TK_CARET_ASSIGN,
    TK_SHL_ASSIGN,
    TK_SHR_ASSIGN,
    TK_DOTDOT,
    TK_DOTDOT_EQ,

    TK_COUNT
} TokKind;

typedef struct Token {
    TokKind kind;
    int32_t line;
    int32_t col;
    const char *text;   /* 标识符/运算符原文（arena） */
    int32_t len;
    int64_t ival;       /* 整数字面量 */
    double fval;        /* 浮点字面量 */
    const char *str;    /* 字符串字面量解码值（arena） */
    int32_t str_len;    /* 字符串字节长度 */
    bool nl_before;     /* 该 Token 前有换行（用于自动分号） */
    bool space_before;
} Token;

typedef struct LexResult {
    Token *tokens;
    int32_t count;
    Diag diag;
} LexResult;

/* 词法分析入口：成功返回 Token 数组（arena 持有），失败时 diag.errors > 0 */
LexResult *lex_source(Arena *a, SourceFile *sf, bool color);
const char *token_kind_name(TokKind k);
const char *token_kind_text(TokKind k);   /* 运算符原文，非运算符返回 NULL */

#endif /* YI_LEXER_H */
