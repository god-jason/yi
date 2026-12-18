package main

import (
	"fmt"
	"os"
	"strconv"
)

func qsort2(a []int64, lo int64, hi int64) {
	if lo >= hi {
		return
	}
	p := a[(lo+hi)/2]
	i := lo
	j := hi
	for i <= j {
		for a[i] < p {
			i++
		}
		for a[j] > p {
			j--
		}
		if i <= j {
			a[i], a[j] = a[j], a[i]
			i++
			j--
		}
	}
	qsort2(a, lo, j)
	qsort2(a, i, hi)
}

func main() {
	n := int64(200000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	a := make([]int64, n)
	seed := int64(12345)
	for i := int64(0); i < n; i++ {
		seed = (seed*1103515245 + 12345) & 1073741823
		a[i] = seed % 1000000
	}
	qsort2(a, 0, n-1)
	sum := int64(0)
	for i := int64(0); i < n; i += 1000 {
		sum += a[i]
	}
	fmt.Printf("RESULT %d\n", sum+a[0]+a[n-1])
}
