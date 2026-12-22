// ============================================================================
// YI 标准库 —— reflect/reflect：基于 @meta 元数据的 JSON / YAML 编解码
//
// 字段元数据由同包的 meta.y / rt_meta.y 提供；本文件负责
// 把 @meta 对象与 JSON/YAML 文本互转：
//
//   print(json_encode_any(u))                  // {"id":7,"name":"yi"}
//   json_decode_into(text, u)                  // 按字段名填充
//   print(yaml_encode_any(u))                  // id: 7 ...
//   yaml_decode_into(text, u)
//
// Map / Set 字段：JSON 里分别是对象与数组，键/元素按元数据里的标签还原；
// YAML 里值用行内 JSON 语法（limits: {"cpu":4}、tags: ["a","b"]）。
//
// 能力边界：
//   * 标量、字符串、数组（元素按装箱标签）、Map/Set、嵌套 @meta 对象可编解码；
//   * Map/Set 的键与元素支持标量、字符串（对象/嵌套容器暂不支持）；
//   * 解码是增量填充：出现的键被写入/覆盖，未出现的保留；
//   * 嵌套对象解码要求该字段已是非 nil 实例。
// ============================================================================

import "encoding"
import "strconv"

/* ---------------------------------------------------------------- JSON 编码 */

/* 装箱值（16 字节箱：[0]=标签 [8]=载荷）→ JSON 片段 */
function meta_boxJson(tag: int, pl: int): string {
    if tag == 1 {
        if pl != 0 {
            return "true"
        }
        return "false"
    }
    if tag == 2 || tag == 3 {
        return encoding.json_number(pl)
    }
    if tag == 4 {
        return encoding.json_number_f(strconv.bits_f64(pl))
    }
    if tag == 5 {
        return meta_refJson(pl)
    }
    return "null"
}

/* 引用（字符串 / 对象）→ JSON 片段 */
function meta_refJson(p: int): string {
    if p == 0 {
        return "null"
    }
    if rt_meta_of(p) != 0 {
        return meta_objJson(p)
    }
    return encoding.json_quote(rt_mem_as_string(p))
}

/* 数组对象（[32]=长度 [48]=数据，元素为 16 字节箱）→ JSON 数组 */
function meta_arrJson(ap: int): string {
    if ap == 0 {
        return "[]"
    }
    var n = *((Ptr<int>)((int)ap + 32))
    var data = *((Ptr<int>)((int)ap + 48))
    var items: Vector<string> = []
    var i = 0
    while i < n {
        var box = data + i * 16
        items.add(meta_boxJson(*((Ptr<int>)((int)box + 0)), *((Ptr<int>)((int)box + 8))))
        i += 1
    }
    return encoding.json_array(items)
}

/* 按元数据把一个 @meta 对象编码成 JSON 对象文本 */
function meta_objJson(obj: int): string {
    var m = rt_meta_of(obj)
    var n = rt_meta_count(m)
    var pairs: Vector<string> = []
    var i = 0
    while i < n {
        var nm = rt_meta_field_name(m, i)
        var tag = rt_meta_field_tag(m, i)
        var v = rt_meta_get(obj, i)
        pairs.add(nm)
        if tag == 2 {
            pairs.add(encoding.json_number_f(strconv.bits_f64(v)))
        } else if tag == 3 {
            if v != 0 {
                pairs.add("true")
            } else {
                pairs.add("false")
            }
        } else if tag == 4 {
            if v == 0 {
                pairs.add("\"\"")
            } else {
                pairs.add(encoding.json_quote(rt_mem_as_string(v)))
            }
        } else if tag == 5 {
            pairs.add(meta_arrJson(v))
        } else if tag == 6 {
            pairs.add(meta_mapJson(v))
        } else if tag == 7 {
            pairs.add(meta_setJson(v))
        } else if tag == 8 {
            pairs.add(meta_refJson(v))
        } else {
            pairs.add(encoding.json_number(v))
        }
        i += 1
    }
    return encoding.json_object(pairs)
}

/* 哈希表键值对（Map 每槽 32 字节：键箱 + 值箱）→ JSON 对象 */
function meta_mapJson(mp: int): string {
    if mp == 0 {
        return "{}"
    }
    var cap = *((Ptr<int>)((int)mp + 40))
    var data = *((Ptr<int>)((int)mp + 48))
    var pairs: Vector<string> = []
    var i = 0
    while i < cap {
        var e = data + i * 32
        if *((Ptr<int>)((int)e + 0)) != -1 {
            pairs.add(meta_boxKey(*((Ptr<int>)((int)e + 0)), *((Ptr<int>)((int)e + 8))))
            pairs.add(meta_boxJson(*((Ptr<int>)((int)(e + 16) + 0)), *((Ptr<int>)((int)(e + 16) + 8))))
        }
        i += 1
    }
    return encoding.json_object(pairs)
}

