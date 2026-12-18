-- YI 初代（bootstrap）编译器构建脚本：gcc + xmake
-- 产物：
--   bootstrap/bs-yi.exe   初代编译器（C 实现）
--   bootstrap/libyirt.a   C 运行时静态库，与生成的目标文件一起链接
--   bootstrap/build/bin/unit_tests.exe
--
-- 用法：xmake -P bootstrap        （在仓库根目录执行）
--       xmake -P bootstrap -r

set_project("yi-bootstrap")
set_version("0.2.0")
set_languages("c11")
set_warnings("all", "extra")
add_rules("mode.debug", "mode.release")
add_defines("_CRT_SECURE_NO_WARNINGS", "YI_VERSION=\"0.2.0\"")

-- 运行时库：yirt，作为静态库与生成的目标文件一起链接
target("yirt")
    set_kind("static")
    add_files("runtime/*.c", "runtime/*.S")
    add_includedirs("runtime", {public = true})
    add_cflags("-O2")
    set_toolset("ar", "ar")
    set_targetdir("$(projectdir)")

-- 初代编译器（bootstrap compiler）：bs-yi
target("bs-yi")
    set_kind("binary")
    add_files("src/*.c")
    add_includedirs("src", "runtime")
    add_deps("yirt")
    set_targetdir("$(projectdir)")

-- 单元测试
target("unit_tests")
    set_kind("binary")
    add_files("tests/unit/*.c")
    add_files("src/common.c", "src/lexer.c", "src/ast.c", "src/parser.c",
              "src/sema.c", "src/sema_decl.c", "src/sema_body.c",
              "src/yir.c", "src/gen.c", "src/x64.c")
    add_includedirs("src", "runtime")
    add_deps("yirt")
    set_targetdir("$(projectdir)/build/bin")
