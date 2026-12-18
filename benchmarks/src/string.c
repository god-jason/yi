#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

int main(int argc, char **argv) {
    int64_t n = 200000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t acc = 0;
    char buf[64];
    for (int64_t i = 0; i < n; i++) {
        int len = snprintf(buf, sizeof(buf), "item-%lld", (long long)i);
        acc += (int64_t)len + (int64_t)(unsigned char)buf[0];
    }
    printf("RESULT %lld\n", (long long)acc);
    return 0;
}
