// 04 控制流：if/else if/else、while、for、区间 for、break/continue
function main() {
    var score = 82
    if score >= 90 {
        print("优秀")
    } else if score >= 60 {
        print("及格")
    } else {
        print("不及格")
    }

    var i = 0
    var total = 0
    while i < 10 {
        total += i
        i += 1
    }
    print("while 合计 " + (string)total)

    var sum2 = 0
    for var k = 1; k <= 5; k += 1 {
        sum2 += k
    }
    print("for 合计 " + (string)sum2)

    var sum3 = 0
    for var n = 1; n <= 5; n += 1 {
        sum3 += n
    }
    print("区间合计 " + (string)sum3)

    var j = 0
    var oddCount = 0
    while j < 10 {
        j += 1
        if j % 2 == 0 {
            continue
        }
        if j > 7 {
            break
        }
        oddCount += 1
    }
    print("奇数计数 " + (string)oddCount)

    // 嵌套循环与标记式跳出
    var found = ""
    for var x = 1; x <= 3; x += 1 {
        for var y = 1; y <= 3; y += 1 {
            if x * y == 6 {
                found = (string)x + "x" + (string)y
                break
            }
        }
        if found.length > 0 {
            break
        }
    }
    print("找到 " + found)
}
