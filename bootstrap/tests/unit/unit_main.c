/*
 * YI 编译器单元测试
 * 覆盖：arena / 容器 / 词法 / 语法 / 语义 / YIR 校验
 */
#include <stdio.h>
#include <string.h>

#include "ast.h"
#include "common.h"
#include "gen.h"
#include "lexer.h"
#include "parser.h"
#include "sema.h"
#include "x64.h"
#include "yir.h"

static int32_t g_pass;
static int32_t g_fail;

#define CHECK(cond, msg)                                             \
    do {                                                             \
        if (cond) {                                                  \
            g_pass++;                                                \
        } else {                                                     \
            g_fail++;                                                \
            printf("FAIL: %s (%s:%d)\n", msg, __FILE__, __LINE__);   \
        }                                                            \
    } while (0)

/* ------------------------------------------------------------ arena */

static void test_arena(void) {
    Arena *a = arena_new();
    char *s = arena_strdup(a, "hello");
    CHECK(strcmp(s, "hello") == 0, "arena_strdup");
    int32_t *arr = (int32_t *)arena_alloc(a, sizeof(int32_t) * 100);
    arr[0] = 42;
    arr[99] = 7;
    CHECK(arr[0] == 42 && arr[99] == 7, "arena_alloc 大块");
    char *f = arena_printf(a, "x=%d y=%s", 3, "z");
    CHECK(strcmp(f, "x=3 y=z") == 0, "arena_printf");
    CHECK(arena_bytes(a) > 0, "arena_bytes");
    arena_free(a);
}

static void test_vec_map(void) {
    Vec v;
    vec_init(&v, sizeof(int32_t));
    for (int32_t i = 0; i < 100; i++) *(int32_t *)vec_push(&v) = i;
    CHECK(v.len == 100, "vec len");
    CHECK(*(int32_t *)vec_at(&v, 50) == 50, "vec at");
    vec_free(&v);

    Map m;
    map_init(&m);
    map_set(&m, "alpha", (void *)1);
    map_set(&m, "beta", (void *)2);
    CHECK(map_get(&m, "alpha") == (void *)1, "map get");
    CHECK(map_get(&m, "beta") == (void *)2, "map get 2");
    CHECK(map_get(&m, "gamma") == NULL, "map missing");
    CHECK(map_has(&m, "beta"), "map has");
    map_free(&m);
}

/* ------------------------------------------------------------ 词法 */

static LexResult *lex_str(Arena *a, const char *src) {
    SourceFile *sf = source_from_mem(a, "<test>", src);
    return lex_source(a, sf, false);
}

static void test_lexer(void) {
    Arena *a = arena_new();
    LexResult *r = lex_str(a, "var x: int32 = 42\nlet y = 3.5\n");
    CHECK(r->diag.errors == 0, "词法无错误");
    CHECK(r->tokens[0].kind == TK_VAR, "关键字 var");
    CHECK(r->tokens[1].kind == TK_IDENT && strcmp(r->tokens[1].text, "x") == 0, "标识符");
    CHECK(r->tokens[2].kind == TK_COLON, "冒号");
    CHECK(r->tokens[4].kind == TK_ASSIGN, "赋值");
    CHECK(r->tokens[5].kind == TK_INT && r->tokens[5].ival == 42, "整数字面量");
    CHECK(r->tokens[6].nl_before, "换行标记");
    CHECK(r->tokens[9].kind == TK_FLOAT, "浮点字面量");

    LexResult *r2 = lex_str(a, "\"hi\\n\" + 'a' // 注释\n/* 块注释 */ 0x1F 0b101 1_000");
    CHECK(r2->diag.errors == 0, "词法：字符串与注释");
    CHECK(r2->tokens[0].kind == TK_STRING && r2->tokens[0].str_len == 3, "转义解码");
    CHECK(r2->tokens[3].kind == TK_INT && r2->tokens[3].ival == 0x1F, "十六进制");
    CHECK(r2->tokens[4].kind == TK_INT && r2->tokens[4].ival == 5, "二进制");
    CHECK(r2->tokens[5].kind == TK_INT && r2->tokens[5].ival == 1000, "下划线分隔");

    LexResult *bad = lex_str(a, "\"未闭合\n");
    CHECK(bad->diag.errors > 0, "未闭合字符串报错");

    LexResult *ops = lex_str(a, "a .. b ..= c ?? d ?. e -> f <<= g");
    CHECK(ops->tokens[1].kind == TK_DOTDOT, ".. 运算符");
    CHECK(ops->tokens[3].kind == TK_DOTDOT_EQ, "..= 运算符");
    CHECK(ops->tokens[5].kind == TK_QQ, "?? 运算符");
    CHECK(ops->tokens[7].kind == TK_QUESTION_DOT, "?. 运算符");
    CHECK(ops->tokens[9].kind == TK_ARROW, "-> 运算符");
    CHECK(ops->tokens[11].kind == TK_SHL_ASSIGN, "<<= 运算符");
    arena_free(a);
}

