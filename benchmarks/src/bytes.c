#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

/* 字节缓冲：逐字节写入 + 32 位小端读取，与 bytes.go / bytes.y 算法一致 */
int main(int argc, char **argv) {
    int64_t n = 6000000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    uint8_t *b = (uint8_t *)malloc((size_t)n);
    if (b == NULL) {
        return 1;
    }
    for (int64_t i = 0; i < n; i++) {
        b[i] = (uint8_t)((i * 7 + 3) & 255);
    }
    int64_t sum = 0;
    for (int64_t i = 0; i + 4 <= n; i += 4) {
        uint32_t v = (uint32_t)b[i] | ((uint32_t)b[i + 1] << 8) | ((uint32_t)b[i + 2] << 16) |
                     ((uint32_t)b[i + 3] << 24);
        sum += (int64_t)v;
    }
    printf("RESULT %lld\n", (long long)(sum + b[0] + b[n - 1]));
    free(b);
    return 0;
}
