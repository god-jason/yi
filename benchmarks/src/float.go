package main

import (
	"fmt"
	"math"
	"os"
	"strconv"
)

func main() {
	n := int64(4000000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	sum := 0.0
	acc := int64(0)
	for i := int64(0); i < n; i++ {
		x := float64(i)*0.5 + 0.25
		r := math.Sqrt(x)*1.5 + x*0.125
		sum += r
		acc = (acc + int64(r*1000.0)) % 1000000007
	}
	acc = (acc + int64(sum/1000.0)) % 1000000007
	fmt.Printf("RESULT %d\n", acc)
}
