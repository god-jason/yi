// ============================================================================
// compiler / mir —— MIR 文本解析（与 mir_instr.y 的 writeText 互为逆操作）
//
// 文本格式（版本 1，按行组织，字段以 key=value 给出，字符串带引号转义）：
//
//   mir 1
//   target "x64-windows"
//   package ""
//   decl function "name" "a: int, b: int" "int"
//   func "symbolName"
//     orig "name"
//     ret "int"
//     regs 6
//     params 0 1
//     forced 0
//     captured 1
//     wide 2:16 4:8
//     method 0
//     owner ""
//     this -1
//     package ""
//     source "lib.y"
//     extern 0 ""
//     ins op=1 dest=2 src1=-1 src2=-1 iv=42 fv=0:0 type="int" ...
//   end
//
// 解析器对字段顺序不敏感、忽略空行/# 注释与未知字段，便于向前兼容。
// 引号内支持转义：\\ \" \n \r \t \xHH。
// ============================================================================

import "mir" { MirFunction, MirInstr, MirOpcode, mir_float_from_bits_text }
import "strconv" { parse_int }

export class MirDecl {
    var kind: string = "function"
    var name: string = ""
    var params: string = ""
    var returnType: string = ""
    var packageName: string = ""

    init(kind: string, name: string, params: string, return_type: string, package_name: string) {
        this.kind = kind
        this.name = name
        this.params = params
        this.returnType = return_type
        this.packageName = package_name
    }
}

export class MirParsedModule {
    var version: int = 1
    var target: string = ""
    var packageName: string = ""
    var declarations: Vector<MirDecl> = []
    var functions: Vector<MirFunction> = []
    var ok: bool = true
    var error: string = ""
}

/* 单行词法切分：按空白分隔；双引号串（可跟在 key= 之后）解码转义后并入当前 token。
 * 未加引号的文本也原样返回；# 之后视为注释。 */
export function mir_tokenize_line(line: string): Vector<string> {
    var tokens: Vector<string> = []
    var index = 0
    var length = line.length
    while index < length {
        var code = line.charCodeAt(index)
        if code == 32 || code == 9 || code == 13 || code == 10 {
            index += 1
            continue
        }
        if code == 35 {
            break
        }
        var token = ""
        while index < length {
            var current = line.charCodeAt(index)
            if current == 32 || current == 9 || current == 13 || current == 10 || current == 35 {
                break
            }
            if current == 34 {
                index += 1
                while index < length {
                    var quoted = line.charCodeAt(index)
                    if quoted == 34 {
                        index += 1
                        break
                    }
                    if quoted == 92 && index + 1 < length {
                        var escaped = line.charCodeAt(index + 1)
                        if escaped == 110 {
                            token = token + "\n"
                            index += 2
                        } else if escaped == 114 {
                            token = token + "\r"
                            index += 2
                        } else if escaped == 116 {
                            token = token + "\t"
                            index += 2
                        } else if escaped == 92 {
                            token = token + "\\"
                            index += 2
                        } else if escaped == 34 {
                            token = token + "\""
                            index += 2
                        } else if escaped == 120 && index + 3 < length {
                            var high = mir_hex_digit(line.charCodeAt(index + 2))
                            var low = mir_hex_digit(line.charCodeAt(index + 3))
                            if high >= 0 && low >= 0 {
                                token = token + mir_char_text(high * 16 + low)
                                index += 4
                            } else {
                                token = token + line.substring(index + 1, 1)
                                index += 2
                            }
                        } else {
                            token = token + line.substring(index + 1, 1)
                            index += 2
                        }
                        continue
                    }
                    token = token + line.substring(index, 1)
                    index += 1
                }
                continue
            }
            token = token + line.substring(index, 1)
            index += 1
        }
        tokens.push(token)
    }
    return tokens
}

