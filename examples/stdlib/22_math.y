// 22 标准库 math_ext：整数与浮点数学工具
function main(): void {
    print("isEven(10) " + (string)math_isEven(10) + " isOdd(7) " + (string)math_isOdd(7))
    print("abs(-9) " + (string)math_absInt(-9))
    print("gcd(48,18) " + (string)math_gcd(48, 18) + " lcm(6,8) " + (string)math_lcm(6, 8))
    print("ipow(2,10) " + (string)math_ipow(2, 10))
    print("clamp(15,0,10) " + (string)math_clampInt(15, 0, 10))
    print("scale(50,0,100,0,10) " + (string)math_scale(50, 0, 100, 0, 10))
    print("roundTo(3.14159,2) " + (string)math_roundTo(3.14159, 2))
    print("isPrime(97) " + (string)math_isPrime(97) + " isPrime(99) " + (string)math_isPrime(99))
    print("factorial(6) " + (string)math_factorial(6))
    print("fib(15) " + (string)math_fib(15))
    print("sqrtInt(99) " + (string)math_sqrtInt(99))
    print("isPerfectSquare(144) " + (string)math_isPerfectSquare(144))
    print("hypot(3,4) " + (string)math_hypot(3.0, 4.0))
    print("digitSum(9875) " + (string)math_digitSum(9875))
    print("digitCount(9875) " + (string)math_digitCount(9875))
    print("reverseInt(1230) " + (string)math_reverseInt(1230))
    print("near(1.0001,1.0) " + (string)math_near(1.0001, 1.0, 0.001))

    print("内置 sqrt " + (string)Math.sqrt(2.0))
    print("内置 pow " + (string)Math.pow(2.0, 8.0))
    print("内置 floor/ceil " + (string)Math.floor(2.9) + "/" + (string)Math.ceil(2.1))
    print("内置 abs/min/max " + (string)Math.abs(-3) + " " + (string)Math.min(2, 9) + " " +
          (string)Math.max(2, 9))

    var primes: Vector<int> = []
    for n in 2..=30 {
        if math_isPrime(n) {
            primes.add(n)
        }
    }
    print("2..30 素数 " + arr_joinInts(primes, ","))
}
