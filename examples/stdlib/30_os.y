// 30 标准库 os：平台信息、环境变量、目录与参数

import "os"
import "fs"

function main(): void {
    print("pid > 0 " + (string)(os.pid() > 0))
    print("cwd > 0 " + (string)(os.cwd().length > 0))
    print("argc >= 1 " + (string)(os.argc() >= 1))
    print("arg0 > 0 " + (string)(os.argv(0).length > 0))

    var env = os.env_or("YI_DEMO_HOME", "(未设置)")
    print("env fallback " + env)

    os.setenv("YI_DEMO_HOME", "examples/build/tmp/home")
    print("env after set " + os.env_or("YI_DEMO_HOME", "(未设置)"))

    fs.file_mkdir("examples/build/tmp")
    var dir = "examples/build/tmp/osdir"
    fs.file_mkdir(dir)
    var probe = fs.path_join(dir, "probe.txt")
    fs.file_write_text(probe, "ok")
    print("file exists " + (string)fs.file_exists_sync(probe))
    fs.file_remove_sync(probe)

    var extra = os.args()
    print("额外参数 " + (string)extra.length)
    for a in extra {
        print("  arg " + a)
    }
}
