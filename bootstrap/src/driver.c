/*
 * bs-yi —— YI 初代（bootstrap）编译器驱动
 *
 * 管线：源文件组装（平台后缀选择 + 多文件合并）→ 词法 → 语法 → 语义
 *       → YIR → 校验 → x64 汇编 → gcc 汇编/链接 → 可执行文件
 *
 * 目标矩阵：x86/x64/arm/arm64/riscv × windows/linux/darwin
 * 当前真正能产出机器码的后端只有 x86_64-windows-gnu；
 * 其余目标可完成前端与 YIR 阶段（--emit / --verify-only），代码生成阶段会明确报错。
 */
#include "common.h"
#include "gen.h"
#include "lexer.h"
#include "parser.h"
#include "sema.h"
#include "x64.h"
#include "yir.h"

#include <ctype.h>
#include <sys/stat.h>

#ifndef YI_VERSION
#define YI_VERSION "0.2.0"
#endif

#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

#define MAX_INPUTS 64

typedef struct Options {
    const char *inputs[MAX_INPUTS];
    int32_t ninputs;
    const char *output;
    const char *target;
    const char *emit;      /* token / ast / yir / asm / obj */
    const char *ldflags;
    int32_t opt_level;
    bool keep;
    bool verbose;
    bool test;
    bool no_color;
    bool verify_only;
    bool lib;              /* 不要求 main，产出目标文件 */
    bool list_targets;
} Options;

/* ------------------------------------------------------------ 目标矩阵 */

typedef struct TargetInfo {
    const char *triple;
    const char *arch;
    const char *os;
    bool backend;   /* 是否已有机器码后端 */
} TargetInfo;

static const TargetInfo kTargets[] = {
    {"x86_64-windows-gnu", "x64", "windows", true},
    {"i686-windows-gnu", "x86", "windows", false},
    {"aarch64-windows-gnu", "arm64", "windows", false},
    {"armv7-windows-gnu", "arm", "windows", false},
    {"riscv64-windows-gnu", "riscv", "windows", false},
    {"x86_64-linux-gnu", "x64", "linux", false},
    {"i686-linux-gnu", "x86", "linux", false},
    {"aarch64-linux-gnu", "arm64", "linux", false},
    {"armv7-linux-gnueabihf", "arm", "linux", false},
    {"riscv64-linux-gnu", "riscv", "linux", false},
    {"x86_64-darwin", "x64", "darwin", false},
    {"aarch64-darwin", "arm64", "darwin", false},
    {"armv7-darwin", "arm", "darwin", false},
    {"riscv64-darwin", "riscv", "darwin", false},
};

static const TargetInfo *find_target(const char *t) {
    if (!t) return &kTargets[0];
    for (size_t i = 0; i < sizeof(kTargets) / sizeof(kTargets[0]); i++) {
        if (strcmp(kTargets[i].triple, t) == 0) return &kTargets[i];
    }
    /* 简写：arch-os，例如 x64-windows、arm64-linux */
    static char buf[64];
    const char *dash = strchr(t, '-');
    if (dash) {
        size_t alen = (size_t)(dash - t);
        if (alen < sizeof(buf)) {
            const char *arch = NULL;
            if (alen == 3 && strncmp(t, "x64", 3) == 0) arch = "x64";
            else if (alen == 3 && strncmp(t, "x86", 3) == 0) arch = "x86";
            else if (alen == 3 && strncmp(t, "arm", 3) == 0) arch = "arm";
            else if (alen == 5 && strncmp(t, "arm64", 5) == 0) arch = "arm64";
            else if (alen == 5 && strncmp(t, "riscv", 5) == 0) arch = "riscv";
            if (arch) {
                const char *os = dash + 1;
                for (size_t i = 0; i < sizeof(kTargets) / sizeof(kTargets[0]); i++) {
                    if (strcmp(kTargets[i].arch, arch) == 0 && strcmp(kTargets[i].os, os) == 0)
                        return &kTargets[i];
                }
            }
        }
    }
    (void)buf;
    return NULL;
}

