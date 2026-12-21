// 30 标准库 os：平台信息、环境变量、目录与参数
function main(): void {
    print("platform " + platform())
    print("summary > 0 " + (string)(summary().length > 0))
    print("pid > 0 " + (string)(pid() > 0))
    print("cwd > 0 " + (string)(cwd().length > 0))
    print("argc >= 1 " + (string)(arg_count() >= 1))
    print("arg0 " + arg_at(0, "?").length)

    var env = env_or("YI_DEMO_HOME", "(未设置)")
    print("env fallback " + env)

    setenv("YI_DEMO_HOME", "examples/build/tmp/home")
    print("env after set " + env_or("YI_DEMO_HOME", "(未设置)"))

    mkdir("examples/build/tmp")
    var dir = "examples/build/tmp/osdir"
    print("mkdir " + (string)mkdir(dir))

    var args = args()
    print("额外参数 " + (string)args.length)
    for a in args {
        print("  arg " + a)
    }
}
