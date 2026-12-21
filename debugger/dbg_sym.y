// ============================================================================
// dbg_sym —— 调试器公共层：文本/十六进制工具 + .dbg 符号表
//
// .dbg 由编译器生成（compiler/main.y 的 writeDbgFiles），格式：
//   # YI DEBUG 1
//   IMAGEBASE 0x140000000
//   FILE <idx> <路径>
//   SYM 0x<虚拟地址> <函数符号名>
//   LINE 0x<虚拟地址> <文件idx> <行号>
//
// 本文件与平台无关，供 yidbg / yidbgd 共用。
// ============================================================================

var g_symAddr: Vector<int> = []
var g_symName: Vector<string> = []
var g_locAddr: Vector<int> = []
var g_locFile: Vector<int> = []
var g_locLine: Vector<int> = []
var g_fileTab: Vector<string> = []
var g_imageBase: int = 0

/* ---------------------------------------------------------------- 文本工具 */

function dbgHex(v: int): string {
    var digits = "0123456789abcdef"
    var n = v
    if n == 0 {
        return "0x0"
    }
    var neg = false
    if n < 0 {
        neg = true
        n = 0 - n
    }
    var out = ""
    while n > 0 {
        out = digits.substring(n % 16, 1) + out
        n = n / 16
    }
    if neg {
        return "-0x" + out
    }
    return "0x" + out
}

/* 每字节两位十六进制（无前缀），用于内存/协议交换 */
function dbgHexBytes(bytes: Vector<int>): string {
    var digits = "0123456789abcdef"
    var out = ""
    for b in bytes {
        var v = b & 255
        out = out + digits.substring(v / 16, 1) + digits.substring(v % 16, 1)
    }
    return out
}

function dbgParseHex(s: string): int {
    var i = 0
    if s.length > 2 && s.charCodeAt(0) == '0' {
        i = 2
    }
    var v = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        var d = -1
        if c >= '0' && c <= '9' {
            d = c - 48
        } else if c >= 'a' && c <= 'f' {
            d = c - 87
        } else if c >= 'A' && c <= 'F' {
            d = c - 55
        } else {
            return v
        }
        v = v * 16 + d
        i += 1
    }
    return v
}

/* 智能解析：0x 前缀按十六进制，否则按十进制 */
function dbgParseNum(s: string): int {
    if s.length > 2 && s.charCodeAt(0) == '0' &&
       (s.charCodeAt(1) == 'x' || s.charCodeAt(1) == 'X') {
        return dbgParseHex(s)
    }
    return dbgParseInt(s)
}

function dbgParseInt(s: string): int {
    var v = 0
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c < '0' || c > '9' {
            return v
        }
        v = v * 10 + (c - 48)
        i += 1
    }
    return v
}

/* 按空格切分（连续空格视为一个分隔） */
function dbgSplit(ln: string): Vector<string> {
    var out: Vector<string> = []
    var cur = ""
    var i = 0
    while i < ln.length {
        var c = ln.charCodeAt(i)
        if c == ' ' {
            if cur.length > 0 {
                out.add(cur)
            }
            cur = ""
        } else {
            cur = cur + ln.substring(i, 1)
        }
        i += 1
    }
    if cur.length > 0 {
        out.add(cur)
    }
    return out
}

/* 十六进制字符串 → 字节数组 */
function dbgBytesFromHex(s: string): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i + 1 < s.length {
        out.add(dbgParseHex(s.substring(i, 2)))
        i += 2
    }
    return out
}

/* 替换扩展名（.exe → .dbg） */
function dbgReplaceExt(path: string, ext: string): string {
    var dot = -1
    var i = path.length - 1
    while i >= 0 {
        var c = path.charCodeAt(i)
        if c == '/' || c == '\\' {
            break
        }
        if c == '.' {
            dot = i
            break
        }
        i -= 1
    }
    if dot < 0 {
        return path + ext
    }
    return path.substring(0, dot) + ext
}

/* ---------------------------------------------------------------- 符号表 */

function dbgLoadSym(exePath: string): bool {
    var p = dbgReplaceExt(exePath, ".dbg")
    if !file_exists(p) {
        return false
    }
    g_symAddr = []
    g_symName = []
    g_locAddr = []
    g_locFile = []
    g_locLine = []
    g_fileTab = []
    var txt = file_read_text(p)
    for ln in txt.split("\n") {
        if ln.startsWith("IMAGEBASE ") {
            g_imageBase = dbgParseHex(ln.substring(10, ln.length - 10))
        } else if ln.startsWith("FILE ") {
            var f = dbgSplit(ln)
            if f.length >= 3 {
                g_fileTab.add(f[2])
            }
        } else if ln.startsWith("SYM ") {
            var s1 = dbgSplit(ln)
            if s1.length >= 3 {
                g_symAddr.add(dbgParseHex(s1[1]))
                g_symName.add(s1[2])
            }
        } else if ln.startsWith("LINE ") {
            var s2 = dbgSplit(ln)
            if s2.length >= 4 {
                g_locAddr.add(dbgParseHex(s2[1]))
                g_locFile.add(dbgParseInt(s2[2]))
                g_locLine.add(dbgParseInt(s2[3]))
            }
        }
    }
    return true
}

function dbgSymCount(): int {
    return g_symAddr.length
}

/* 地址 → "0x.. 符号+偏移 文件:行" */
function dbgSymOf(addr: int): string {
    if g_imageBase != 0 && (addr < g_imageBase || addr > g_imageBase + 0x800000) {
        return dbgHex(addr) + "  <系统模块/映像外>"
    }
    var best = -1
    var i = 0
    while i < g_symAddr.length {
        if g_symAddr[i] <= addr {
            best = i
        } else {
            break
        }
        i += 1
    }
    var out = dbgHex(addr)
    if best >= 0 {
        out = out + "  " + g_symName[best] + "+" + dbgHex(addr - g_symAddr[best])
    } else {
        out = out + "  <未知>"
    }
    var lbest = -1
    i = 0
    while i < g_locAddr.length {
        if g_locAddr[i] <= addr {
            lbest = i
        } else {
            break
        }
        i += 1
    }
    if lbest >= 0 {
        var fi = g_locFile[lbest]
        var fp = "<文件" + (string)fi + ">"
        if fi >= 0 && fi < g_fileTab.length {
            fp = g_fileTab[fi]
        }
        out = out + "  " + fp + ":" + (string)g_locLine[lbest]
    }
    return out
}

/* 名字 → 地址（支持 0x 地址、完整名、后缀模糊匹配） */
function dbgResolve(name: string): int {
    if name.length > 2 && name.charCodeAt(0) == '0' &&
       (name.charCodeAt(1) == 'x' || name.charCodeAt(1) == 'X') {
        return dbgParseHex(name)
    }
    var i = 0
    while i < g_symName.length {
        if g_symName[i] == name {
            return g_symAddr[i]
        }
        i += 1
    }
    i = 0
    while i < g_symName.length {
        if g_symName[i].endsWith(name) {
            return g_symAddr[i]
        }
        i += 1
    }
    return -1
}