/* ------------------------------------------------------------ 语法/语义 */

static const char *kProgram =
    "struct Point {\n"
    "    x: int32 = 0\n"
    "    y: int32 = 0\n"
    "}\n"
    "enum Color: uint8 {\n"
    "    RED = 1\n"
    "    GREEN\n"
    "}\n"
    "function add(a: int, b: int): int {\n"
    "    return a + b\n"
    "}\n"
    "function main(): void {\n"
    "    var p: Point\n"
    "    p.x = 10\n"
    "    var total = add(1, 2)\n"
    "    var c = Color.GREEN\n"
    "    if total > 2 {\n"
    "        print(\"big\", total, c)\n"
    "    } else {\n"
    "        print(\"small\")\n"
    "    }\n"
    "    for i in 0..3 {\n"
    "        total += i\n"
    "    }\n"
    "    while total > 0 {\n"
    "        total -= 1\n"
    "    }\n"
    "}\n";

static void test_pipeline(void) {
    Arena *a = arena_new();
    SourceFile *sf = source_from_mem(a, "test.y", kProgram);
    LexResult *lr = lex_source(a, sf, false);
    CHECK(lr->diag.errors == 0, "管线：词法通过");
    ParseResult *pr = parse_source(a, sf, lr, false);
    CHECK(pr->diag.errors == 0, "管线：语法通过");
    Sema *S = sema_new(a, sf, false);
    bool ok = sema_run(S, pr->program);
    CHECK(ok, "管线：语义通过");
    if (ok) {
        YirModule *m = gen_module(a, S, pr->program, false);
        CHECK(m->funcs.len >= 2, "YIR 函数数量");
        CHECK(yir_verify(m, S->diag), "YIR 校验通过");
        StrBuf sb;
        sb_init(&sb);
        CHECK(x64_emit(m, NULL, &sb, S->diag), "x64 汇编生成");
        CHECK(strstr(sb.data, "main") != NULL || sb.len > 100, "汇编包含内容");
        sb_free(&sb);
    }
    arena_free(a);
}

/* ------------------------------------------------------------ 错误诊断 */

static void expect_sema_error(const char *src, const char *msg) {
    Arena *a = arena_new();
    SourceFile *sf = source_from_mem(a, "bad.y", src);
    LexResult *lr = lex_source(a, sf, false);
    ParseResult *pr = parse_source(a, sf, lr, false);
    Sema *S = sema_new(a, sf, false);
    bool ok = sema_run(S, pr->program);
    CHECK(!ok, msg);
    arena_free(a);
}

static void test_sema_errors(void) {
    expect_sema_error("function main(): void {\n var x: int32 = \"str\"\n}\n", "类型不匹配报错");
    expect_sema_error("function main(): void {\n unknown_call()\n}\n", "未定义函数报错");
    expect_sema_error("struct Bad {\n s: string\n}\nfunction main(): void {}\n",
                      "Struct 字段类型约束");
    expect_sema_error("class A { }\nclass B extends A { override f(): void {} }\n"
                      "function main(): void {}\n",
                      "override 父类不存在报错");
    expect_sema_error("function main(): void {\n var a: int32 = 1\n a = true\n}\n",
                      "赋值类型不匹配报错");
}

static void test_parse_error(void) {
    Arena *a = arena_new();
    SourceFile *sf = source_from_mem(a, "bad.y", "function main( { }");
    LexResult *lr = lex_source(a, sf, false);
    ParseResult *pr = parse_source(a, sf, lr, false);
    CHECK(pr->diag.errors > 0, "语法错误被报告");
    arena_free(a);
}

int main(void) {
    test_arena();
    test_vec_map();
    test_lexer();
    test_pipeline();
    test_sema_errors();
    test_parse_error();
    printf("单元测试：通过 %d，失败 %d\n", g_pass, g_fail);
    return g_fail == 0 ? 0 : 1;
}
