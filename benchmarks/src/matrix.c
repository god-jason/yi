#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

/* 矩阵乘法 N×N（扁平一维数组），与 matrix.go / matrix.y 算法一致 */
int main(int argc, char **argv) {
    int64_t n = 180;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t total = n * n;
    int64_t *a = (int64_t *)malloc(sizeof(int64_t) * (size_t)total);
    int64_t *b = (int64_t *)malloc(sizeof(int64_t) * (size_t)total);
    int64_t *c = (int64_t *)malloc(sizeof(int64_t) * (size_t)total);
    if (a == NULL || b == NULL || c == NULL) {
        return 1;
    }
    for (int64_t i = 0; i < total; i++) {
        a[i] = (i * 7 + 3) % 97;
        b[i] = (i * 13 + 5) % 89;
        c[i] = 0;
    }
    for (int64_t i = 0; i < n; i++) {
        for (int64_t j = 0; j < n; j++) {
            int64_t s = 0;
            for (int64_t k = 0; k < n; k++) {
                s += a[i * n + k] * b[k * n + j];
            }
            c[i * n + j] = s;
        }
    }
    int64_t acc = 0;
    for (int64_t i = 0; i < n; i++) {
        acc += c[i * n + i] + c[i];
    }
    printf("RESULT %lld\n", (long long)acc);
    free(a);
    free(b);
    free(c);
    return 0;
}
