package main

import (
	"fmt"
	"os"
	"strconv"
)

func main() {
	n := int64(6000000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	b := make([]byte, n)
	for i := int64(0); i < n; i++ {
		b[i] = byte((i*7 + 3) & 255)
	}
	sum := int64(0)
	for i := int64(0); i+4 <= n; i += 4 {
		v := uint32(b[i]) | uint32(b[i+1])<<8 | uint32(b[i+2])<<16 | uint32(b[i+3])<<24
		sum += int64(v)
	}
	fmt.Printf("RESULT %d\n", sum+int64(b[0])+int64(b[n-1]))
}
