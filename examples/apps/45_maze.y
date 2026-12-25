// 45 迷宫寻路：二维网格 BFS，输出最短路径长度


import "core"

class Point {
    var x: int = 0
    var y: int = 0

    init(x: int, y: int) {
        this.x = x
        this.y = y
    }
}

class Maze {
    var rows: int = 0
    var cols: int = 0
    var cells: Vector<int> = []

    init(rows: int, cols: int) {
        this.rows = rows
        this.cols = cols
        this.cells = core.arr_fill(rows * cols, 0)
    }

    setWall(r: int, c: int) {
        this.cells[r * this.cols + c] = 1
    }

    isWall(r: int, c: int): bool {
        if r < 0 || c < 0 || r >= this.rows || c >= this.cols {
            return true
        }
        return this.cells[r * this.cols + c] == 1
    }

    /* BFS：返回最短步数，不可达返回 -1 */
    shortest(sr: int, sc: int, tr: int, tc: int): int {
        var dist = core.arr_fill(this.rows * this.cols, -1)
        var queue: Vector<Point> = []
        queue.push(new Point(sr, sc))
        dist[sr * this.cols + sc] = 0
        var head = 0
        while head < queue.length {
            var cur = queue[head]
            head += 1
            var base = dist[cur.x * this.cols + cur.y]
            if cur.x == tr && cur.y == tc {
                return base
            }
            var dirs: Point[] = [new Point(-1, 0), new Point(1, 0),
                                      new Point(0, -1), new Point(0, 1)]
            for d in dirs {
                var nr = cur.x + d.x
                var nc = cur.y + d.y
                if this.isWall(nr, nc) {
                    continue
                }
                if dist[nr * this.cols + nc] >= 0 {
                    continue
                }
                dist[nr * this.cols + nc] = base + 1
                queue.push(new Point(nr, nc))
            }
        }
        return -1
    }

    draw(start: Point, goal: Point) {
        var r = 0
        while r < this.rows {
            var line = ""
            var c = 0
            while c < this.cols {
                if this.isWall(r, c) {
                    line = line + "#"
                } else if r == start.x && c == start.y {
                    line = line + "S"
                } else if r == goal.x && c == goal.y {
                    line = line + "G"
                } else {
                    line = line + "."
                }
                c += 1
            }
            print(line)
            r += 1
        }
    }
}

function main() {
    var m = new Maze(6, 8)
    // 竖墙与横墙，留出通道
    for var r = 0; r < 6; r += 1 {
        if r != 4 {
            m.setWall(r, 3)
        }
    }
    for var c = 4; c < 8; c += 1 {
        m.setWall(2, c)
    }
    m.setWall(3, 6)
    m.setWall(4, 6)

    var start = new Point(0, 0)
    var goal = new Point(5, 7)
    m.draw(start, goal)

    var steps = m.shortest(start.x, start.y, goal.x, goal.y)
    print("最短步数 " + (string)steps)

    // 被完全封住的格子
    var walled = new Maze(3, 3)
    walled.setWall(0, 1)
    walled.setWall(1, 1)
    walled.setWall(2, 1)
    print("不可达 " + (string)walled.shortest(0, 0, 0, 2))
}
