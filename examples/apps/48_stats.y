// 48 统计：均值、中位数、众数、方差、标准差、分位数


import "core"
import "math"

class Stats {
    var xs: Vector<int> = []

    init(xs: Vector<int>) {
        this.xs = core.arr_sorted_ints(xs)
    }

    count(): int {
        return this.xs.length
    }

    sum(): int {
        return core.arr_sum(this.xs)
    }

    mean(): float64 {
        if this.xs.length == 0 {
            return 0.0
        }
        return (float64)core.arr_sum(this.xs) / (float64)this.xs.length
    }

    median(): float64 {
        var n = this.xs.length
        if n == 0 {
            return 0.0
        }
        if n % 2 == 1 {
            return (float64)this.xs[n / 2]
        }
        return ((float64)this.xs[n / 2 - 1] + (float64)this.xs[n / 2]) / 2.0
    }

    mode(): int {
        var counts = new Map<int, int>()
        for v in this.xs {
            if counts.has(v) {
                counts.set(v, counts[v] + 1)
            } else {
                counts.set(v, 1)
            }
        }
        var best = 0
        var bestCount = -1
        for k in counts.keys() {
            if counts[k] > bestCount {
                bestCount = counts[k]
                best = k
            }
        }
        return best
    }

    variance(): float64 {
        var m = this.mean()
        var total = 0.0
        for v in this.xs {
            var d = (float64)v - m
            total += d * d
        }
        if this.xs.length == 0 {
            return 0.0
        }
        return total / (float64)this.xs.length
    }

    stddev(): float64 {
        return math.sqrt(this.variance())
    }

    percentile(p: int): float64 {
        if this.xs.length == 0 {
            return 0.0
        }
        var idx = p * (this.xs.length - 1) / 100
        return (float64)this.xs[idx]
    }

    range(): int {
        if this.xs.length == 0 {
            return 0
        }
        return this.xs[this.xs.length - 1] - this.xs[0]
    }
}

function main() {
    var s = new Stats([7, 3, 9, 3, 12, 5, 8, 3, 15, 6])
    print("样本 " + core.arr_join_ints(s.xs, ","))
    print("个数 " + (string)s.count())
    print("合计 " + (string)s.sum())
    print("均值 " + (string)math.round_to(s.mean(), 3))
    print("中位数 " + (string)s.median())
    print("众数 " + (string)s.mode())
    print("极差 " + (string)s.range())
    print("方差 " + (string)math.round_to(s.variance(), 3))
    print("标准差 " + (string)math.round_to(s.stddev(), 3))
    print("P25 " + (string)s.percentile(25) + " P50 " + (string)s.percentile(50) +
          " P90 " + (string)s.percentile(90))

    var even = new Stats([1, 2, 3, 4])
    print("偶数个样本中位数 " + (string)even.median())

    var empty = new Stats([])
    print("空样本均值 " + (string)empty.mean() + " 众数 " + (string)empty.mode())
}
