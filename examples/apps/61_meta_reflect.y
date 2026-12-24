// 61 注解 @meta + 反射：自动生成类型说明，并用元数据驱动 JSON / YAML 编解码


import "reflect"

@meta
class User {
    var id: int = 0
    var name: string = ""
    var score: float64 = 0.0
    var active: bool = false
    var tags: Vector<string> = []
}

@meta
class Project {
    var title: string = ""
    var stars: int = 0
    var owner: User
}

/* Map / Set 字段：JSON 里分别是对象与数组，YAML 里是行内 JSON 语法 */
@meta
class Env {
    var name: string = ""
    var tags: Set<string> = new Set<string>()
    var limits: Map<string, int> = new Map<string, int>()
    var flags: Map<string, bool> = new Map<string, bool>()
}

/* 没有 @meta 的类型：反射查不到元数据 */
class Plain {
    var x: int = 1
}

function main(): int {
    var u = new User()
    u.id = 7
    u.name = "yi"
    u.score = 9.5
    u.active = true
    u.tags.push("lang")
    u.tags.push("compiler")

    print("has " + (string)reflect.meta_has(u))
    print("type " + reflect.meta_type_name(u))
    print("desc " + reflect.meta_describe(u))
    print("fields " + (string)reflect.meta_field_count(u))
    print("field0 " + reflect.meta_field_name(u, 0) + " tag " + (string)reflect.meta_field_tag(u, 0))

    print("json " + reflect.json_encode_any(u))
    print("yaml " + reflect.yaml_encode_any(u))

    /* 嵌套 @meta 对象 */
    var p = new Project()
    p.title = "yilang"
    p.stars = 12
    p.owner = u
    print("nested " + reflect.json_encode_any(p))

    /* 按字段名反射读写 */
    print("get " + reflect.meta_get_str(u, "name") + " " + (string)reflect.meta_get_int(u, "id"))
    reflect.meta_set_str(u, "name", "YI")
    reflect.meta_set_int(u, "id", 8)
    print("set " + reflect.meta_get_str(u, "name") + " " + (string)reflect.meta_get_int(u, "id"))

    /* JSON 解码：标量 + 嵌套对象（嵌套要求字段对象已存在） */
    var u2 = new User()
    reflect.json_decode_into("{\"id\":42,\"name\":\"abc\",\"score\":1.25,\"active\":true}", u2)
    print("decode " + (string)u2.id + " " + u2.name + " " + (string)u2.score + " " + (string)u2.active)

    var p2 = new Project()
    p2.owner = new User()
    reflect.json_decode_into("{\"title\":\"demo\",\"stars\":3,\"owner\":{\"id\":5,\"name\":\"zed\"}}", p2)
    print("decode2 " + p2.title + " " + (string)p2.stars + " " + (string)p2.owner.id + " " + p2.owner.name)

    /* YAML 解码（扁平对象） */
    var u3 = new User()
    reflect.yaml_decode_into("id: 77\nname: yaml-user\nactive: true\n", u3)
    print("yamlDec " + (string)u3.id + " " + u3.name + " " + (string)u3.active)

    /* Map / Set 字段编解码 */
    var env = new Env()
    env.name = "prod"
    env.tags.push("web")
    env.tags.push("edge")
    env.limits["cpu"] = 4
    env.limits["mem"] = 16
    env.flags["debug"] = true
    env.flags["trace"] = false
    print("mapdesc " + reflect.meta_describe(env))
    var ejs = reflect.json_encode_any(env)
    print("mapjson " + ejs)
    print("mapyaml " + reflect.yaml_encode_any(env))

    var env2 = new Env()
    reflect.json_decode_into(ejs, env2)
    print("mapdec " + env2.name + " tags " + (string)env2.tags.size() + " has " +
          (string)env2.tags.has("web") + " cpu " + (string)env2.limits["cpu"] +
          " debug " + (string)env2.flags["debug"])
    /* 增量更新：出现的键被覆盖，未出现的保留 */
    reflect.json_decode_into("{\"limits\":{\"cpu\":8},\"tags\":[\"a\"]}", env2)
    print("patch cpu " + (string)env2.limits["cpu"] + " mem " + (string)env2.limits["mem"] +
          " tags " + (string)env2.tags.size())

    var env3 = new Env()
    reflect.yaml_decode_into(reflect.yaml_encode_any(env), env3)
    print("mapyamlDec " + (string)env3.limits["cpu"] + " " + (string)env3.tags.size())

    /* 未标注 @meta：说明与编码都退化为占位 */
    var pl = new Plain()
    print("plain " + reflect.meta_describe(pl) + " " + reflect.json_encode_any(pl))
    return 0
}
