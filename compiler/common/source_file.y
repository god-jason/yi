// ============================================================================
// compiler / common —— 源文件模型与编译期位置
//
// 职责：
//   * SourceFile   持有单个源文件的完整文本，并建立"行起始偏移表"
//   * SourceLocation 编译期位置（文件 + 行 + 列 + 字节偏移 + 长度）
//
// 约定：
//   * 行号、列号都从 1 开始，列按字节计数（与既有编译器、诊断格式保持一致）。
//   * 行索引只在构造时建立一次；之后是只读查询，供诊断、调试信息、错误恢复使用。
//   * 释放：编译单元结束时应调用 releaseContent()，让大段源码文本及时归还，
//     避免整个编译过程一直驻留所有源文件。
// ============================================================================

import "fs"

/* 编译期位置：纯数据载体，字段统一 snake_case（用 class 以便被任意一代编译器接受）。 */
export class SourceLocation {
    var file_path: string = ""
    var line: int = 1
    var column: int = 1
    var offset: int = 0
    var length: int = 0

    init(file_path: string, line: int, column: int, offset: int, length: int) {
        this.file_path = file_path
        this.line = line
        this.column = column
        this.offset = offset
        this.length = length
    }

    /* 诊断与调试信息使用的紧凑文本形式：file:line:column */
    text(): string {
        return this.file_path + ":" + (string)this.line + ":" + (string)this.column
    }
}

export class SourceFile {
    var path: string = ""
    var content: string = ""
    /* 每行首字节在 content 中的偏移，下标 0 对应第 1 行 */
    var lineStarts: Vector<int> = []

    init(path: string, content: string) {
        this.path = path
        this.content = content
        this.lineStarts = []
        this.rebuildLineIndex()
    }

    /* 从磁盘读取。文件不存在或无法打开时返回 nil，由调用方决定如何报错。 */
    static load(path: string): SourceFile {
        var file = fs.File.open(path)
        if !file.isOpen() {
            return nil
        }
        var text = file.readText()
        file.close()
        return new SourceFile(path, text)
    }

    /* 测试或内存源码（例如 REPL、单元测试）走这里，不触碰磁盘。 */
    static fromText(path: string, content: string): SourceFile {
        return new SourceFile(path, content)
    }

    /* 扫描换行符，建立行起始表。只在构造时调用。 */
    rebuildLineIndex() {
        this.lineStarts.clear()
        this.lineStarts.push(0)
        var index = 0
        var length = this.content.length
        while index < length {
            if this.content.charCodeAt(index) == '\n' {
                this.lineStarts.push(index + 1)
            }
            index += 1
        }
    }

    byteLength(): int {
        return this.content.length
    }

    lineCount(): int {
        return this.lineStarts.length
    }

    /* 第 line 行的起始偏移；越界返回 -1（调用方需判负）。 */
    lineStart(line: int): int {
        if line < 1 || line > this.lineStarts.length {
            return -1
        }
        return this.lineStarts[line - 1]
    }

    /* 第 line 行的结束偏移（不含换行符本身）；越界返回 -1。 */
    lineEnd(line: int): int {
        if line < 1 || line > this.lineStarts.length {
            return -1
        }
        if line == this.lineStarts.length {
            return this.content.length
        }
        return this.lineStarts[line] - 1
    }

    /* 取整行文本（不含 \n 与 \r）。 */
    lineText(line: int): string {
        var start = this.lineStart(line)
        var end = this.lineEnd(line)
        if start < 0 || end < start {
            return ""
        }
        return this.content.substring(start, end - start)
    }

    /* 二分查找 offset 所在的行号（1 基）。 */
    lineOfOffset(offset: int): int {
        if offset <= 0 {
            return 1
        }
        var low = 0
        var high = this.lineStarts.length - 1
        while low <= high {
            var middle = (low + high) / 2
            var start = this.lineStarts[middle]
            var next = this.content.length + 1
            if middle + 1 < this.lineStarts.length {
                next = this.lineStarts[middle + 1]
            }
            if offset < start {
                high = middle - 1
            } else if offset >= next {
                low = middle + 1
            } else {
                return middle + 1
            }
        }
        return this.lineStarts.length
    }

    /* 由字节偏移构造位置；length 是这段源码的长度（词法单元长度或节点跨度）。 */
    locationAt(offset: int, length: int): SourceLocation {
        var line = this.lineOfOffset(offset)
        var start = this.lineStart(line)
        var column = offset - start + 1
        return new SourceLocation(this.path, line, column, offset, length)
    }

    /* 取 [start, end) 的源码片段，自动裁剪越界范围。 */
    textBetween(start: int, end: int): string {
        if start < 0 || start > this.content.length || end < start {
            return ""
        }
        if end > this.content.length {
            end = this.content.length
        }
        return this.content.substring(start, end - start)
    }

    /* 词法完成后可主动释放文本，降低峰值内存（需要行文本时另有缓存策略）。 */
    releaseContent() {
        this.content = ""
        this.lineStarts.clear()
    }
}