static void list_targets(void) {
    printf("可用目标（* 表示后端已实现）：\n");
    for (size_t i = 0; i < sizeof(kTargets) / sizeof(kTargets[0]); i++) {
        printf("  %s %-24s arch=%-6s os=%s\n", kTargets[i].backend ? "*" : " ",
               kTargets[i].triple, kTargets[i].arch, kTargets[i].os);
    }
}

static void usage(void) {
    printf("YI 初代编译器 bs-yi %s\n", YI_VERSION);
    printf("用法: bs-yi [选项] <源文件.y> [更多源文件.y ...]\n\n");
    printf("选项:\n");
    printf("  -o <文件>            指定输出文件（默认 <输入>.exe / .yo）\n");
    printf("  --target <三元组>    目标平台，默认 x86_64-windows-gnu\n");
    printf("  --list-targets       列出全部目标\n");
    printf("  --emit=<阶段>        输出中间结果：token/ast/yir/asm/obj\n");
    printf("  --lib                以库方式编译：不要求 main，产出目标文件\n");
    printf("  --test               编译测试文件（启用 <base>_test.y）\n");
    printf("  --opt-level=<0-2>    优化级别（保留）\n");
    printf("  --verify-only        仅执行到 YIR 校验\n");
    printf("  --keep               保留生成的 .s / .o 中间文件\n");
    printf("  --ldflags \"...\"      附加链接参数\n");
    printf("  --no-color           关闭彩色诊断\n");
    printf("  -v, --verbose        显示执行的命令与参与编译的文件\n");
    printf("  --version            显示版本\n");
    printf("  -h, --help           显示帮助\n\n");
    printf("平台后缀（Go 风格）：同一入口自动收集同目录同名文件\n");
    printf("  <base>_windows.y / <base>_linux.y / <base>_darwin.y / <base>_unix.y\n");
    printf("  <base>_test.y（仅 --test 时参与）\n");
}

static bool is_color_enabled(const Options *o) {
    if (o->no_color) return false;
    if (getenv("NO_COLOR")) return false;
    return true;
}

static char *replace_ext(const char *path, const char *ext) {
    const char *dot = strrchr(path, '.');
    const char *slash = strrchr(path, '\\');
    const char *slash2 = strrchr(path, '/');
    if (slash2 > slash) slash = slash2;
    size_t n = (dot && dot > slash) ? (size_t)(dot - path) : strlen(path);
    char *out = (char *)yi_xmalloc(n + strlen(ext) + 2);
    memcpy(out, path, n);
    out[n] = '\0';
    strcat(out, ext);
    return out;
}

/* 去掉扩展名，返回 malloc 字符串 */
static char *strip_ext(const char *path) {
    const char *dot = strrchr(path, '.');
    const char *slash = strrchr(path, '\\');
    const char *slash2 = strrchr(path, '/');
    if (slash2 > slash) slash = slash2;
    size_t n = (dot && dot > slash) ? (size_t)(dot - path) : strlen(path);
    char *out = (char *)yi_xmalloc(n + 1);
    memcpy(out, path, n);
    out[n] = '\0';
    return out;
}

