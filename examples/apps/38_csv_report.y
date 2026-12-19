// 38 CSV 报表：解析、汇总、格式化输出与写文件
class Row {
    var name: string = ""
    var dept: string = ""
    var salary: int = 0

    init(name: string, dept: string, salary: int) {
        this.name = name
        this.dept = dept
        this.salary = salary
    }

    text(): string {
        return this.name + "," + this.dept + "," + (string)this.salary
    }
}

function parseRow(line: string): Row {
    var cells = line.split(",")
    var name = ""
    var dept = ""
    var salary = 0
    if cells.length > 0 {
        name = cells[0]
    }
    if cells.length > 1 {
        dept = cells[1]
    }
    if cells.length > 2 {
        salary = Number.parseInt(cells[2])
    }
    return new Row(name, dept, salary)
}

function main(): void {
    var csv = "张三,研发,18000\n李四,销售,12000\n王五,研发,22000\n赵六,销售,9000\n孙七,财务,15000"
    var rows: Vector<Row> = []
    for line in csv.split("\n") {
        if line.trim().length > 0 {
            rows.add(parseRow(line))
        }
    }
    print("行数 " + (string)rows.length)

    var total = 0
    for r in rows {
        print("  " + str_padRight(r.name, 6, " ") + str_padRight(r.dept, 6, " ") +
              str_padLeft((string)r.salary, 7, " "))
        total += r.salary
    }
    print("薪资合计 " + (string)total)
    print("平均 " + (string)(total / rows.length))

    // 按部门汇总
    var byDept = new Map<string, int>()
    var countDept = new Map<string, int>()
    for r in rows {
        if byDept.has(r.dept) {
            byDept.set(r.dept, byDept[r.dept] + r.salary)
            countDept.set(r.dept, countDept[r.dept] + 1)
        } else {
            byDept.set(r.dept, r.salary)
            countDept.set(r.dept, 1)
        }
    }
    print("部门汇总")
    for d in byDept.keys() {
        print("  " + d + " 人数 " + (string)countDept[d] + " 合计 " + (string)byDept[d])
    }

    // 最高薪资
    var best = rows[0]
    for r in rows {
        if r.salary > best.salary {
            best = r
        }
    }
    print("最高 " + best.name + " " + (string)best.salary)

    // 写回报表
    var out = "姓名,部门,薪资\n"
    for r in rows {
        out = out + r.text() + "\n"
    }
    var path = "examples/build/tmp/report.csv"
    file_ensureDir_sync("examples/build/tmp")
    file_writeText_sync(path, out)
    print("写文件行数 " + (string)file_lineCount_sync(path))
    print("文件里含研发 " + (string)(file_readOr_sync(path, "").contains("研发")))
}
