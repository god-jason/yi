package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(200000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	m := make(map[string]int64, int(n))
	for i := int64(0); i < n; i++ {
		m["k"+strconv.FormatInt(i, 10)] = i * 3
	}
	sum := int64(0)
	for i := int64(0); i < n; i++ {
		if v, ok := m["k"+strconv.FormatInt(i, 10)]; ok {
			sum += v
		}
	}
	fmt.Printf("RESULT %d\n", sum+int64(len(m)))
}
