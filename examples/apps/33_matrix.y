// 33 矩阵：构造、转置、乘法、单位阵与打印


import "core"

class Matrix {
    var rows: int = 0
    var cols: int = 0
    var data: Vector<int> = []

    init(rows: int, cols: int) {
        this.rows = rows
        this.cols = cols
        this.data = []
        var n = rows * cols
        var i = 0
        while i < n {
            this.data.push(0)
            i += 1
        }
    }

    get(r: int, c: int): int {
        return this.data[r * this.cols + c]
    }

    set(r: int, c: int, v: int) {
        this.data[r * this.cols + c] = v
    }

    static identity(n: int): Matrix {
        var m = new Matrix(n, n)
        var i = 0
        while i < n {
            m.set(i, i, 1)
            i += 1
        }
        return m
    }

    transpose(): Matrix {
        var t = new Matrix(this.cols, this.rows)
        var r = 0
        while r < this.rows {
            var c = 0
            while c < this.cols {
                t.set(c, r, this.get(r, c))
                c += 1
            }
            r += 1
        }
        return t
    }

    multiply(o: Matrix): Matrix {
        var out = new Matrix(this.rows, o.cols)
        var r = 0
        while r < this.rows {
            var c = 0
            while c < o.cols {
                var sum = 0
                var k = 0
                while k < this.cols {
                    sum += this.get(r, k) * o.get(k, c)
                    k += 1
                }
                out.set(r, c, sum)
                c += 1
            }
            r += 1
        }
        return out
    }

    trace(): int {
        var n = this.rows
        if this.cols < n {
            n = this.cols
        }
        var s = 0
        var i = 0
        while i < n {
            s += this.get(i, i)
            i += 1
        }
        return s
    }

    printGrid(label: string) {
        print(label + " " + (string)this.rows + "x" + (string)this.cols)
        var r = 0
        while r < this.rows {
            var line = "  "
            var c = 0
            while c < this.cols {
                line = line + core.str_pad_left((string)this.get(r, c), 4, " ")
                c += 1
            }
            print(line)
            r += 1
        }
    }
}

function main() {
    var a = new Matrix(2, 3)
    var v = 1
    for var r = 0; r < 2; r += 1 {
        for var c = 0; c < 3; c += 1 {
            a.set(r, c, v)
            v += 1
        }
    }
    a.printGrid("A")

    var at = a.transpose()
    at.printGrid("A^T")

    var b = new Matrix(3, 2)
    b.set(0, 0, 7)
    b.set(0, 1, 8)
    b.set(1, 0, 9)
    b.set(1, 1, 10)
    b.set(2, 0, 11)
    b.set(2, 1, 12)
    b.printGrid("B")

    var prod = a.multiply(b)
    prod.printGrid("A*B")
    print("trace(A*B) " + (string)prod.trace())

    var id = Matrix.identity(3)
    var pa = a.multiply(id)
    pa.printGrid("A*I")
}