/* 判断路径是否带平台后缀，并检查是否与目标 OS 匹配 */
static bool file_matches_target(const char *path, const char *os, bool test_mode, bool *has_suffix) {
    char *base = strip_ext(path);
    size_t n = strlen(base);
    bool ok = true;
    *has_suffix = false;
    static const struct {
        const char *suffix;
        const char *os;   /* NULL 表示通配（unix） */
    } kSfx[] = {
        {"_windows", "windows"}, {"_linux", "linux"}, {"_darwin", "darwin"},
        {"_unix", "unix"},       {"_noos", "noos"},   {"_test", "test"},
    };
    for (size_t i = 0; i < sizeof(kSfx) / sizeof(kSfx[0]); i++) {
        size_t sl = strlen(kSfx[i].suffix);
        if (n <= sl) continue;
        const char *tail = base + n - sl;
        if (strcmp(tail, kSfx[i].suffix) != 0) continue;
        /* 形如 xxx_windows 才视为后缀，要求前面还有内容 */
        *has_suffix = true;
        if (strcmp(kSfx[i].suffix, "_test") == 0) {
            ok = test_mode;
        } else if (strcmp(kSfx[i].suffix, "_unix") == 0) {
            ok = (strcmp(os, "linux") == 0 || strcmp(os, "darwin") == 0);
        } else if (strcmp(kSfx[i].suffix, "_noos") == 0) {
            ok = (strcmp(os, "noos") == 0);
        } else {
            ok = (strcmp(os, kSfx[i].os) == 0);
        }
        break;
    }
    free(base);
    return ok;
}

static bool unit_has(Options *o, const char *path) {
    for (int32_t i = 0; i < o->ninputs; i++) {
        if (strcmp(o->inputs[i], path) == 0) return true;
    }
    return false;
}

/* 加入输入文件；返回最终路径（arena 外，调用方不要释放），失败返回 NULL */
static const char *add_input(Options *o, const char *path) {
    if (o->ninputs >= MAX_INPUTS) return NULL;
    char *full = NULL;
    if (yi_path_exists(path)) {
        full = yi_xstrdup(path);
    } else {
        char *alt = (char *)yi_xmalloc(strlen(path) + 3);
        strcpy(alt, path);
        strcat(alt, ".y");
        if (yi_path_exists(alt)) full = alt;
        else free(alt);
    }
    if (!full) {
        fprintf(stderr, "bs-yi: 无法打开源文件 '%s'\n", path);
        o->ninputs = -1;   /* 标记输入错误 */
        return NULL;
    }
    if (unit_has(o, full)) {
        free(full);
        return NULL;
    }
    o->inputs[o->ninputs++] = full;
    return full;
}

/* 按 Go 风格收集某个源文件的平台同伴文件：
 *   xxx_windows.y / xxx_linux.y / xxx_darwin.y / xxx_unix.y / xxx_test.y
 * 除入口文件外，显式列出的每个输入也会收集自己的同伴，
 * 因此 modules/fs/path.y 会自动带上 path_windows.y。 */
static void gather_companions(Options *o, const char *entry, const TargetInfo *ti) {
    char *base = strip_ext(entry);
    static const struct {
        const char *suffix;
        const char *os;
    } kSfx[] = {
        {"_windows", "windows"}, {"_linux", "linux"}, {"_darwin", "darwin"},
        {"_unix", "unix"}, {"_test", "test"},
    };
    for (size_t i = 0; i < sizeof(kSfx) / sizeof(kSfx[0]); i++) {
        bool want = false;
        if (strcmp(kSfx[i].suffix, "_test") == 0) want = o->test;
        else if (strcmp(kSfx[i].suffix, "_unix") == 0)
            want = (strcmp(ti->os, "linux") == 0 || strcmp(ti->os, "darwin") == 0);
        else want = (strcmp(ti->os, kSfx[i].os) == 0);
        if (!want) continue;
        char *cand = (char *)yi_xmalloc(strlen(base) + strlen(kSfx[i].suffix) + 4);
        sprintf(cand, "%s%s.y", base, kSfx[i].suffix);
        if (yi_path_exists(cand) && !unit_has(o, cand)) {
            if (o->ninputs < MAX_INPUTS) o->inputs[o->ninputs++] = cand;
            else free(cand);
        } else {
            free(cand);
        }
    }
    free(base);
}

static const char *base_name(const char *path) {
    const char *slash = strrchr(path, '\\');
    const char *slash2 = strrchr(path, '/');
    if (slash2 > slash) slash = slash2;
    return slash ? slash + 1 : path;
}