function mir_hex_digit(code: int): int {
    if code >= 48 && code <= 57 {
        return code - 48
    }
    if code >= 97 && code <= 102 {
        return code - 87
    }
    if code >= 65 && code <= 70 {
        return code - 55
    }
    return -1
}

function mir_char_text(code: int): string {
    var buffer = new Buffer()
    buffer.writeUint8(code & 255)
    return buffer.text()
}

export class MirTextParser {
    var module: MirParsedModule
    var lineNumber: int = 0

    init() {
        this.module = new MirParsedModule()
    }

    fail(message: string) {
        if this.module.ok {
            this.module.ok = false
            this.module.error = "第 " + (string)this.lineNumber + " 行: " + message
        }
    }

    parse(text: string): MirParsedModule {
        this.module = new MirParsedModule()
        var lines = text.split("\n")
        var current: MirFunction = nil
        var index = 0
        while index < lines.length {
            this.lineNumber = index + 1
            var line = lines[index]
            if line.endsWith("\r") {
                line = line.substring(0, line.length - 1)
            }
            var tokens = mir_tokenize_line(line)
            if tokens.length == 0 {
                index += 1
                continue
            }
            var keyword = tokens[0]
            if keyword == "func" {
                if current != nil {
                    this.fail("函数未用 end 结束")
                    return this.module
                }
                if tokens.length < 2 {
                    this.fail("func 缺少符号名")
                    return this.module
                }
                current = new MirFunction(tokens[1])
                current.symbolName = tokens[1]
                index += 1
                continue
            }
            if keyword == "end" {
                if current == nil {
                    this.fail("多余的 end")
                    return this.module
                }
                this.module.functions.push(current)
                current = nil
                index += 1
                continue
            }
            if current == nil {
                if keyword == "mir" {
                    if tokens.length >= 2 {
                        this.module.version = parse_int(tokens[1], 10)
                    }
                } else if keyword == "target" {
                    this.module.target = this.textArg(tokens, 1)
                } else if keyword == "package" {
                    this.module.packageName = this.textArg(tokens, 1)
                } else if keyword == "decl" {
                    this.parseDecl(tokens)
                    if !this.module.ok {
                        return this.module
                    }
                }
                index += 1
                continue
            }
            if keyword == "ins" {
                var instruction = this.parseInstr(tokens)
                if !this.module.ok {
                    return this.module
                }
                current.push(instruction)
            } else if keyword == "orig" {
                current.name = this.textArg(tokens, 1)
            } else if keyword == "ret" {
                current.returnTypeName = this.textArg(tokens, 1)
            } else if keyword == "regs" {
                current.registerCount = this.intArg(tokens, 1)
            } else if keyword == "params" {
                current.parameters = this.intList(tokens, 1)
            } else if keyword == "forced" {
                current.forcedSpills = this.intList(tokens, 1)
            } else if keyword == "captured" {
                current.capturedRegisters = this.intList(tokens, 1)
            } else if keyword == "wide" {
                this.parseWide(tokens, current)
            } else if keyword == "method" {
                current.isMethod = this.intArg(tokens, 1) != 0
            } else if keyword == "owner" {
                current.ownerClassName = this.textArg(tokens, 1)
            } else if keyword == "this" {
                current.thisRegister = this.intArg(tokens, 1)
            } else if keyword == "package" {
                current.packageName = this.textArg(tokens, 1)
            } else if keyword == "source" {
                current.sourcePath = this.textArg(tokens, 1)
            } else if keyword == "extern" {
                current.isExtern = this.intArg(tokens, 1) != 0
                current.externalName = this.textArg(tokens, 2)
            }
            index += 1
        }
        if current != nil {
            this.fail("文件结束前缺少 end")
        }
        return this.module
    }

