// 22 标准库 math_ext：整数与浮点数学工具


import "math"
import "core"

function main(): void {
    print("isEven(10) " + (string)math.is_even(10) + " isOdd(7) " + (string)math.is_odd(7))
    print("math.abs(-9) " + (string)math.abs_int(-9))
    print("math.gcd(48,18) " + (string)math.gcd(48, 18) + " math.lcm(6,8) " + (string)math.lcm(6, 8))
    print("math.ipow(2,10) " + (string)math.ipow(2, 10))
    print("clamp(15,0,10) " + (string)math.clamp_int(15, 0, 10))
    print("math.scale(50,0,100,0,10) " + (string)math.scale(50, 0, 100, 0, 10))
    print("roundTo(3.14159,2) " + (string)math.round_to(3.14159, 2))
    print("isPrime(97) " + (string)math.is_prime(97) + " isPrime(99) " + (string)math.is_prime(99))
    print("math.factorial(6) " + (string)math.factorial(6))
    print("math.fib(15) " + (string)math.fib(15))
    print("sqrtInt(99) " + (string)math.sqrt_int(99))
    print("isPerfectSquare(144) " + (string)math.is_perfect_square(144))
    print("math.hypot(3,4) " + (string)math.hypot(3.0, 4.0))
    print("digitSum(9875) " + (string)math.digit_sum(9875))
    print("digitCount(9875) " + (string)math.digit_count(9875))
    print("reverseInt(1230) " + (string)math.reverse_int(1230))
    print("math.near(1.0001,1.0) " + (string)math.near(1.0001, 1.0, 0.001))

    print("内置 math.sqrt " + (string)math.sqrt(2.0))
    print("内置 math.pow " + (string)math.pow(2.0, 8.0))
    print("内置 math.floor/math.ceil " + (string)math.floor(2.9) + "/" + (string)math.ceil(2.1))
    print("内置 math.abs/math.min/math.max " + (string)math.abs(-3) + " " + (string)math.min(2, 9) + " " +
          (string)math.max(2, 9))

    print("math 包 math.floor/math.ceil " + (string)math.floor(2.9) + "/" + (string)math.ceil(2.1) +
          " math.pow " + (string)math.pow(2.0, 8.0) + " math.round " + (string)math.round(2.5))

    var primes: Vector<int> = []
    for n in 2..=30 {
        if math.is_prime(n) {
            primes.add(n)
        }
    }
    print("2..30 素数 " + core.arr_join_ints(primes, ","))
}
