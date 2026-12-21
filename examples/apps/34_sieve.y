// 34 埃氏筛：素数表与区间统计


import "core"

function sieve(limit: int): Vector<int> {
    var marks: Vector<bool> = []
    var i = 0
    while i <= limit {
        marks.add(true)
        i += 1
    }
    marks[0] = false
    if limit >= 1 {
        marks[1] = false
    }
    var p = 2
    while p * p <= limit {
        if marks[p] {
            var q = p * p
            while q <= limit {
                marks[q] = false
                q += p
            }
        }
        p += 1
    }
    var out: Vector<int> = []
    i = 0
    while i <= limit {
        if marks[i] {
            out.add(i)
        }
        i += 1
    }
    return out
}

function main(): void {
    var limit = 100
    var primes = sieve(limit)
    print("不超过 " + (string)limit + " 的素数个数 " + (string)primes.length)
    print("前 10 个 " + core.arr_join_ints(core.arr_slice(primes, 0, 10), ","))
    print("后 5 个 " + core.arr_join_ints(core.arr_slice(primes, primes.length - 5, 5), ","))
    print("素数之和 " + (string)core.arr_sum(primes))

    var twin = 0
    var i = 1
    while i < primes.length {
        if primes[i] - primes[i - 1] == 2 {
            twin += 1
        }
        i += 1
    }
    print("孪生素数对 " + (string)twin)

    var big = sieve(1000)
    print("1000 以内 " + (string)big.length + " 个素数")
    print("最大素数 " + (string)big[big.length - 1])
}
