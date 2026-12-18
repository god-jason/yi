/*
 * YI 语法分析：递归下降 + Pratt 表达式解析
 * 语法参照《YI 语言设计文档 v1.0》第 4~19 章
 */
#ifndef YI_PARSER_H
#define YI_PARSER_H

#include "ast.h"
#include "lexer.h"

typedef struct ParseResult {
    Node *program;
    Diag diag;
} ParseResult;

ParseResult *parse_source(Arena *a, SourceFile *sf, LexResult *lex, bool color);

#endif /* YI_PARSER_H */
