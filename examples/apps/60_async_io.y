// 60 异步 IO：把文件读写包成 async 函数即可用、await 等待（Windows 上每条任务是
// 真线程）；fs 包同时提供同步接口 xxx_sync，可直接调用。

import "fs"

async function writeText(path: string, text: string): void {
    fs.file_write_text(path, text)
}

async function readText(path: string): string {
    return fs.file_read_text(path)
}

async function lineCount(path: string): int {
    return fs.file_line_count_sync(path)
}

async function readLines(path: string): Vector<string> {
    return fs.file_read_lines_sync(path)
}

async function main(): int {
    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "async_io.txt")

    await writeText(path, "第一行\n第二行\n第三行\n")
    print("size " + (string)fs.file_size(path))
    print("lines " + (string)await lineCount(path))

    var text = await readText(path)
    print("read " + (string)text.length + " 字节")

    var lines = await readLines(path)
    print("count " + (string)lines.length)
    print("first " + lines[0])

    /* 并发：先把两个任务都起起来，再依次 await */
    var t1 = readText(path)
    var t2 = lineCount(path)
    var s1 = await t1
    var n2 = await t2
    print("t1 " + (string)s1.length)
    print("t2 " + (string)n2)

    /* 同步接口：不产生任务，直接返回结果 */
    print("sync size " + (string)fs.file_size_sync(path))
    print("sync lines " + (string)fs.file_line_count_sync(path))
    return 0
}
