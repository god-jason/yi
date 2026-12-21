// ============================================================================
// YI 正式编译器 —— 工程模块说明（y.mod，兼容旧名 yi.mod）
//
// y.mod 使用 YAML 子集描述一个工程/模块（放在工程目录下，如 compiler/、debugger/）：
//
//   name: yi                    工程名
//   version: 1.0.0              版本
//   description: ...            一句话说明
//   arch: x64                   默认目标架构
//   platform: windows           默认目标平台
//   entry: compiler/main.y        入口源文件
//   output: build/yi.exe        默认输出文件
//   sources:                    源文件列表（支持 *.y、**/*.y 通配符）
//     - compiler/main.y
//     - "*.y"
//   deps:                       依赖的模块目录
//     - runtime
//
// 解析器只支持本子集：`key: value`、`- item` 列表项、`#` 注释、引号包裹的值、
// 以及空行。缩进不参与语义（列表归属最近一个列表键）。
// ============================================================================

class ModFile {
    var present: bool = false
    var path: string = ""
    var dir: string = ""
    var name: string = ""
    var version: string = ""
    var description: string = ""
    var arch: string = ""
    var platform: string = ""
    var entry: string = ""
    var output: string = ""
    var sources: Vector<string>
    var deps: Vector<string>
    var modules: Vector<string>

    init() {
        this.sources = []
        this.deps = []
        this.modules = []
    }

    assign(key: string, val: string): void {
        if key == "name" {
            this.name = val
        } else if key == "version" {
            this.version = val
        } else if key == "description" {
            this.description = val
        } else if key == "arch" {
            this.arch = val
        } else if key == "platform" {
            this.platform = val
        } else if key == "entry" {
            this.entry = val
        } else if key == "output" {
            this.output = val
        }
    }

    addItem(listKey: string, item: string): void {
        if item.length == 0 {
            return
        }
        if listKey == "sources" {
            this.sources.add(item)
        } else if listKey == "deps" {
            this.deps.add(item)
        } else if listKey == "modules" {
            this.modules.add(item)
        }
    }

    /* 读取并解析 yi.mod；文件不存在时返回 present = false 的对象 */
    static load(p: string): ModFile {
        var m = new ModFile()
        if !fileExists(p) {
            return m
        }
        var txt = fileReadText(p)
        if txt == nil {
            return m
        }
        m.path = p
        m.dir = mod_dirOf(p)
        m.present = true
        var listKey = ""
        var i = 0
        var n = txt.length
        while i <= n {
            var start = i
            while i < n && txt.charCodeAt(i) != '\n' {
                i += 1
            }
            var line = txt.substring(start, i - start)
            i += 1
            var t = mod_trim(line)
            if t.length > 0 && t.charCodeAt(0) != '#' {
                if t.charCodeAt(0) == '-' {
                    /* "- item" */
                    m.addItem(listKey, mod_unquote(mod_trim(t.substring(1, t.length - 1))))
                } else {
                    var colon = t.indexOf(":")
                    if colon > 0 {
                        var key = mod_trim(t.substring(0, colon))
                        var val = mod_unquote(mod_trim(t.substring(colon + 1, t.length - colon - 1)))
                        if val.length == 0 && (key == "sources" || key == "deps" || key == "modules") {
                            listKey = key
                        } else {
                            listKey = ""
                            m.assign(key, val)
                        }
                    }
                }
            }
        }
        return m
    }

    /* 从当前目录向上查找 y.mod（新名）或 yi.mod（兼容旧名），最多三级 */
    static find(): ModFile {
        var cands: Vector<string> = ["y.mod", "yi.mod", "../y.mod", "../yi.mod",
                                    "../../y.mod", "../../yi.mod"]
        for c in cands {
            var m = ModFile.load(c)
            if m.present {
                return m
            }
        }
        return new ModFile()
    }

    describe(): void {
        if !this.present {
            print("y.mod：当前目录（含上级两级）未找到工程说明")
            return
        }
        print("工程说明：" + this.path)
        if this.name.length > 0 {
            var head = this.name
            if this.version.length > 0 {
                head = head + " " + this.version
            }
            print("  名称：" + head)
        }
        if this.description.length > 0 {
            print("  说明：" + this.description)
        }
        if this.arch.length > 0 {
            print("  默认架构：" + this.arch)
        }
        if this.platform.length > 0 {
            print("  默认平台：" + this.platform)
        }
        if this.entry.length > 0 {
            print("  入口：" + this.entry)
        }
        if this.output.length > 0 {
            print("  输出：" + this.output)
        }
        if this.sources.length > 0 {
            print("  源文件（" + (string)this.sources.length + "）：")
            for s in this.sources {
                print("    - " + s)
            }
        }
        if this.modules.length > 0 {
            print("  模块（" + (string)this.modules.length + "）：")
            for s in this.modules {
                print("    - " + s)
            }
        }
        if this.deps.length > 0 {
            print("  依赖（" + (string)this.deps.length + "）：")
            for s in this.deps {
                print("    - " + s)
            }
        }
    }
}

/* 去掉首尾空白 */
function mod_trim(s: string): string {
    var a = 0
    var b = s.length
    while a < b {
        var c = s.charCodeAt(a)
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
            a += 1
        } else {
            break
        }
    }
    while b > a {
        var c2 = s.charCodeAt(b - 1)
        if c2 == ' ' || c2 == '\t' || c2 == '\r' || c2 == '\n' {
            b -= 1
        } else {
            break
        }
    }
    return s.substring(a, b - a)
}

/* 去掉成对引号与行尾注释 */
function mod_unquote(s: string): string {
    var v = s
    if v.length >= 2 {
        var first = v.charCodeAt(0)
        var last = v.charCodeAt(v.length - 1)
        if (first == '"' && last == '"') || (first == '\'' && last == '\'') {
            return v.substring(1, v.length - 2)
        }
    }
    var hash = v.indexOf("#")
    if hash >= 0 {
        v = mod_trim(v.substring(0, hash))
    }
    return v
}

/* 路径所在目录（含末尾分隔符） */
function mod_dirOf(p: string): string {
    var i = p.length - 1
    while i >= 0 {
        var c = p.charCodeAt(i)
        if c == '/' || c == '\\' {
            return p.substring(0, i + 1)
        }
        i -= 1
    }
    return ""
}

/* 把 yi.mod 内的相对路径解析为相对当前工作目录的路径 */
function mod_join(dir: string, p: string): string {
    if dir.length == 0 || p.length == 0 {
        return p
    }
    if p.length > 1 && p.charCodeAt(1) == ':' {
        return p
    }
    var c0 = p.charCodeAt(0)
    if c0 == '/' || c0 == '\\' {
        return p
    }
    return dir + p
}
