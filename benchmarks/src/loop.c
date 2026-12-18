#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

int main(int argc, char **argv) {
    int64_t n = 20000000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t acc = 0;
    for (int64_t i = 0; i < n; i++) {
        acc = (acc + i * 7 + 3) % 1000000007;
    }
    printf("RESULT %lld\n", (long long)acc);
    return 0;
}
