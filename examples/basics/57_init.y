// 57 init：可重复定义，按声明顺序在 main 之前执行
var g_trace: string = ""
var g_sum: int = 0
var g_nums: Vector<int> = [10, 20]

function addTo(n: int): void {
    g_sum += n
}

function init(): void {
    g_trace = g_trace + "A"
    addTo(1)
    print("init A")
}

function init(): void {
    g_trace = g_trace + "B"
    addTo(2)
    g_nums.add(30)
    print("init B")
}

function init(): void {
    g_trace = g_trace + "C"
    addTo(3)
    print("init C")
}

function main(): void {
    print("main trace " + g_trace + " sum " + (string)g_sum)
    print("nums " + (string)g_nums[0] + "," + (string)g_nums[1] + "," + (string)g_nums[2])
    print("init 已全部执行完毕")
}
