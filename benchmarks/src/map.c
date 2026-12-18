#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

/* 开放寻址哈希表（int64 键）：避免引入额外依赖，与 Go/YI 的哈希表语义一致 */
int main(int argc, char **argv) {
    int64_t n = 300000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t cap = 1;
    while (cap < n * 4) {
        cap = cap * 2;
    }
    int64_t *keys = (int64_t *)malloc(sizeof(int64_t) * (size_t)cap);
    int64_t *vals = (int64_t *)malloc(sizeof(int64_t) * (size_t)cap);
    if (keys == NULL || vals == NULL) {
        return 1;
    }
    for (int64_t i = 0; i < cap; i++) {
        keys[i] = -1;
    }
    int64_t len = 0;
    for (int64_t i = 0; i < n; i++) {
        int64_t h = (i * 31) & (cap - 1);
        while (keys[h] != -1) {
            h = (h + 1) & (cap - 1);
        }
        keys[h] = i;
        vals[h] = i * 3;
        len++;
    }
    int64_t sum = 0;
    for (int64_t i = 0; i < n; i++) {
        int64_t h = (i * 31) & (cap - 1);
        while (keys[h] != -1) {
            if (keys[h] == i) {
                sum += vals[h];
                break;
            }
            h = (h + 1) & (cap - 1);
        }
    }
    printf("RESULT %lld\n", (long long)(sum + len));
    free(keys);
    free(vals);
    return 0;
}
