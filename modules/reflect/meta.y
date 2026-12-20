// ============================================================================
// YI 标准库 —— reflect/meta：@meta 注解生成的类型元数据与字段反射
//
// 编译期：@meta 标注的 class/struct 会生成元数据表（codegen 的 genMeta）：
//   [0] 字段数  [8] 类型名(cstr)  [16] 字段表
//   字段表每项 40 字节：名字(cstr) 标签 元素标签 元素2标签(Map 的值) 偏移
// 元数据指针挂在类型描述符的 [64] 槽，运行期由同包的 rt_meta.y 读取。
//
//   @meta
//   class User { var id: int = 0  var name: string = "" }
//
//   print(meta_describe(u))   // User { id: int, name: string }
//   print((string)meta_fieldCount(u))
//   meta_setStr(u, "name", "YI")
//
// 字段标签：0 int 1 uint 2 float 3 bool 4 string 5 array 6 map 7 set
//          8 object（引用）9 any/其它
//
// 编解码（JSON / YAML）见同包的 reflect.y。
// ============================================================================

/* ---------------------------------------------------------------- 元数据访问 */

/* 对象是否带 @meta 元数据 */
export function meta_has(obj: any): bool {
    var p = Memory.ptr(obj)
    if p == 0 {
        return false
    }
    return rt_meta_of(p) != 0
}

/* 字段个数（无 @meta 返回 0） */
export function meta_fieldCount(obj: any): int {
    return rt_meta_count(rt_meta_of(Memory.ptr(obj)))
}

/* 类型名（无 @meta 返回空串） */
export function meta_typeName(obj: any): string {
    return rt_meta_name(rt_meta_of(Memory.ptr(obj)))
}

export function meta_fieldName(obj: any, i: int): string {
    return rt_meta_fieldName(rt_meta_of(Memory.ptr(obj)), i)
}

export function meta_fieldTag(obj: any, i: int): int {
    return rt_meta_fieldTag(rt_meta_of(Memory.ptr(obj)), i)
}

export function meta_fieldElemTag(obj: any, i: int): int {
    return rt_meta_fieldElem(rt_meta_of(Memory.ptr(obj)), i)
}

/* Map<K, V> 字段的值类型标签（其它字段为 9） */
export function meta_fieldElem2Tag(obj: any, i: int): int {
    return rt_meta_fieldElem2(rt_meta_of(Memory.ptr(obj)), i)
}

/* 标签 → 类型名（生成"类型说明"用） */
export function meta_tagName(tag: int): string {
    if tag == 0 {
        return "int"
    }
    if tag == 1 {
        return "uint"
    }
    if tag == 2 {
        return "float"
    }
    if tag == 3 {
        return "bool"
    }
    if tag == 4 {
        return "string"
    }
    if tag == 5 {
        return "Vector"
    }
    if tag == 6 {
        return "Map"
    }
    if tag == 7 {
        return "Set"
    }
    if tag == 8 {
        return "object"
    }
    return "any"
}

/* 自动生成类型说明：User { id: int, tags: Vector<int> } */
export function meta_describe(obj: any): string {
    var p = Memory.ptr(obj)
    if p == 0 {
        return "<nil>"
    }
    var m = rt_meta_of(p)
    if m == 0 {
        return "<无 @meta>"
    }
    var s = rt_meta_name(m) + " { "
    var n = rt_meta_count(m)
    var i = 0
    while i < n {
        if i > 0 {
            s = s + ", "
        }
        var tg = rt_meta_fieldTag(m, i)
        s = s + rt_meta_fieldName(m, i) + ": " + meta_tagName(tg)
        if tg == 6 {
            s = s + "<" + meta_tagName(rt_meta_fieldElem(m, i)) + "," +
                meta_tagName(rt_meta_fieldElem2(m, i)) + ">"
        } else if tg == 5 || tg == 7 {
            s = s + "<" + meta_tagName(rt_meta_fieldElem(m, i)) + ">"
        }
        i += 1
    }
    return s + " }"
}

/* ---------------------------------------------------------------- 字段读写 */

function meta_find(obj: int, name: string): int {
    return rt_meta_indexOf(rt_meta_of(obj), name)
}

export function meta_getInt(obj: any, name: string): int {
    var p = Memory.ptr(obj)
    return rt_meta_get(p, meta_find(p, name))
}

export function meta_getFloat(obj: any, name: string): float {
    var p = Memory.ptr(obj)
    return Memory.bitsF64(rt_meta_get(p, meta_find(p, name)))
}

export function meta_getBool(obj: any, name: string): bool {
    var p = Memory.ptr(obj)
    if rt_meta_get(p, meta_find(p, name)) != 0 {
        return true
    }
    return false
}

export function meta_getStr(obj: any, name: string): string {
    var p = Memory.ptr(obj)
    var v = rt_meta_get(p, meta_find(p, name))
    if v == 0 {
        return ""
    }
    return Memory.asString(v)
}

export function meta_setInt(obj: any, name: string, v: int): void {
    var p = Memory.ptr(obj)
    rt_meta_set(p, meta_find(p, name), v)
}

export function meta_setFloat(obj: any, name: string, v: float): void {
    var p = Memory.ptr(obj)
    rt_meta_set(p, meta_find(p, name), Memory.f64Bits(v))
}

export function meta_setBool(obj: any, name: string, v: bool): void {
    var p = Memory.ptr(obj)
    var b = 0
    if v {
        b = 1
    }
    rt_meta_set(p, meta_find(p, name), b)
}

export function meta_setStr(obj: any, name: string, v: string): void {
    var p = Memory.ptr(obj)
    rt_meta_set(p, meta_find(p, name), Memory.ptr(v))
}
