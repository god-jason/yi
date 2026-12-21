// 32 词频统计：切分、清洗、Map 计数与排序输出


import "core"

function normalize(w: string): string {
    var s = w.trim().toLowerCase()
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        var isLetter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
        var isDigit = c >= '0' && c <= '9'
        if isLetter || isDigit {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

function countWords(text: string): Map<string, int> {
    var counts = new Map<string, int>()
    for raw in text.split(" ") {
        var w = normalize(raw)
        if w.length == 0 {
            continue
        }
        if counts.has(w) {
            counts.set(w, counts[w] + 1)
        } else {
            counts.set(w, 1)
        }
    }
    return counts
}

function main(): void {
    var text = "the quick brown fox jumps over the lazy dog. The DOG barks, the fox runs!"
    var counts = countWords(text)

    print("不同单词 " + (string)counts.size())

    // 按出现次数排序（简单选择排序）
    var keys = counts.keys()
    var sorted: Vector<string> = []
    for k in keys {
        sorted.add(k)
    }
    var i = 0
    while i < sorted.length {
        var best = i
        var j = i + 1
        while j < sorted.length {
            if counts[sorted[j]] > counts[sorted[best]] {
                best = j
            }
            j += 1
        }
        var tmp = sorted[i]
        sorted[i] = sorted[best]
        sorted[best] = tmp
        i += 1
    }

    print("排序输出（次数降序）")
    for k in sorted {
        print("  " + core.str_pad_right(k, 8, " ") + (string)counts[k])
    }

    print("the 出现 " + (string)counts["the"] + " 次")
    print("dog 出现 " + (string)counts["dog"] + " 次")
    print("不存在 zzz " + (string)counts.has("zzz"))
}
