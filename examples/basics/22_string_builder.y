// 22 字符串拼装：Buffer 累加、格式化表格、JSON 片段


import "encoding"
import "core"

function pad(s: string, width: int): string {
    return core.str_pad_right(s, width, " ")
}

function main(): void {
    // 用 Buffer 反复追加（避免字符串拷贝膨胀）
    var b = new Buffer()
    var i = 0
    while i < 5 {
        b.writeString("行" + (string)i)
        if i < 4 {
            b.writeString("\n")
        }
        i += 1
    }
    print(b.text())

    // 表格
    var headers: string[] = ["姓名", "语文", "数学"]
    var rows: Vector<Vector<string>> = [["甲", "90", "95"], ["乙", "88", "72"], ["丙", "100", "100"]]
    var line = ""
    for h in headers {
        line = line + pad(h, 8)
    }
    print(line)
    print(core.str_repeat("-", 24))
    for row in rows {
        var l = ""
        for c in row {
            l = l + pad(c, 8)
        }
        print(l)
    }

    // 手上的字符串工具组合
    print(core.str_pad_center("标题", 20, "="))
    print(core.str_pad_center(core.str_upper("done"), 20, "*"))

    // 拼接 CSV 与 JSON 片段
    var csv = core.str_join(["a", "b", "c"], ",")
    print("csv " + csv)
    print("json " + encoding.json_array([encoding.json_quote("x"), encoding.json_number(2)]))

    // 字符统计
    var text = "abracadabra"
    var counts = new Map<string, int>()
    var k = 0
    while k < text.length {
        var ch = text.substring(k, 1)
        if counts.has(ch) {
            counts.set(ch, counts[ch] + 1)
        } else {
            counts.set(ch, 1)
        }
        k += 1
    }
    for ch in counts.keys() {
        print("  字符 " + ch + " x" + (string)counts[ch])
    }
}
