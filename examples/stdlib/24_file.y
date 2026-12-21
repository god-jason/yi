// 24 标准库 fs/file_ext：文件读写、按行处理、复制与统计
function main(): void {
    var dir = "examples/build/tmp"
    file_ensure_dir_sync(dir)
    var path = path_join(dir, "demo.txt")

    file_write_text_sync(path, "第一行\n第二行\n第三行\n")
    print("exists " + (string)file_exists_sync(path))
    print("size > 0 " + (string)(file_size_sync(path) > 0))
    print("lines " + (string)file_line_count_sync(path))

    var lines = file_read_lines_sync(path)
    var i = 0
    while i < lines.length {
        print("  line " + (string)i + ": " + lines[i])
        i += 1
    }

    file_append_line_sync(path, "第四行")
    print("after append lines " + (string)file_line_count_sync(path))

    print("countIn 行 " + (string)file_count_in_sync(path, "行"))
    print("readOr * " + file_read_or_sync(path_join(dir, "missing.txt"), "*"))

    var copy = path_join(dir, "copy.txt")
    print("copy " + (string)file_copy_sync(path, copy))
    print("copy lines " + (string)file_line_count_sync(copy))

    var moved = path_join(dir, "moved.txt")
    print("move " + (string)file_move_sync(copy, moved))
    print("copy gone " + (string)(!file_exists_sync(copy)))

    file_write_lines_sync(path, ["重置", "两行"])
    print("rewritten lines " + (string)file_line_count_sync(path))
    print("head 1 " + (string)file_head_sync(path, 1))
    print("final " + file_read_text_sync(path))

    file_remove_sync(path)
    file_remove_sync(moved)
    print("removed " + (string)(!file_exists_sync(path)))
}
