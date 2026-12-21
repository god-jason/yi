// 32 标准库 io：统一流抽象（文件流 / 内存流 / 缓冲流 / 流工具）
//   Stream: read(buf) / write(buf) / seek(off, whence) / flush() / close()

import "fs"
import "io"
import "bytes"

function main(): void {
    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "stream.txt")

    /* --- 1) 文件流写入：BufferedWriter 分批写，最后 flush 落盘 */
    var out = fs.File.create(path)
    print("open " + (string)out.isOpen())
    var w = new io.BufferedWriter(out, 64)
    io.write_text(w, "alpha\n")
    io.write_text(w, "beta\n")
    io.write_text(w, "gamma\n")
    w.flush()
    w.close()
    print("size " + (string)fs.file_size_sync(path))

    /* --- 2) 文件流读取：BufferedReader + 按行流式读 */
    var r = new io.BufferedReader(fs.File.open(path), 4)
    print("line1 " + io.read_line(r))
    print("line2 " + io.read_line(r))
    print("line3 " + io.read_line(r))
    print("eof '" + io.read_line(r) + "'")
    r.close()

    /* --- 3) 定位读取：seek BEGIN/CURRENT/END + 精确读 */
    var src = fs.File.open(path)
    print("seek " + (string)src.seek(6, io.SeekWhence.BEGIN))
    var b = io.read_exact(src, 4)
    print("exact " + b.textAt(0, b.length))
    print("end " + (string)src.seek(-6, io.SeekWhence.END))
    var tail = io.read_exact(src, 16)
    print("tail " + tail.textAt(0, tail.length))
    print("remaining " + (string)src.remaining())
    src.close()

    /* --- 4) 内存流：写入 + 回绕 + 读到末尾（不落盘） */
    var mem = new io.MemoryStream()
    var buf: byte[] = bytes.from("memory-stream")
    print("write " + (string)mem.write(buf))
    mem.seek(0, io.SeekWhence.BEGIN)
    print("memory '" + io.read_text(mem, 4) + "'")
    print("memory len " + (string)mem.length())

    /* --- 5) 流间复制：内存流 → 文件流；再读文件行 */
    mem.seek(0, io.SeekWhence.BEGIN)
    var dst = fs.File.create(fs.path_join(dir, "copy.txt"))
    print("copy " + (string)io.copy(mem, dst, 3))
    dst.close()
    var copied = fs.File.open(fs.path_join(dir, "copy.txt"))
    var copyLines = io.lines(copied, 4)
    copied.close()
    print("copied lines " + (string)copyLines.length + " first " + copyLines[0])

    /* --- 6) 流工具：丢弃剩余、按行切分 */
    var fl = fs.File.open(path)
    print("discard " + (string)io.discard(fl, 5))
    fl.close()
    var all = fs.File.open(path)
    var allLines = io.lines(all, 8)
    print("lines " + (string)allLines.length)
    print(io.join_lines(allLines).replace("\n", "|"))
    all.close()

    /* --- 7) 便捷函数：整文件文本读写、文件复制 */
    fs.file_write_text(fs.path_join(dir, "w.txt"), "x\ny\nz")
    print("writeText " + (string)fs.file_size_sync(fs.path_join(dir, "w.txt")))
    print("readText " + fs.file_read_text(fs.path_join(dir, "w.txt")).replace("\n", "/"))
    var src2 = fs.File.open(path)
    var cp = fs.File.create(fs.path_join(dir, "c2.txt"))
    print("copyFile " + (string)io.copy(src2, cp, 4))
    src2.close()
    cp.close()
    print("lines " + (string)fs.file_line_count_sync(fs.path_join(dir, "c2.txt")))

    /* --- 8) deinit 自动关闭：作用域结束即落盘；using 也可用于流 */
    writeAuto(fs.path_join(dir, "auto.txt"))
    print("auto size " + (string)fs.file_size_sync(fs.path_join(dir, "auto.txt")))
    var firstLine = ""
    using s = fs.File.open(fs.path_join(dir, "auto.txt")) {
        firstLine = io.read_line(s)
    }
    print("using line " + firstLine)

    fs.file_remove_sync(path)
    fs.file_remove_sync(fs.path_join(dir, "copy.txt"))
    fs.file_remove_sync(fs.path_join(dir, "w.txt"))
    fs.file_remove_sync(fs.path_join(dir, "c2.txt"))
    fs.file_remove_sync(fs.path_join(dir, "auto.txt"))
    print("cleaned")
}

/* 不显式 close：File 的 deinit 在离开作用域时关闭文件 */
function writeAuto(path: string): void {
    var f = fs.File.create(path)
    io.write_text(f, "auto-close\n")
}
