// 19 嵌套集合：数组套映射、映射套数组、集合去重与统计
class Student {
    var name: string = ""
    var scores: Map<string, int> = nil

    init(name: string) {
        this.name = name
        this.scores = new Map<string, int>()
    }

    addScore(subject: string, score: int): void {
        this.scores.set(subject, score)
    }

    average(): float {
        if this.scores.size() == 0 {
            return 0.0
        }
        var total = 0
        for k in this.scores.keys() {
            total += this.scores[k]
        }
        return (float)total / (float)this.scores.size()
    }

    best(): string {
        var bestName = ""
        var bestScore = -1
        for k in this.scores.keys() {
            if this.scores[k] > bestScore {
                bestScore = this.scores[k]
                bestName = k
            }
        }
        return bestName
    }
}

function main(): void {
    var s1 = new Student("甲")
    s1.addScore("数学", 95)
    s1.addScore("语文", 88)
    s1.addScore("英语", 92)

    var s2 = new Student("乙")
    s2.addScore("数学", 72)
    s2.addScore("语文", 91)
    s2.addScore("英语", 80)

    var all: Vector<Student> = [s1, s2]
    for s in all {
        print(s.name + " 平均 " + (string)s.average() + " 最强 " + s.best())
    }

    // 科目 -> 分数数组
    var bySubject = new Map<string, Vector<int>>()
    for k in ["数学", "语文", "英语"] {
        bySubject.set(k, [])
    }
    for s in all {
        for k in s.scores.keys() {
            bySubject[k].add(s.scores[k])
        }
    }
    for k in bySubject.keys() {
        var xs = bySubject[k]
        var sum = 0
        for v in xs {
            sum += v
        }
        print("科目 " + k + " 人数 " + (string)xs.length + " 合计 " + (string)sum)
    }

    // 集合去重
    var words = new Set<string>()
    for w in ["红", "蓝", "红", "绿", "蓝"] {
        words.add(w)
    }
    print("去重后 " + (string)words.size() + " 种")
    var joined = ""
    for w in words {
        joined = joined + w
    }
    print("集合内容 " + joined)
}
