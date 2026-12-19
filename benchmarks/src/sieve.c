#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

/* 埃氏筛：字节标记表 + 素数计数与求和，与 sieve.go / sieve.y 算法一致 */
int main(int argc, char **argv) {
    int64_t n = 10000000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    uint8_t *f = (uint8_t *)calloc((size_t)n + 1, 1);
    if (f == NULL) {
        return 1;
    }
    int64_t cnt = 0;
    int64_t sum = 0;
    for (int64_t i = 2; i <= n; i++) {
        if (f[i] == 0) {
            cnt++;
            sum += i;
            for (int64_t j = i + i; j <= n; j += i) {
                f[j] = 1;
            }
        }
    }
    printf("RESULT %lld\n", (long long)(cnt * 1000000000000LL + sum));
    free(f);
    return 0;
}
