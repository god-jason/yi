// 41 JSON 配置文件：读默认值、合并、写回、再读校验


import "encoding"
import "fs"
import "core"

class AppConfig {
    var name: string = ""
    var port: int = 8080
    var workers: int = 4
    var verbose: bool = false

    init(name: string) {
        this.name = name
    }

    toJson(): string {
        var pairs: Vector<string> = []
        pairs.add("name")
        pairs.add(encoding.json_quote(this.name))
        pairs.add("port")
        pairs.add(encoding.json_number(this.port))
        pairs.add("workers")
        pairs.add(encoding.json_number(this.workers))
        pairs.add("verbose")
        pairs.add(encoding.json_bool(this.verbose))
        return encoding.json_object(pairs)
    }

    /* 从 JSON 合并到当前配置（缺字段保留默认值） */
    merge(text: string): void {
        if encoding.json_has(text, "name") {
            this.name = encoding.json_get(text, "name")
        }
        this.port = encoding.json_get_int(text, "port", this.port)
        this.workers = encoding.json_get_int(text, "workers", this.workers)
        this.verbose = encoding.json_get_bool(text, "verbose", this.verbose)
    }

    show(): string {
        var v = "false"
        if this.verbose {
            v = "true"
        }
        return this.name + " port=" + (string)this.port + " workers=" + (string)this.workers +
               " verbose=" + v
    }
}

function main(): void {
    var cfg = new AppConfig("默认")
    print("默认 " + cfg.show())

    var partial = encoding.json_object(["name", encoding.json_quote("服务"), "port", encoding.json_number(9000)])
    cfg.merge(partial)
    print("合并 " + cfg.show())

    cfg.workers = 8
    cfg.verbose = true
    var text = cfg.toJson()
    print("导出 " + text)

    var dir = "examples/build/tmp"
    fs.file_ensure_dir_sync(dir)
    var path = fs.path_join(dir, "app.json")
    fs.file_write_text_sync(path, text)
    print("写入长度 " + (string)fs.file_size_sync(path))

    var loaded = new AppConfig("空")
    loaded.merge(fs.file_read_or_sync(path, "{}"))
    print("重新加载 " + loaded.show())

    print("键 " + core.str_join(encoding.json_keys(text), "/"))
    print("端口 " + (string)encoding.json_get_int(text, "port", -1))
    print("未知键默认 " + (string)encoding.json_get_int(text, "timeout", 30))
}
