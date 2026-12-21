// 22 标准库 math_ext：整数与浮点数学工具
function main(): void {
    print("isEven(10) " + (string)is_even(10) + " isOdd(7) " + (string)is_odd(7))
    print("abs(-9) " + (string)abs_int(-9))
    print("gcd(48,18) " + (string)gcd(48, 18) + " lcm(6,8) " + (string)lcm(6, 8))
    print("ipow(2,10) " + (string)ipow(2, 10))
    print("clamp(15,0,10) " + (string)clamp_int(15, 0, 10))
    print("scale(50,0,100,0,10) " + (string)scale(50, 0, 100, 0, 10))
    print("roundTo(3.14159,2) " + (string)round_to(3.14159, 2))
    print("isPrime(97) " + (string)is_prime(97) + " isPrime(99) " + (string)is_prime(99))
    print("factorial(6) " + (string)factorial(6))
    print("fib(15) " + (string)fib(15))
    print("sqrtInt(99) " + (string)sqrt_int(99))
    print("isPerfectSquare(144) " + (string)is_perfect_square(144))
    print("hypot(3,4) " + (string)hypot(3.0, 4.0))
    print("digitSum(9875) " + (string)digit_sum(9875))
    print("digitCount(9875) " + (string)digit_count(9875))
    print("reverseInt(1230) " + (string)reverse_int(1230))
    print("near(1.0001,1.0) " + (string)near(1.0001, 1.0, 0.001))

    print("内置 sqrt " + (string)sqrt(2.0))
    print("内置 pow " + (string)pow(2.0, 8.0))
    print("内置 floor/ceil " + (string)floor(2.9) + "/" + (string)ceil(2.1))
    print("内置 abs/min/max " + (string)abs(-3) + " " + (string)min(2, 9) + " " +
          (string)max(2, 9))

    print("math 包 floor/ceil " + (string)floor(2.9) + "/" + (string)ceil(2.1) +
          " pow " + (string)pow(2.0, 8.0) + " round " + (string)round(2.5))

    var primes: Vector<int> = []
    for n in 2..=30 {
        if is_prime(n) {
            primes.add(n)
        }
    }
    print("2..30 素数 " + arr_join_ints(primes, ","))
}