    parseDecl(tokens: Vector<string>) {
        if tokens.length < 2 {
            this.fail("decl 缺少种类")
            return
        }
        var kind = tokens[1]
        if kind != "function" {
            this.fail("不支持的 decl 种类 '" + kind + "'")
            return
        }
        if tokens.length < 3 {
            this.fail("decl function 缺少函数名")
            return
        }
        var name = tokens[2]
        var parameters = ""
        if tokens.length >= 4 {
            parameters = tokens[3]
        }
        var return_type = ""
        if tokens.length >= 5 {
            return_type = tokens[4]
        }
        var package_name = ""
        if tokens.length >= 6 {
            package_name = tokens[5]
        }
        this.module.declarations.push(new MirDecl(kind, name, parameters, return_type, package_name))
    }

    parseWide(tokens: Vector<string>, current: MirFunction) {
        var index = 1
        while index < tokens.length {
            var entry = tokens[index]
            var colon = entry.indexOf(":")
            if colon <= 0 {
                this.fail("wide 条目格式应为 reg:size")
                return
            }
            var register = parse_int(entry.substring(0, colon), 10)
            var size = parse_int(entry.substring(colon + 1, entry.length - colon - 1), 10)
            current.wideRegisters.push(register)
            current.wideSizes.push(size)
            index += 1
        }
    }

    parseInstr(tokens: Vector<string>): MirInstr {
        var instruction = new MirInstr(MirOpcode.MoNop)
        var index = 1
        while index < tokens.length {
            var token = tokens[index]
            var equal = token.indexOf("=")
            if equal <= 0 {
                index += 1
                continue
            }
            var key = token.substring(0, equal)
            var value = token.substring(equal + 1, token.length - equal - 1)
            if key == "op" {
                instruction.opcode = parse_int(value, 10)
            } else if key == "dest" {
                instruction.dest = parse_int(value, 10)
            } else if key == "src1" {
                instruction.src1 = parse_int(value, 10)
            } else if key == "src2" {
                instruction.src2 = parse_int(value, 10)
            } else if key == "iv" {
                instruction.intValue = parse_int(value, 10)
            } else if key == "fv" {
                instruction.floatValue = mir_float_from_bits_text(value)
            } else if key == "type" {
                instruction.typeName = value
            } else if key == "cls" {
                instruction.className = value
            } else if key == "sym" {
                instruction.symbol = value
            } else if key == "tgt" {
                instruction.target = value
            } else if key == "txt" {
                instruction.textValue = value
            } else if key == "data" {
                instruction.dataLabel = value
            } else if key == "line" {
                instruction.sourceLine = parse_int(value, 10)
            } else if key == "width" {
                instruction.elementWidth = parse_int(value, 10)
            } else if key == "float" {
                instruction.isFloatField = parse_int(value, 10) != 0
            } else if key == "args" {
                instruction.arguments = this.parseArgs(value)
            }
            index += 1
        }
        return instruction
    }

    parseArgs(text: string): Vector<int> {
        var out: Vector<int> = []
        if text.length == 0 {
            return out
        }
        var parts = text.split(",")
        for part in parts {
            out.push(parse_int(part, 10))
        }
        return out
    }

    textArg(tokens: Vector<string>, index: int): string {
        if index < tokens.length {
            return tokens[index]
        }
        return ""
    }

    intArg(tokens: Vector<string>, index: int): int {
        if index < tokens.length {
            return parse_int(tokens[index], 10)
        }
        return 0
    }

    intList(tokens: Vector<string>, start: int): Vector<int> {
        var out: Vector<int> = []
        var index = start
        while index < tokens.length {
            out.push(parse_int(tokens[index], 10))
            index += 1
        }
        return out
    }
}

/* 便捷入口：解析成功返回函数列表；失败返回空表（错误详情见 MirTextParser.module）。 */
export function mir_parse_functions(text: string): Vector<MirFunction> {
    var parser = new MirTextParser()
    var parsed = parser.parse(text)
    if !parsed.ok {
        return []
    }
    return parsed.functions
}

/* 便捷入口：解析完整模块（含 decl 接口与错误信息）。 */
export function mir_parse_module(text: string): MirParsedModule {
    var parser = new MirTextParser()
    return parser.parse(text)
}
