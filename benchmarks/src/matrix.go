package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(180)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	total := n * n
	a := make([]int64, total)
	b := make([]int64, total)
	c := make([]int64, total)
	for i := int64(0); i < total; i++ {
		a[i] = (i*7 + 3) % 97
		b[i] = (i*13 + 5) % 89
	}
	for i := int64(0); i < n; i++ {
		for j := int64(0); j < n; j++ {
			s := int64(0)
			for k := int64(0); k < n; k++ {
				s += a[i*n+k] * b[k*n+j]
			}
			c[i*n+j] = s
		}
	}
	acc := int64(0)
	for i := int64(0); i < n; i++ {
		acc += c[i*n+i] + c[i]
	}
	fmt.Printf("RESULT %d\n", acc)
}
