// 25 标准库 fs/path：路径拆分与拼接


import "fs"

function main(): void {
    var p = ""
    if fs.path_sep() == "\\" {
        p = "C:\\work\\yi\\examples\\hello.y"
    } else {
        p = "/work/yi/examples/hello.y"
    }
    print("input " + p)
    print("sep [" + fs.path_sep() + "]")
    print("base " + fs.path_base(p))
    print("dir " + fs.path_dir(p))
    print("ext [" + fs.path_ext(p) + "]")
    print("extName [" + fs.path_ext_name(p) + "]")
    print("stem " + fs.path_stem(p))
    print("withExt " + fs.path_with_ext(p, "md"))
    print("removeExt " + fs.path_remove_ext(p))
    print("parent " + fs.path_parent(p))
    print("isAbs(build/x) " + (string)fs.path_is_abs("build/x"))
    print("isRooted " + (string)fs.path_is_rooted(p))

    var parts = fs.path_split(p)
    print("split dir " + parts[0])
    print("split base " + parts[1])

    print("join " + fs.path_join("a", "b"))
    print("join trailing " + fs.path_join("a/", "b"))
    print("joinAll " + fs.path_join_all(["root", "sub", "file.y"]))
    print("lastSep " + (string)fs.path_last_sep(p))
}
