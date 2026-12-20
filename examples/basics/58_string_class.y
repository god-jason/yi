// 58 String 类：基础类型 string 就是 String 的实例
function describe(s: String): string {
    return s + "(" + (string)s.length + ")"
}

function main(): void {
    var s: String = "hello"
    print("is String " + (string)(s is String) + " is string " + (string)(s is string))
    var t = s as String
    print("describe " + describe(t))

    // 类自身的扩展方法
    print("repeat " + s.repeat(2) + " equals " + (string)s.equals("hello") +
          " equalsHi " + (string)s.equals("hi"))

    // 静态工厂（String.fromXxx）
    print("statics " + String.fromInt(-7) + " " + String.fromFloat(1.5) + " " +
          String.fromBool(false))

    // 与内建方法同名的类方法（行为一致）
    print("toString [" + s.toString() + "] upper " + s.toUpperCase() + " sub " +
          s.substring(1, 3) + " idx " + (string)s.indexOf("ll") + " has " +
          (string)s.contains("ell"))
    print("charAt " + s.charAt(1) + " charCodeAt " + (string)s.charCodeAt(1))

    // split / 数值解析
    var parts = "a,b,c".split(",")
    print("split " + (string)parts.length + " " + parts[0] + parts[2])
    print("toInt " + (string)"42".toInt() + " toFloat " + (string)"2.5".toFloat())

    // 对象头字段可见（与运行时布局一致）
    print("fields len " + (string)s.len + " kind " + (string)s.kind)

    // any / Vector<String>：字符串都是 String 的实例，数值不是
    var n: any = 42
    var a: any = "文本"
    print("num is String " + (string)(n is String) + " anyString " + (string)(a is String))
    var v: Vector<String> = ["x", "y"]
    print("vec " + v[0] + v[1] + " " + (string)(v[0] is String))
}
