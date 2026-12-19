-- YI 初代（bootstrap）编译器构建脚本：gcc + xmake
-- 产物：
--   bootstrap/libyirt.a   stage-0 运行时静态库（由 runtime/yi_rt.c 现场编译）
--   bootstrap/by.exe      初代编译器（C 实现，stage-0），链接上面这个静态库
--   bootstrap/build/bin/unit_tests.exe
--
-- 用法：xmake -P bootstrap        （在仓库根目录执行）
--       xmake -P bootstrap -r
--
-- 说明：仓库不携带任何预编译二进制库；libyirt.a 由 runtime/yi_rt.c 编译得到，
--       每次构建都会自动重建（Git 忽略 *.a，因此不会进版本库）。
--       生成的程序（由 by.exe 编译）在链接时同样使用这个静态库，
--       见 src/driver.c 里按 by.exe 所在目录查找 libyirt.a 的逻辑。

set_project("yi-bootstrap")
set_version("0.2.0")
set_toolchains("gcc")
set_languages("c11")
set_warnings("all", "extra")
add_rules("mode.debug", "mode.release")
add_defines("_CRT_SECURE_NO_WARNINGS", "YI_VERSION=\"0.2.0\"")

-- stage-0 运行时静态库：libyirt.a（by.exe 自身与它生成的程序都要用）
target("yirt")
    set_kind("static")
    add_files("runtime/*.c")
    add_includedirs("runtime")
    set_targetdir("$(projectdir)")

-- 初代编译器（bootstrap compiler）：by
target("by")
    set_kind("binary")
    add_files("src/*.c")
    add_includedirs("src", "runtime")
    add_deps("yirt")
    add_linkdirs("$(projectdir)")
    add_links("yirt")
    set_targetdir("$(projectdir)")

-- 单元测试（同样链接 libyirt.a）
target("unit_tests")
    set_kind("binary")
    add_files("tests/unit/*.c")
    add_files("src/common.c", "src/lexer.c", "src/ast.c", "src/parser.c",
              "src/sema.c", "src/sema_decl.c", "src/sema_body.c",
              "src/yir.c", "src/gen.c", "src/x64.c")
    add_includedirs("src", "runtime")
    add_deps("yirt")
    add_linkdirs("$(projectdir)")
    add_links("yirt")
    set_targetdir("$(projectdir)/build/bin")
