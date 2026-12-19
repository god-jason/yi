// 字符串与集合
function main(): void {
    var name: string = "YI"
    var msg = "hello, " + name + "!"
    print(msg)
    print(msg.length)
    print(msg.contains("YI"), msg.startsWith("hello"), msg.endsWith("!"))
    print(msg.indexOf("lo"))
    print(msg.toUpperCase())
    print("  pad  ".trim())
    print(msg.substring(0, 5))
    print("a-b-c".split("-"))

    var nums: Vector<int> = [1, 2, 3]
    nums.add(4)
    print(nums.length, nums[0], nums[3])
    nums[1] = 20
    print(nums.contains(20), nums.indexOf(20))
    var total = 0
    for v in nums {
        total += v
    }
    print("sum", total)

    var ages: Map<string, int> = {"tom": 18, "jack": 20}
    ages["lucy"] = 22
    print(ages["tom"], ages["lucy"], ages.has("jack"), ages.size)
    ages.delete("tom")
    print(ages.has("tom"))
    var map_sum = 0
    for k, v in ages {
        map_sum += v
    }
    print("map sum", map_sum)

    var ids: Set<int> = Set.from([1, 2, 2, 3])
    print("set", ids.size, ids.has(2))

    var buf: Buffer = new Buffer()
    buf.writeUint8(0x12)
    buf.writeUint16(0x3456)
    print("buffer", buf.length, buf.getUint8(0), buf.getUint16(1))

    var anyv: any = 42
    print("any", anyv)
    print("num", Number.parseInt("128"), Number.toString(7))
    print("math", Math.abs(-9), Math.max(3, 8), Math.min(3, 8))
}