/* 哈希集合（每槽 32 字节，只用前 16 字节的箱子）→ JSON 数组 */
function meta_setJson(sp: int): string {
    if sp == 0 {
        return "[]"
    }
    var cap = *((Ptr<int>)((int)sp + 40))
    var data = *((Ptr<int>)((int)sp + 48))
    var items: Vector<string> = []
    var i = 0
    while i < cap {
        var e = data + i * 32
        if *((Ptr<int>)((int)e + 0)) != -1 {
            items.add(meta_boxJson(*((Ptr<int>)((int)e + 0)), *((Ptr<int>)((int)e + 8))))
        }
        i += 1
    }
    return encoding.json_array(items)
}

/* 装箱值 → JSON 对象的键文本（键只能是标量/字符串） */
function meta_boxKey(tag: int, pl: int): string {
    if tag == 5 {
        if pl == 0 {
            return ""
        }
        return rt_mem_as_string(pl)
    }
    if tag == 1 {
        if pl != 0 {
            return "true"
        }
        return "false"
    }
    if tag == 4 {
        return encoding.json_number_f(strconv.bits_f64(pl))
    }
    return encoding.json_number(pl)
}

/* 反射版 JSON 编码：obj 必须是 @meta 标注类型的实例 */
export function meta_encode_json(obj: any): string {
    var p = ((int)obj)
    if p == 0 {
        return "null"
    }
    if rt_meta_of(p) == 0 {
        return "\"<无 @meta>\""
    }
    return meta_objJson(p)
}

/* ---------------------------------------------------------------- JSON 解码 */

/* 构造 16 字节装箱值：[0]=标签 [8]=载荷 */
function meta_box(tag: int, payload: int): int {
    var p = rt_alloc(16)
    *((Ptr<int>)((int)p + 0)) = tag
    *((Ptr<int>)((int)p + 8)) = payload
    return p
}

/* 按标签把文本解析成装箱值（JSON 键 / 非字符串元素） */
function meta_boxOfText(tag: int, txt: string): int {
    if tag == 4 {
        return meta_box(5, ((int)txt))
    }
    if tag == 2 {
        return meta_box(4, strconv.f64_bits(strconv.parse_float(txt)))
    }
    if tag == 3 {
        if txt == "true" {
            return meta_box(1, 1)
        }
        return meta_box(1, 0)
    }
    if tag == 1 {
        return meta_box(3, strconv.atoi(txt))
    }
    return meta_box(2, strconv.atoi(txt))
}

/* JSON 对象 → Map（键按 keyTag，值按 valTag；值为标量/字符串） */
function meta_fillMap(mp: int, inner: string, keyTag: int, valTag: int): void {
    var ks = encoding.json_keys(inner)
    var i = 0
    while i < ks.length {
        var kt = ks[i]
        var kb = meta_boxOfText(keyTag, kt)
        var vb = 0
        if valTag == 4 {
            vb = meta_box(5, ((int)(encoding.json_get(inner, kt))))
        } else if valTag == 2 {
            vb = meta_box(4, strconv.f64_bits(encoding.json_get_float(inner, kt, 0.0)))
        } else if valTag == 3 {
            if encoding.json_get_bool(inner, kt, false) {
                vb = meta_box(1, 1)
            } else {
                vb = meta_box(1, 0)
            }
        } else if valTag == 0 || valTag == 1 {
            vb = meta_box(2, encoding.json_get_int(inner, kt, 0))
        }
        if vb != 0 {
            coll_map_put(mp, kb, vb)
        }
        i += 1
    }
}

/* JSON 数组 → Set（元素按 elemTag） */
function meta_fillSet(sp: int, inner: string, elemTag: int): void {
    var toks = encoding.json_array_tokens(inner)
    var i = 0
    while i < toks.length {
        var t = toks[i]
        if encoding.json_tok_is_str(t) {
            coll_set_put(sp, meta_box(5, ((int)(encoding.json_tok_string(t)))))
        } else {
            coll_set_put(sp, meta_boxOfText(elemTag, t))
        }
        i += 1
    }
}

