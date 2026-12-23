// ============================================================================
// compiler / common —— 文本输出缓冲（TextSink）
//
// 背景（旧实现的问题）：
//   上一代代码生成器把整份汇编攒进一个 Vector<string>，自举规模 38 万行，
//   峰值内存被顶到数 GB，且最后还要再做一次巨大字符串拼接。
//
// 本实现：
//   * FileTextSink 按固定阈值（默认 256 KiB）把待写片段合并后落盘，
//     任何时刻内存里只有一个小批次，不会随输出规模增长；
//   * 合并用 Buffer（字节缓冲）而不是反复 "a + b"，避免 O(n²) 拷贝；
//   * TextSink 是接口，测试可以用 MemoryTextSink 捕获输出做断言，
//     驱动层也可以换成"写 stdout"或"丢弃"实现。
//
// 使用方式：
//   var sink: TextSink = new FileTextSink(path)
//   sink.writeLine("...")
//   sink.close()          // 关闭时自动 flush，且幂等
// ============================================================================

import "fs"
import "os"

interface TextSink {
    write(text: string): void
    writeLine(line: string): void
    flush(): void
    close(): void
}

/* 把若干小片段合并成一个字符串。用 Buffer 追加，避免二次方拷贝。 */
function join_text_parts(parts: Vector<string>): string {
    var buffer = new Buffer()
    for part in parts {
        buffer.writeString(part)
    }
    return buffer.text()
}

class FileTextSink implements TextSink {
    var file: fs.File = nil
    var pending: Vector<string> = []
    var pendingBytes: int = 0
    /* 达到该字节数就落盘一次；256 KiB 是内存占用与系统调用次数的折中 */
    var flushThreshold: int = 262144
    var closed: bool = false

    init(path: string) {
        this.file = fs.File.create(path)
        this.pending = []
        this.pendingBytes = 0
        this.closed = false
    }

    write(text: string): void {
        if this.closed || text == nil || text.length == 0 {
            return
        }
        this.pending.add(text)
        this.pendingBytes += text.length
        if this.pendingBytes >= this.flushThreshold {
            this.flush()
        }
    }

    writeLine(line: string): void {
        this.write(line)
        this.write("\n")
    }

    flush(): void {
        if this.closed || this.pending.length == 0 {
            return
        }
        var chunk = join_text_parts(this.pending)
        this.pending.clear()
        this.pendingBytes = 0
        if this.file != nil && this.file.isOpen() {
            this.file.writeText(chunk)
        }
    }

    close(): void {
        if this.closed {
            return
        }
        this.flush()
        if this.file != nil {
            this.file.close()
        }
        this.closed = true
    }
}

/* 内存实现：用于单元测试与"先渲染后处理"的场景。 */
class MemoryTextSink implements TextSink {
    var pending: Vector<string> = []
    var closed: bool = false

    init() {
        this.pending = []
        this.closed = false
    }

    write(text: string): void {
        if this.closed || text == nil {
            return
        }
        this.pending.add(text)
    }

    writeLine(line: string): void {
        this.write(line)
        this.write("\n")
    }

    flush(): void {
    }

    close(): void {
        this.closed = true
    }

    /* 取出全部内容（会拼成一个大字符串，仅测试/小输出使用） */
    text(): string {
        return join_text_parts(this.pending)
    }

    lineCount(): int {
        var count = 0
        for part in this.pending {
            var index = 0
            while index < part.length {
                if part.charCodeAt(index) == '\n' {
                    count += 1
                }
                index += 1
            }
        }
        return count
    }
}

/* 丢弃实现：用于 --emit=none 或基准测试中只测量前端耗时。 */
class NullTextSink implements TextSink {
    write(text: string): void {
    }

    writeLine(line: string): void {
    }

    flush(): void {
    }

    close(): void {
    }
}

/* 标准输出实现：带小缓冲，避免每个片段一次系统调用。
 * 注意：close() 必须调用，否则缓冲区里的尾部内容不会落盘。 */
class StdioTextSink implements TextSink {
    var pending: Vector<string> = []
    var pendingBytes: int = 0
    var flushThreshold: int = 65536
    var closed: bool = false

    init() {
        this.pending = []
        this.pendingBytes = 0
        this.closed = false
    }

    write(text: string): void {
        if this.closed || text == nil || text.length == 0 {
            return
        }
        this.pending.add(text)
        this.pendingBytes += text.length
        if this.pendingBytes >= this.flushThreshold {
            this.flush()
        }
    }

    writeLine(line: string): void {
        this.write(line)
        this.write("\n")
    }

    flush(): void {
        if this.pending.length == 0 {
            return
        }
        var chunk = join_text_parts(this.pending)
        this.pending.clear()
        this.pendingBytes = 0
        os.write_stdout(chunk)
    }

    close(): void {
        this.flush()
        this.closed = true
    }
}
