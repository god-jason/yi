#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

/* 字符串键哈希表（FNV-1a + 开放寻址），与 hashstr.go / hashstr.y 算法一致 */
static uint64_t fnv1a(const char *s) {
    uint64_t h = 1469598103934665603ULL;
    while (*s) {
        h ^= (uint64_t)(unsigned char)*s++;
        h *= 1099511628211ULL;
    }
    return h;
}

int main(int argc, char **argv) {
    int64_t n = 200000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t cap = 1;
    while (cap < n * 4) {
        cap = cap * 2;
    }
    char **keys = (char **)calloc((size_t)cap, sizeof(char *));
    int64_t *vals = (int64_t *)calloc((size_t)cap, sizeof(int64_t));
    if (keys == NULL || vals == NULL) {
        return 1;
    }
    char buf[32];
    int64_t len = 0;
    for (int64_t i = 0; i < n; i++) {
        snprintf(buf, sizeof(buf), "k%lld", (long long)i);
        uint64_t h = fnv1a(buf) & (uint64_t)(cap - 1);
        while (keys[h] != NULL) {
            h = (h + 1) & (uint64_t)(cap - 1);
        }
        keys[h] = strdup(buf);
        vals[h] = i * 3;
        len++;
    }
    int64_t sum = 0;
    for (int64_t i = 0; i < n; i++) {
        snprintf(buf, sizeof(buf), "k%lld", (long long)i);
        uint64_t h = fnv1a(buf) & (uint64_t)(cap - 1);
        while (keys[h] != NULL) {
            if (strcmp(keys[h], buf) == 0) {
                sum += vals[h];
                break;
            }
            h = (h + 1) & (uint64_t)(cap - 1);
        }
    }
    printf("RESULT %lld\n", (long long)(sum + len));
    for (int64_t i = 0; i < cap; i++) {
        free(keys[i]);
    }
    free(keys);
    free(vals);
    return 0;
}
