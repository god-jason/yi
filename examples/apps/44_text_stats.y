// 44 文本统计：字符/单词/行/最长行/词频 Top


import "fs"
import "core"

function longestLine(lines: Vector<string>): string {
    var best = ""
    for l in lines {
        if l.length > best.length {
            best = l
        }
    }
    return best
}

function main(): void {
    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "notes.txt")
    var text = "YI 是一门静态类型语言。\n它支持类与接口。\n它还支持泛型容器。\n最后一行较短\n"
    fs.file_write_text_sync(path, text)

    var content = fs.file_read_or_sync(path, "")
    var lines = fs.file_read_lines_sync(path)

    print("文件大小 " + (string)fs.file_size_sync(path))
    print("行数 " + (string)lines.length)
    print("字符数 " + (string)content.length)
    print("不含空白字符数 " + (string)content.replace(" ", "").replace("\n", "").length)

    var longest = longestLine(lines)
    print("最长行 [" + longest + "] 长度 " + (string)longest.length)

    var words = core.str_count_words(content)
    print("单词数 " + (string)words)

    // 逐行编号输出
    var i = 0
    while i < lines.length {
        print(core.str_pad_left((string)(i + 1), 2, " ") + " | " + lines[i])
        i += 1
    }

    // 词频（按标点切分）
    var counts = new Map<string, int>()
    var cleaned = content.replace("。", " ").replace("，", " ").replace("\n", " ")
    for w in cleaned.split(" ") {
        var word = w.trim()
        if word.length == 0 {
            continue
        }
        if counts.has(word) {
            counts.set(word, counts[word] + 1)
        } else {
            counts.set(word, 1)
        }
    }
    print("不同词 " + (string)counts.size())
    for k in counts.keys() {
        if counts[k] > 1 {
            print("  高频 " + k + " x" + (string)counts[k])
        }
    }

    print("含 YI " + (string)content.contains("YI"))
    print("首行 " + lines[0])
}
