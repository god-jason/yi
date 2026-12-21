// 字符串键哈希表：构造键 + 插入 + 查找，与 hashstr.c / hashstr.go 算法一致
function main(): void {
    var n = 200000
    if rt_os_argc() > 1 {
        n = rt_os_argv(1).toInt()
    }
    var m = new Map<string, int>()
    var i = 0
    while i < n {
        m["k" + (string)i] = i * 3
        i += 1
    }
    var sum = 0
    i = 0
    while i < n {
        var k = "k" + (string)i
        if m.has(k) {
            sum = sum + m[k]
        }
        i += 1
    }
    print("RESULT", sum + m.size)
}