/* 把 JSON 顶层键按元数据填进对象；返回是否找到 @meta 元数据 */
function meta_fillJson(text: string, obj: int): bool {
    var m = rt_meta_of(obj)
    if m == 0 {
        return false
    }
    var n = rt_meta_count(m)
    var i = 0
    while i < n {
        var nm = rt_meta_field_name(m, i)
        var tag = rt_meta_field_tag(m, i)
        if encoding.json_has(text, nm) {
            if tag == 2 {
                rt_meta_set(obj, i, strconv.f64_bits(encoding.json_get_float(text, nm, 0.0)))
            } else if tag == 3 {
                if encoding.json_get_bool(text, nm, false) {
                    rt_meta_set(obj, i, 1)
                } else {
                    rt_meta_set(obj, i, 0)
                }
            } else if tag == 4 {
                rt_meta_set(obj, i, ((int)(encoding.json_get(text, nm))))
            } else if tag == 8 {
                var cur = rt_meta_get(obj, i)
                if !encoding.json_is_string(text, nm) && cur != 0 && rt_meta_of(cur) != 0 {
                    meta_fillJson(encoding.json_get_raw(text, nm), cur)
                } else if encoding.json_is_string(text, nm) {
                    rt_meta_set(obj, i, ((int)(encoding.json_get(text, nm))))
                }
            } else if tag == 6 {
                /* 映射：按 JSON 对象的键值插入/覆盖（值为标量/字符串） */
                var mp = rt_meta_get(obj, i)
                if mp != 0 && !encoding.json_is_string(text, nm) {
                    meta_fillMap(mp, encoding.json_get_raw(text, nm),
                                 rt_meta_field_elem(m, i), rt_meta_field_elem2(m, i))
                }
            } else if tag == 7 {
                /* 集合：把 JSON 数组元素加入集合（天然去重） */
                var sp = rt_meta_get(obj, i)
                if sp != 0 && !encoding.json_is_string(text, nm) {
                    meta_fillSet(sp, encoding.json_get_raw(text, nm), rt_meta_field_elem(m, i))
                }
            } else if tag != 5 {
                rt_meta_set(obj, i, encoding.json_get_int(text, nm, 0))
            }
        }
        i += 1
    }
    return true
}

/* 反射版 JSON 解码：按字段名从 JSON 顶层填充 obj，返回是否成功 */
export function meta_decode_json(text: string, obj: any): bool {
    var p = ((int)obj)
    if p == 0 {
        return false
    }
    return meta_fillJson(text, p)
}

/* ---------------------------------------------------------------- YAML */

/* 反射版 YAML 编码（按 JSON 结构转 YAML 子集） */
export function meta_encode_yaml(obj: any): string {
    return encoding.yaml_from_json(meta_encode_json(obj))
}

/* 按 YAML 顶层键填充对象（Map/Set 字段的值是行内 JSON 语法，直接复用 JSON 解析） */
function meta_fillYaml(text: string, obj: int): bool {
    var m = rt_meta_of(obj)
    if m == 0 {
        return false
    }
    var n = rt_meta_count(m)
    var i = 0
    while i < n {
        var nm = rt_meta_field_name(m, i)
        var tag = rt_meta_field_tag(m, i)
        if encoding.yaml_has(text, nm) {
            if tag == 2 {
                rt_meta_set(obj, i, strconv.f64_bits(encoding.yaml_get_float(text, nm, 0.0)))
            } else if tag == 3 {
                if encoding.yaml_get_bool(text, nm, false) {
                    rt_meta_set(obj, i, 1)
                } else {
                    rt_meta_set(obj, i, 0)
                }
            } else if tag == 4 {
                rt_meta_set(obj, i, ((int)(encoding.yaml_get(text, nm))))
            } else if tag == 6 {
                var mp = rt_meta_get(obj, i)
                if mp != 0 {
                    meta_fillMap(mp, encoding.yaml_get(text, nm),
                                 rt_meta_field_elem(m, i), rt_meta_field_elem2(m, i))
                }
            } else if tag == 7 {
                var sp = rt_meta_get(obj, i)
                if sp != 0 {
                    meta_fillSet(sp, encoding.yaml_get(text, nm), rt_meta_field_elem(m, i))
                }
            } else if tag != 5 && tag != 8 {
                rt_meta_set(obj, i, encoding.yaml_get_int(text, nm, 0))
            }
        }
        i += 1
    }
    return true
}

/* 反射版 YAML 解码（嵌套对象用缩进子块，暂不填充） */
export function meta_decode_yaml(text: string, obj: any): bool {
    var p = ((int)obj)
    if p == 0 {
        return false
    }
    return meta_fillYaml(text, p)
}


/* ---------------------------------------------------------------- 公共入口 */

/* 反射版 JSON 编码：obj 必须是 @meta 标注类型的实例 */
export function json_encode_any(obj: any): string {
    return meta_encode_json(obj)
}

/* 反射版 JSON 解码：按字段名从 JSON 顶层填充 obj */
export function json_decode_into(text: string, obj: any): bool {
    return meta_decode_json(text, obj)
}

/* 反射版 YAML 编码 */
export function yaml_encode_any(obj: any): string {
    return meta_encode_yaml(obj)
}

/* 反射版 YAML 解码 */
export function yaml_decode_into(text: string, obj: any): bool {
    return meta_decode_yaml(text, obj)
}
