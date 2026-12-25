// 09 数组：字面量、下标、遍历、增删查、嵌套
function main() {
    var xs: Vector<int> = [3, 1, 4, 1, 5, 9]
    print("长度 " + (string)xs.length)
    print("首尾 " + (string)xs[0] + " " + (string)xs[xs.length - 1])

    var total = 0
    for v in xs {
        total += v
    }
    print("合计 " + (string)total)

    xs.push(2)
    print("追加后 " + (string)xs.length)
    xs.set(0, 33)
    print("改首项 " + (string)xs[0])
    xs.insert(1, 77)
    print("插入后 " + (string)xs.length)
    xs.remove(1)
    print("删除后 " + (string)xs.length)
    print("包含 5 " + (string)xs.contains(5))
    print("54 的下标 " + (string)xs.indexOf(54))

    var names: Vector<string> = ["甲", "乙", "丙"]
    for n in names {
        print("名字 " + n)
    }

    // 二维：数组的数组
    var grid: Vector<Vector<int>> = []
    for var r = 0; r < 3; r += 1 {
        var row: Vector<int> = []
        for var c = 0; c < 3; c += 1 {
            row.push(r * 4 + c)
        }
        grid.push(row)
    }
    print("矩阵 " + (string)grid.length + "x" + (string)grid[0].length)
    for row in grid {
        var line = ""
        for v in row {
            line = line + (string)v + "\t"
        }
        print(line)
    }

    // 清空
    xs.clear()
    print("清空 " + (string)xs.length)
}
