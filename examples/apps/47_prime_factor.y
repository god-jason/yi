// 47 质因数分解：试除、指数形式、约数与欧拉函数


import "core"

function factorize(n: int): Map<int, int> {
    var out = new Map<int, int>()
    var v = n
    var p = 2
    while p * p <= v {
        while v % p == 0 {
            if out.has(p) {
                out.set(p, out[p] + 1)
            } else {
                out.set(p, 1)
            }
            v = v / p
        }
        p += 1
    }
    if v > 1 {
        if out.has(v) {
            out.set(v, out[v] + 1)
        } else {
            out.set(v, 1)
        }
    }
    return out
}

function factorText(n: int): string {
    var f = factorize(n)
    var keys = core.arr_sorted_ints(f.keys())
    var parts: Vector<string> = []
    for k in keys {
        var e = f[k]
        if e == 1 {
            parts.add((string)k)
        } else {
            parts.add((string)k + "^" + (string)e)
        }
    }
    return core.str_join(parts, " * ")
}

function divisorCount(n: int): int {
    var f = factorize(n)
    var c = 1
    for k in f.keys() {
        c *= f[k] + 1
    }
    return c
}

function divisorSum(n: int): int {
    var f = factorize(n)
    var s = 1
    for p in f.keys() {
        var e = f[p]
        var term = 1
        var power = 1
        var i = 0
        while i <= e {
            power = power * p
            term += power
            i += 1
        }
        s *= term
    }
    return s
}

function eulerPhi(n: int): int {
    var f = factorize(n)
    var r = n
    for p in f.keys() {
        r = r / p * (p - 1)
    }
    return r
}

function main(): void {
    var nums: int[] = [12, 97, 100, 360, 1024, 999, 2310]
    for n in nums {
        print(core.str_pad_left((string)n, 5, " ") + " = " + factorText(n))
        print("      约数个数 " + (string)divisorCount(n) +
              " 约数和 " + (string)divisorSum(n) +
              " 欧拉函数 " + (string)eulerPhi(n))
    }

    print("完全数检测（小于 10000）")
    var i = 2
    while i < 10000 {
        if divisorSum(i) - i == i {
            print("  " + (string)i + " = " + factorText(i))
        }
        i += 1
    }

    print("1 到 10 的欧拉函数 " + (string)eulerPhi(1) + "," + (string)eulerPhi(2) + "," +
          (string)eulerPhi(3) + "," + (string)eulerPhi(4) + "," + (string)eulerPhi(10))
}
