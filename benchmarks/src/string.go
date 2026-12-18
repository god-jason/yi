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
	acc := int64(0)
	for i := int64(0); i < n; i++ {
		s := "item-" + strconv.FormatInt(i, 10)
		acc += int64(len(s)) + int64(s[0])
	}
	fmt.Printf("RESULT %d\n", acc)
}
