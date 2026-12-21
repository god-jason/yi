// 24 标准库 fs/file_ext：文件读写、按行处理、复制与统计


import "fs"

function main(): void {
    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "demo.txt")

    fs.file_write_text_sync(path, "第一行\n第二行\n第三行\n")
    print("exists " + (string)fs.file_exists_sync(path))
    print("size > 0 " + (string)(fs.file_size_sync(path) > 0))
    print("lines " + (string)fs.file_line_count_sync(path))

    var lines = fs.file_read_lines_sync(path)
    var i = 0
    while i < lines.length {
        print("  line " + (string)i + ": " + lines[i])
        i += 1
    }

    fs.file_append_line_sync(path, "第四行")
    print("after append lines " + (string)fs.file_line_count_sync(path))

    print("countIn 行 " + (string)fs.file_count_in_sync(path, "行"))
    print("readOr * " + fs.file_read_or_sync(fs.path_join(dir, "missing.txt"), "*"))

    var copy = fs.path_join(dir, "copy.txt")
    print("copy " + (string)fs.file_copy_sync(path, copy))
    print("copy lines " + (string)fs.file_line_count_sync(copy))

    var moved = fs.path_join(dir, "moved.txt")
    print("move " + (string)fs.file_move_sync(copy, moved))
    print("copy gone " + (string)(!fs.file_exists_sync(copy)))

    fs.file_write_lines_sync(path, ["重置", "两行"])
    print("rewritten lines " + (string)fs.file_line_count_sync(path))
    print("head 1 " + (string)fs.file_head_sync(path, 1))
    print("final " + fs.file_read_text_sync(path))

    fs.file_remove_sync(path)
    fs.file_remove_sync(moved)
    print("removed " + (string)(!fs.file_exists_sync(path)))
}
