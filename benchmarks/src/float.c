#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <math.h>

/* 浮点计算：sqrt + 乘加 + 截断，与 float.go / float.y 算法一致 */
int main(int argc, char **argv) {
    int64_t n = 4000000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    double sum = 0.0;
    int64_t acc = 0;
    for (int64_t i = 0; i < n; i++) {
        double x = (double)i * 0.5 + 0.25;
        double r = sqrt(x) * 1.5 + x * 0.125;
        sum += r;
        acc = (acc + (int64_t)(r * 1000.0)) % 1000000007;
    }
    acc = (acc + (int64_t)(sum / 1000.0)) % 1000000007;
    printf("RESULT %lld\n", (long long)acc);
    return 0;
}
