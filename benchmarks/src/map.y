// 哈希表：插入 + 查找（int 键，与 map.c / map.go 算法一致）
function main(): void {
    var n = 300000
    if rt_os_argc() > 1 {
        n = rt_os_argv(1).toInt()
    }
    var m = new Map<int, int>()
    var i = 0
    while i < n {
        m[i] = i * 3
        i += 1
    }
    var sum = 0
    i = 0
    while i < n {
        if m.has(i) {
            sum = sum + m[i]
        }
        i += 1
    }
    print("RESULT", sum + m.size)
}
