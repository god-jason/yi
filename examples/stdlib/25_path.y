// 25 标准库 fs/path：路径拆分与拼接
function main(): void {
    var p = ""
    if path_sep() == "\\" {
        p = "C:\\work\\yi\\examples\\hello.y"
    } else {
        p = "/work/yi/examples/hello.y"
    }
    print("input " + p)
    print("sep [" + path_sep() + "]")
    print("base " + path_base(p))
    print("dir " + path_dir(p))
    print("ext [" + path_ext(p) + "]")
    print("extName [" + path_ext_name(p) + "]")
    print("stem " + path_stem(p))
    print("withExt " + path_with_ext(p, "md"))
    print("removeExt " + path_remove_ext(p))
    print("parent " + path_parent(p))
    print("isAbs(build/x) " + (string)path_is_abs("build/x"))
    print("isRooted " + (string)path_is_rooted(p))

    var parts = path_split(p)
    print("split dir " + parts[0])
    print("split base " + parts[1])

    print("join " + path_join("a", "b"))
    print("join trailing " + path_join("a/", "b"))
    print("joinAll " + path_join_all(["root", "sub", "file.y"]))
    print("lastSep " + (string)path_last_sep(p))
}
