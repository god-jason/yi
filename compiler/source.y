// ============================================================================
// YI 正式编译器 —— 源文件读取
// 由初代编译器 bs-yi 编译；所有 compiler/*.y 合并为同一编译单元。
// ============================================================================

class SourceText {
    var path: string = ""
    var text: string = ""
    var present: bool = false

    init(path: string) {
        this.path = path
        this.present = File.exists(path)
        if this.present {
            this.text = File.readAll(path)
        }
    }

    isEmpty(): bool {
        return this.text.length == 0
    }

    /* 统计行数（以 '\n' 分隔） */
    lineCount(): int {
        var n = 1
        var i = 0
        var len = this.text.length
        while i < len {
            if this.text.charCodeAt(i) == 10 {
                n += 1
            }
            i += 1
        }
        return n
    }
}
