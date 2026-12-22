// 24 标准库 fs/file_ext：文件读写、按行处理、复制与统计


import "fs"

function main(): void {
    var dir = "examples/build/tmp"
    fs.ensure_dir(dir)
    var path = fs.path_join(dir, "demo.txt")

    fs.write_text(path, "第一行\n第二行\n第三行\n")
    print("exists " + (string)fs.exists(path))
    print("size > 0 " + (string)(fs.size(path) > 0))
    print("lines " + (string)fs.line_count(path))

    var lines = fs.read_lines(path)
    var i = 0
    while i < lines.length {
        print("  line " + (string)i + ": " + lines[i])
        i += 1
    }

    fs.append_line(path, "第四行")
    print("after append lines " + (string)fs.line_count(path))

    print("countIn 行 " + (string)fs.count_in(path, "行"))
    print("readOr * " + fs.read_or(fs.path_join(dir, "missing.txt"), "*"))

    var copy = fs.path_join(dir, "copy.txt")
    print("copy " + (string)fs.copy(path, copy))
    print("copy lines " + (string)fs.line_count(copy))

    var moved = fs.path_join(dir, "moved.txt")
    print("move " + (string)fs.move(copy, moved))
    print("copy gone " + (string)(!fs.exists(copy)))

    fs.write_lines(path, ["重置", "两行"])
    print("rewritten lines " + (string)fs.line_count(path))
    print("head 1 " + (string)fs.head(path, 1))
    print("final " + fs.read_text(path))

    fs.remove(path)
    fs.remove(moved)
    print("removed " + (string)(!fs.exists(path)))
}
