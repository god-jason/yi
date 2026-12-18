#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

static void qsort2(int64_t *a, int64_t lo, int64_t hi) {
    if (lo >= hi) {
        return;
    }
    int64_t p = a[(lo + hi) / 2];
    int64_t i = lo;
    int64_t j = hi;
    while (i <= j) {
        while (a[i] < p) {
            i++;
        }
        while (a[j] > p) {
            j--;
        }
        if (i <= j) {
            int64_t t = a[i];
            a[i] = a[j];
            a[j] = t;
            i++;
            j--;
        }
    }
    qsort2(a, lo, j);
    qsort2(a, i, hi);
}

int main(int argc, char **argv) {
    int64_t n = 200000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t *a = (int64_t *)malloc(sizeof(int64_t) * (size_t)n);
    if (a == NULL) {
        return 1;
    }
    int64_t seed = 12345;
    for (int64_t i = 0; i < n; i++) {
        seed = (seed * 1103515245LL + 12345) & 1073741823LL;
        a[i] = seed % 1000000;
    }
    qsort2(a, 0, n - 1);
    int64_t sum = 0;
    for (int64_t i = 0; i < n; i += 1000) {
        sum += a[i];
    }
    printf("RESULT %lld\n", (long long)(sum + a[0] + a[n - 1]));
    free(a);
    return 0;
}
