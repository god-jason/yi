// 24 标准库 fs/file_ext：文件读写、按行处理、复制与统计
function main(): void {
    var dir = "examples/build/tmp"
    file_ensureDir_sync(dir)
    var path = path_join(dir, "demo.txt")

    file_writeText_sync(path, "第一行\n第二行\n第三行\n")
    print("exists " + (string)File.exists(path))
    print("size > 0 " + (string)(file_size_sync(path) > 0))
    print("lines " + (string)file_lineCount_sync(path))

    var lines = file_readLines_sync(path)
    var i = 0
    while i < lines.length {
        print("  line " + (string)i + ": " + lines[i])
        i += 1
    }

    file_appendLine_sync(path, "第四行")
    print("after append lines " + (string)file_lineCount_sync(path))

    print("countIn 行 " + (string)file_countIn_sync(path, "行"))
    print("readOr * " + file_readOr_sync(path_join(dir, "missing.txt"), "*"))

    var copy = path_join(dir, "copy.txt")
    print("copy " + (string)file_copy_sync(path, copy))
    print("copy lines " + (string)file_lineCount_sync(copy))

    var moved = path_join(dir, "moved.txt")
    print("move " + (string)file_move_sync(copy, moved))
    print("copy gone " + (string)(!File.exists(copy)))

    file_writeLines_sync(path, ["重置", "两行"])
    print("rewritten lines " + (string)file_lineCount_sync(path))
    print("head 1 " + (string)file_head_sync(path, 1))
    print("final " + File.readAll(path))

    File.remove(path)
    File.remove(moved)
    print("removed " + (string)(!File.exists(path)))
}
