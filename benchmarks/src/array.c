#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

int main(int argc, char **argv) {
    int64_t n = 2000000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t *a = (int64_t *)malloc(sizeof(int64_t) * (size_t)n);
    if (a == NULL) {
        return 1;
    }
    for (int64_t i = 0; i < n; i++) {
        a[i] = i * 2;
    }
    int64_t sum = 0;
    for (int64_t i = 0; i < n; i++) {
        if (i % 13 == 0) {
            sum += a[i];
        }
    }
    for (int64_t j = 0; j < n; j++) {
        int64_t k = (j * 2654435761LL) % n;
        a[k] = a[k] + 1;
    }
    printf("RESULT %lld\n", (long long)(sum + a[0] + a[n - 1]));
    free(a);
    return 0;
}
