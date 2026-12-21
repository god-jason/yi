// 32 标准库 stream：统一流抽象（文件流 / 内存流 / 缓冲流 / 流工具）
//   Stream: read(buf,size) / write(buf) / seek(off,whence) / flush() / close()


import "fs"
import "io"

function main(): void {
    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "stream.txt")

    /* --- 1) 文件流写入：BufferedWriter 分批写，最后 flush 落盘 */
    var out = FileStream.create(path)
    print("open " + (string)out.isOpen())
    var w = new BufferedWriter(out, 64)
    stream_write_text(w, "alpha\n")
    stream_write_text(w, "beta\n")
    stream_write_text(w, "gamma\n")
    w.flush()
    w.close()
    print("size " + (string)fs.file_size_sync(path))

    /* --- 2) 文件流读取：BufferedReader + 按行流式读 */
    var srcf = FileStream.open(path)
    var r = new BufferedReader(srcf, 4)
    print("line1 " + stream_read_line(r))
    print("line2 " + stream_read_line(r))
    print("line3 " + stream_read_line(r))
    print("eof '" + stream_read_line(r) + "'")
    r.close()

    /* --- 3) 定位读取：seek BEGIN/CURRENT/END + 精确读 */
    var fs = FileStream.open(path)
    print("seek " + (string)fs.seek(6, io.SeekWhence.BEGIN))
    var b = stream_read_exact(fs, 4)
    print("exact " + b.textAt(0, b.length))
    print("end " + (string)fs.seek(-6, io.SeekWhence.END))
    var tail = stream_read_exact(fs, 16)
    print("tail " + tail.textAt(0, tail.length))
    print("remaining " + (string)fs.remaining())
    fs.close()

    /* --- 4) 内存流：写入 + 回绕 + 读到末尾（不落盘） */
    var mem = new MemoryStream()
    var buf: byte[] = of_string("memory-stream")
    print("write " + (string)mem.write(buf))
    mem.seek(0, io.SeekWhence.BEGIN)
    print("memory '" + stream_read_text(mem, 4) + "'")
    print("memory len " + (string)mem.length())

    /* --- 5) 流间复制：内存流 → 文件流；再读文件行 */
    mem.seek(0, io.SeekWhence.BEGIN)
    var dst = FileStream.create(fs.path_join(dir, "copy.txt"))
    print("copy " + (string)stream_copy(mem, dst, 3))
    dst.close()
    var lines = file_stream_lines(fs.path_join(dir, "copy.txt"), 4)
    print("copied lines " + (string)lines.length + " first " + lines[0])

    /* --- 6) 流工具：全部读入、丢弃剩余、按行切分 */
    var fl = FileStream.open(path)
    print("discard " + (string)stream_discard(fl, 5))
    fl.close()
    var all = FileStream.open(path)
    var allLines = stream_lines(all, 8)
    print("lines " + (string)allLines.length)
    print(stream_join_lines(allLines).replace("\n", "|"))
    all.close()

    /* --- 7) 便捷函数：流式整文件读写/复制 */
    print("writeText " + (string)file_stream_write_text(fs.path_join(dir, "w.txt"), "x\ny\nz"))
    print("readText " + file_stream_read_text(fs.path_join(dir, "w.txt"), 2).replace("\n", "/"))
    print("copyFile " + (string)file_stream_copy(path, fs.path_join(dir, "c2.txt"), 4))
    print("lines " + (string)fs.file_line_count_sync(fs.path_join(dir, "c2.txt")))

    /* --- 8) deinit 自动关闭：作用域结束即落盘；using 也可用于流 */
    writeAuto(fs.path_join(dir, "auto.txt"))
    print("auto size " + (string)fs.file_size_sync(fs.path_join(dir, "auto.txt")))
    var firstLine = ""
    using s = FileStream.open(fs.path_join(dir, "auto.txt")) {
        firstLine = stream_read_line(s)
    }
    print("using line " + firstLine)

    fs.file_remove_sync(path)
    fs.file_remove_sync(fs.path_join(dir, "copy.txt"))
    fs.file_remove_sync(fs.path_join(dir, "w.txt"))
    fs.file_remove_sync(fs.path_join(dir, "c2.txt"))
    fs.file_remove_sync(fs.path_join(dir, "auto.txt"))
    print("cleaned")
}

/* 不显式 close：FileStream 的 deinit 在离开作用域时关闭文件 */
function writeAuto(path: string): void {
    var fs = FileStream.create(path)
    stream_write_text(fs, "auto-close\n")
}
