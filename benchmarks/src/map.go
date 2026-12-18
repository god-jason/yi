package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(300000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	m := make(map[int64]int64, int(n))
	for i := int64(0); i < n; i++ {
		m[i] = i * 3
	}
	sum := int64(0)
	for i := int64(0); i < n; i++ {
		if v, ok := m[i]; ok {
			sum += v
		}
	}
	fmt.Printf("RESULT %d\n", sum+int64(len(m)))
}
