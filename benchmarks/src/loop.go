package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(20000000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	acc := int64(0)
	for i := int64(0); i < n; i++ {
		acc = (acc + i*7 + 3) % 1000000007
	}
	fmt.Printf("RESULT %d\n", acc)
}
