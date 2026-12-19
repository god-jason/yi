package main

import (
	"fmt"
	"os"
	"strconv"
)

// 对象分配 + 接口派发，与 obj.c / obj.y 算法一致
type Shape interface {
	Area() int64
}

type Rect struct{ W, H int64 }

func (r *Rect) Area() int64 { return r.W * r.H }

type Tri struct{ W, H int64 }

func (t *Tri) Area() int64 { return t.W * t.H / 2 }

type Sq struct{ Side int64 }

func (s *Sq) Area() int64 { return s.Side * s.Side }

func main() {
	n := int64(1000000)
	if len(os.Args) > 1 {
		v, err := strconv.ParseInt(os.Args[1], 10, 64)
		if err == nil {
			n = v
		}
	}
	acc := int64(0)
	for i := int64(0); i < n; i++ {
		var s Shape
		switch i % 3 {
		case 0:
			s = &Rect{i%97 + 1, i%89 + 2}
		case 1:
			s = &Tri{i%83 + 1, i%79 + 2}
		default:
			s = &Sq{i%71 + 3}
		}
		acc += s.Area()
	}
	fmt.Printf("RESULT %d\n", acc)
}
