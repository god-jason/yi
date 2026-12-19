// 10 映射与集合：Map<K,V> / Set<T> 的增删改查与遍历
function main(): void {
    var price = new Map<string, int>()
    price.set("苹果", 5)
    price.set("香蕉", 3)
    price.set("橙子", 4)
    price.set("苹果", 6)
    print("条目 " + (string)price.size())
    print("苹果 " + (string)price["苹果"])
    print("有香蕉 " + (string)price.has("香蕉"))
    print("有西瓜 " + (string)price.has("西瓜"))
    price.delete("香蕉")
    print("删除后 " + (string)price.size())

    for k in price.keys() {
        print("  " + k + " = " + (string)price[k])
    }
    for v in price.values() {
        print("  值 " + (string)v)
    }
    for k, v in price {
        print("  键值 " + k + "->" + (string)v)
    }

    var tags = new Set<string>()
    tags.add("红")
    tags.add("绿")
    tags.add("红")
    print("集合大小 " + (string)tags.size())
    print("有红 " + (string)tags.has("红"))
    tags.remove("绿")
    print("移除后 " + (string)tags.size())
    for t in tags {
        print("  标签 " + t)
    }
    for t in tags.values() {
        print("  值 " + t)
    }

    // 数字键
    var counts = new Map<int, int>()
    for w in [1, 2, 2, 3, 3, 3] {
        if counts.has(w) {
            counts.set(w, counts[w] + 1)
        } else {
            counts.set(w, 1)
        }
    }
    for k in counts.keys() {
        print("  数字 " + (string)k + " 出现 " + (string)counts[k] + " 次")
    }
}
