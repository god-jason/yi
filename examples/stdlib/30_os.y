// 30 标准库 os：平台信息、环境变量、目录与参数
function main(): void {
    print("platform " + os_info_platform())
    print("summary > 0 " + (string)(os_info_summary().length > 0))
    print("pid > 0 " + (string)(os_info_pid() > 0))
    print("cwd > 0 " + (string)(os_info_cwd().length > 0))
    print("argc >= 1 " + (string)(os_info_argCount() >= 1))
    print("arg0 " + os_info_argAt(0, "?").length)

    var env = os_info_env("YI_DEMO_HOME", "(未设置)")
    print("env fallback " + env)

    os_info_setEnv("YI_DEMO_HOME", "examples/build/tmp/home")
    print("env after set " + os_info_env("YI_DEMO_HOME", "(未设置)"))

    os_info_mkdir("examples/build/tmp")
    var dir = "examples/build/tmp/osdir"
    print("mkdir " + (string)os_info_mkdir(dir))

    var args = os_info_args()
    print("额外参数 " + (string)args.length)
    for a in args {
        print("  arg " + a)
    }
}
