// 60 异步 IO：文件接口默认是 async（返回任务，用 await 取结果），
//    同一接口另有 xxxSync 同步版本，可直接调用。


import "fs"

async function main(): int {
    var dir = "examples/build/tmp"
    await file_ensureDir(dir)
    var path = dir + "/async_io.txt"

    await file_writeText(path, "第一行\n第二行\n第三行\n")
    print("size " + (string)await fs.file_size(path))
    print("lines " + (string)await file_lineCount(path))

    var text = await file_readText(path)
    print("read " + (string)text.length + " 字节")

    var lines = await file_readLines(path)
    print("count " + (string)lines.length)
    print("first " + lines[0])

    /* 并发：先把两个任务都起起来，再依次 await */
    var t1 = file_readText(path)
    var t2 = file_lineCount(path)
    var s1 = await t1
    var n2 = await t2
    print("t1 " + (string)s1.length)
    print("t2 " + (string)n2)

    /* 同步接口：不产生任务，直接返回结果 */
    print("sync size " + (string)fs.file_size_sync(path))
    print("sync lines " + (string)fs.file_line_count_sync(path))
    return 0
}
