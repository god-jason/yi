// 32 标准库 stream：统一流抽象（文件流 / 内存流 / 缓冲流 / 流工具）
//   Stream: read(buf,size) / write(buf) / seek(off,whence) / flush() / close()
function main(): void {
    var dir = "examples/build/tmp"
    file_ensureDir(dir)
    var path = path_join(dir, "stream.txt")

    /* --- 1) 文件流写入：BufferedWriter 分批写，最后 flush 落盘 */
    var out = FileStream.create(path)
    print("open " + (string)out.isOpen())
    var w = new BufferedWriter(out, 64)
    stream_writeText(w, "alpha\n")
    stream_writeText(w, "beta\n")
    stream_writeText(w, "gamma\n")
    w.flush()
    w.close()
    print("size " + (string)File.size(path))

    /* --- 2) 文件流读取：BufferedReader + 按行流式读 */
    var srcf = FileStream.open(path)
    var r = new BufferedReader(srcf, 4)
    print("line1 " + stream_readLine(r))
    print("line2 " + stream_readLine(r))
    print("line3 " + stream_readLine(r))
    print("eof '" + stream_readLine(r) + "'")
    r.close()

    /* --- 3) 定位读取：seek BEGIN/CURRENT/END + 精确读 */
    var fs = FileStream.open(path)
    print("seek " + (string)fs.seek(6, SeekWhence.BEGIN))
    var b = stream_readExact(fs, 4)
    print("exact " + b.textAt(0, b.length()))
    print("end " + (string)fs.seek(-6, SeekWhence.END))
    var tail = stream_readExact(fs, 16)
    print("tail " + tail.textAt(0, tail.length()))
    print("remaining " + (string)fs.remaining())
    fs.close()

    /* --- 4) 内存流：写入 + 回绕 + 读到末尾（不落盘） */
    var mem = new MemoryStream()
    var buf = new Buffer()
    buf.writeString("memory-stream")
    print("write " + (string)mem.write(buf))
    mem.seek(0, SeekWhence.BEGIN)
    print("memory '" + stream_readText(mem, 4) + "'")
    print("memory len " + (string)mem.length())

    /* --- 5) 流间复制：内存流 → 文件流；再读文件行 */
    mem.seek(0, SeekWhence.BEGIN)
    var dst = FileStream.create(path_join(dir, "copy.txt"))
    print("copy " + (string)stream_copy(mem, dst, 3))
    dst.close()
    var lines = file_stream_lines(path_join(dir, "copy.txt"), 4)
    print("copied lines " + (string)lines.length + " first " + lines[0])

    /* --- 6) 流工具：全部读入、丢弃剩余、按行切分 */
    var fl = FileStream.open(path)
    print("discard " + (string)stream_discard(fl, 5))
    fl.close()
    var all = FileStream.open(path)
    var allLines = stream_lines(all, 8)
    print("lines " + (string)allLines.length)
    print(stream_joinLines(allLines).replace("\n", "|"))
    all.close()

    /* --- 7) 便捷函数：流式整文件读写/复制 */
    print("writeText " + (string)file_stream_writeText(path_join(dir, "w.txt"), "x\ny\nz"))
    print("readText " + file_stream_readText(path_join(dir, "w.txt"), 2).replace("\n", "/"))
    print("copyFile " + (string)file_stream_copy(path, path_join(dir, "c2.txt"), 4))
    print("lines " + (string)file_lineCount(path_join(dir, "c2.txt")))

    /* --- 8) deinit 自动关闭：作用域结束即落盘；using 也可用于流 */
    writeAuto(path_join(dir, "auto.txt"))
    print("auto size " + (string)File.size(path_join(dir, "auto.txt")))
    var firstLine = ""
    using s = FileStream.open(path_join(dir, "auto.txt")) {
        firstLine = stream_readLine(s)
    }
    print("using line " + firstLine)

    File.remove(path)
    File.remove(path_join(dir, "copy.txt"))
    File.remove(path_join(dir, "w.txt"))
    File.remove(path_join(dir, "c2.txt"))
    File.remove(path_join(dir, "auto.txt"))
    print("cleaned")
}

/* 不显式 close：FileStream 的 deinit 在离开作用域时关闭文件 */
function writeAuto(path: string): void {
    var fs = FileStream.create(path)
    stream_writeText(fs, "auto-close\n")
}
