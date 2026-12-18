package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(2000000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	a := make([]int64, 0, n)
	for i := int64(0); i < n; i++ {
		a = append(a, i*2)
	}
	sum := int64(0)
	for i := int64(0); i < n; i++ {
		if i%13 == 0 {
			sum += a[i]
		}
	}
	for j := int64(0); j < n; j++ {
		k := (j * 2654435761) % n
		a[k] = a[k] + 1
	}
	fmt.Printf("RESULT %d\n", sum+a[0]+a[n-1])
}
