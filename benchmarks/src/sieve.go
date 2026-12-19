package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(10000000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	f := make([]byte, n+1)
	cnt := int64(0)
	sum := int64(0)
	for i := int64(2); i <= n; i++ {
		if f[i] == 0 {
			cnt++
			sum += i
			for j := i + i; j <= n; j += i {
				f[j] = 1
			}
		}
	}
	fmt.Printf("RESULT %d\n", cnt*1000000000000+sum)
}