static int run_cmd(const char *cmd, bool verbose) {
    if (verbose) printf("[cmd] %s\n", cmd);
    int rc = system(cmd);
    return rc;
}

static char *quote_arg(const char *s) {
    size_t n = strlen(s);
    char *out = (char *)yi_xmalloc(n * 2 + 8);
    size_t k = 0;
    out[k++] = '"';
    for (size_t i = 0; i < n; i++) {
        if (s[i] == '"') out[k++] = '\\';
        out[k++] = s[i];
    }
    out[k++] = '"';
    out[k] = '\0';
    return out;
}

static void dump_tokens(LexResult *lex) {
    for (int32_t i = 0; i < lex->count; i++) {
        Token *t = &lex->tokens[i];
        printf("%4d:%-3d %-12s", t->line, t->col, token_kind_name(t->kind));
        if (t->kind == TK_IDENT || t->kind == TK_STRING) {
            printf(" %s", t->text ? t->text : "");
        } else if (t->kind == TK_INT) {
            printf(" %lld", (long long)t->ival);
        } else if (t->kind == TK_FLOAT) {
            printf(" %g", t->fval);
        }
        if (t->nl_before) printf("   (nl)");
        printf("\n");
    }
}

int main(int argc, char **argv) {
    Options o;
    memset(&o, 0, sizeof(o));
    o.target = "x86_64-windows-gnu";

    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (strcmp(a, "-h") == 0 || strcmp(a, "--help") == 0) {
            usage();
            return 0;
        } else if (strcmp(a, "--version") == 0) {
            printf("bs-yi %s (YI Language bootstrap %s)\n", YI_VERSION, o.target);
            return 0;
        } else if (strcmp(a, "--list-targets") == 0) {
            o.list_targets = true;
        } else if (strcmp(a, "-o") == 0 && i + 1 < argc) {
            o.output = argv[++i];
        } else if (strncmp(a, "--target=", 9) == 0) {
            o.target = a + 9;
        } else if (strcmp(a, "--target") == 0 && i + 1 < argc) {
            o.target = argv[++i];
        } else if (strncmp(a, "--emit=", 7) == 0) {
            o.emit = a + 7;
        } else if (strncmp(a, "--opt-level=", 12) == 0) {
            o.opt_level = atoi(a + 12);
        } else if (strcmp(a, "--verify-only") == 0) {
            o.verify_only = true;
        } else if (strcmp(a, "--keep") == 0) {
            o.keep = true;
        } else if (strcmp(a, "--test") == 0) {
            o.test = true;
        } else if (strcmp(a, "--lib") == 0) {
            o.lib = true;
        } else if (strcmp(a, "--no-color") == 0) {
            o.no_color = true;
        } else if (strcmp(a, "--ldflags") == 0 && i + 1 < argc) {
            o.ldflags = argv[++i];
        } else if (strcmp(a, "-v") == 0 || strcmp(a, "--verbose") == 0) {
            o.verbose = true;
        } else if (a[0] == '-') {
            fprintf(stderr, "bs-yi: 未知选项 '%s'\n", a);
            return 2;
        } else {
            if (o.ninputs < MAX_INPUTS) o.inputs[o.ninputs++] = a;
            else if (o.verbose) fprintf(stderr, "bs-yi: 忽略多余输入 '%s'\n", a);
        }
    }

    if (o.list_targets) {
        list_targets();
        if (o.ninputs == 0) return 0;
    }
    if (o.ninputs <= 0) {
        usage();
        return 2;
    }

    const TargetInfo *ti = find_target(o.target);
    if (!ti) {
        fprintf(stderr, "bs-yi: 未知目标 '%s'，用 --list-targets 查看支持列表\n", o.target);
        return 2;
    }

    bool color = is_color_enabled(&o);
    int64_t t_start = yi_now_ms();

    /* ---- 源文件组装：显式输入 + 入口的平台同伴 ---- */
    const char *raw[MAX_INPUTS];
    int32_t nraw = o.ninputs;
    for (int32_t i = 0; i < nraw; i++) raw[i] = o.inputs[i];

    Options unit;
    memset(&unit, 0, sizeof(unit));
    unit.test = o.test;
    bool entry_has_suffix = false;
    if (!file_matches_target(raw[0], ti->os, o.test, &entry_has_suffix)) {
        fprintf(stderr, "bs-yi: 入口文件 '%s' 的平台后缀与目标 %s 不匹配\n", raw[0], ti->triple);
        return 1;
    }
    add_input(&unit, raw[0]);
    gather_companions(&unit, raw[0], ti);
    for (int32_t i = 1; i < nraw; i++) {
        bool has_suffix = false;
        if (!file_matches_target(raw[i], ti->os, o.test, &has_suffix)) {
            if (o.verbose) printf("[skip] %s（平台后缀不匹配 %s）\n", raw[i], ti->os);
            continue;
        }
        const char *added = add_input(&unit, raw[i]);
        if (added) gather_companions(&unit, added, ti);
    }
    if (unit.ninputs < 0) return 2;

    const char *entry = unit.inputs[0];
    if (o.verbose) {
        printf("bs-yi: 目标 %s，编译单元含 %d 个文件\n", ti->triple, unit.ninputs);
        for (int32_t i = 0; i < unit.ninputs; i++) printf("  [unit] %s\n", unit.inputs[i]);
    }

    Arena *a = arena_new();
    SourceFile *sf = source_load_multi(a, unit.inputs, unit.ninputs);
    if (!sf) {
        fprintf(stderr, "bs-yi: 无法打开源文件 '%s'\n", entry);
        return 2;
    }

    /* 词法 */
    LexResult *lex = lex_source(a, sf, color);
    if (lex->diag.errors) return 1;
    if (o.emit && strcmp(o.emit, "token") == 0) {
        dump_tokens(lex);
        return 0;
    }

    /* 语法 */
    ParseResult *pr = parse_source(a, sf, lex, color);
    if (pr->diag.errors) return 1;
    if (o.emit && strcmp(o.emit, "ast") == 0) {
        ast_dump(sf, pr->program);
        return 0;
    }

    /* 语义 */
    Sema *S = sema_new(a, sf, color);
    if (!sema_run(S, pr->program)) {
        fprintf(stderr, "bs-yi: %d 个错误，编译中止\n", S->diag->errors);
        return 1;
    }

    /* 代码生成 */
    YirModule *m = gen_module(a, S, pr->program, o.test);
    if (!yir_verify(m, S->diag)) {
        fprintf(stderr, "bs-yi: YIR 校验失败\n");
        return 1;
    }
    if (o.emit && strcmp(o.emit, "yir") == 0) {
        yir_print(stdout, m, NULL, 0);
        return 0;
    }
    if (o.verify_only) {
        printf("YIR 校验通过：%d 个函数，%d 个全局变量（目标 %s）\n", m->funcs.len, m->globals.len,
               ti->triple);
        return 0;
    }

    /* 查找 main 入口 */
    const char *main_sym = NULL;
    {
        ClassInfo *saved = S->cur_class;
        S->cur_class = NULL;
        for (int32_t i = 0; i < S->funcs.len; i++) {
            Node *fn = *(Node **)vec_at(&S->funcs, i);
            if (fn->c && fn->name && strcmp(fn->name, "main") == 0) {
                main_sym = sema_func_symbol(S, fn);
                break;
            }
        }
        S->cur_class = saved;
    }
    if (!main_sym && !o.test && !o.lib) {
        fprintf(stderr, "bs-yi: 未找到入口函数 'main'（库编译请加 --lib）\n");
        return 1;
    }
    /* --test 且存在 test 块：由测试运行器接管入口 */
    if (o.test && S->tests.len > 0) main_sym = NULL;

    if (!ti->backend) {
        fprintf(stderr,
                "bs-yi: 目标 '%s' 的代码生成后端尚未实现。\n"
                "        当前可用后端：x86_64-windows-gnu。\n"
                "        前端阶段（--emit=token|ast|yir、--verify-only）对该目标可用。\n",
                ti->triple);
        return 3;
    }

    /* 汇编输出 */
    StrBuf asmbuf;
    sb_init(&asmbuf);
    if (!x64_emit(m, main_sym, &asmbuf, S->diag)) {
        fprintf(stderr, "bs-yi: 代码生成失败\n");
        return 1;
    }

    const char *outbase = o.output ? o.output : entry;
    char *asm_path = replace_ext(outbase, ".s");
    char *obj_path = replace_ext(outbase, ".o");
    char *exe_path = NULL;
    if (o.output) {
        exe_path = yi_xstrdup(o.output);
    } else if (strcmp(ti->os, "windows") == 0) {
        exe_path = replace_ext(entry, ".exe");
    } else {
        char *b = strip_ext(entry);
        exe_path = b;
    }

    FILE *f = fopen(asm_path, "wb");
    if (!f) {
        fprintf(stderr, "bs-yi: 无法写入 '%s'\n", asm_path);
        return 1;
    }
    fwrite(asmbuf.data, 1, (size_t)asmbuf.len, f);
    fclose(f);
    if (o.emit && strcmp(o.emit, "asm") == 0) {
        printf("%s\n", asm_path);
        return 0;
    }

    /* 汇编 */
    char cmd[4096];
    char *q_asm = quote_arg(asm_path);
    char *q_obj = quote_arg(obj_path);
    snprintf(cmd, sizeof(cmd), "gcc -c -o %s %s", q_obj, q_asm);
    if (run_cmd(cmd, o.verbose) != 0) {
        fprintf(stderr, "bs-yi: 汇编失败\n");
        return 1;
    }

    if (o.lib) {
        char *yo = o.output ? yi_xstrdup(o.output) : replace_ext(entry, ".yo");
        remove(yo);
        rename(obj_path, yo);
        printf("%s\n", yo);
        if (!o.keep) remove(asm_path);
        free(yo);
        return 0;
    }

    if (o.emit && strcmp(o.emit, "obj") == 0) {
        char *yo = replace_ext(obj_path, ".yo");
        remove(yo);
        rename(obj_path, yo);
        printf("%s\n", yo);
        return 0;
    }

    /* 链接：编译器前端是递归下降 + 大栈帧，给足栈空间（默认 2MiB 会溢出） */
    char *exedir = yi_exe_dir();
    char *rtlib = yi_path_join(exedir, "libyirt.a");
    char *q_exe = quote_arg(exe_path);
    char *q_rt = quote_arg(rtlib);
    if (o.ldflags) {
        snprintf(cmd, sizeof(cmd), "gcc -Wl,--stack,67108864 -o %s %s %s %s", q_exe, q_obj, q_rt, o.ldflags);
    } else {
        snprintf(cmd, sizeof(cmd), "gcc -Wl,--stack,67108864 -o %s %s %s", q_exe, q_obj, q_rt);
    }
    if (run_cmd(cmd, o.verbose) != 0) {
        fprintf(stderr, "bs-yi: 链接失败\n");
        return 1;
    }

    if (!o.keep) {
        remove(asm_path);
        remove(obj_path);
    }
    int64_t elapsed = yi_now_ms() - t_start;
    if (o.verbose) printf("bs-yi: 输出 %s（%lld ms）\n", exe_path, (long long)elapsed);
    (void)base_name;
    free(asm_path);
    free(obj_path);
    free(exe_path);
    free(q_asm);
    free(q_obj);
    free(q_exe);
    free(q_rt);
    free(rtlib);
    free(exedir);
    return 0;
}
