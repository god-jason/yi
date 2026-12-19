#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

/* 对象分配 + 接口派发（函数指针表），与 obj.go / obj.y 算法一致 */
typedef int64_t (*AreaFn)(int64_t, int64_t);

typedef struct {
    AreaFn fn;
    int64_t a;
    int64_t b;
} Shape;

static int64_t rectArea(int64_t w, int64_t h) { return w * h; }
static int64_t triArea(int64_t w, int64_t h) { return w * h / 2; }
static int64_t sqArea(int64_t s, int64_t h) {
    (void)h;
    return s * s;
}

int main(int argc, char **argv) {
    int64_t n = 1000000;
    if (argc > 1) {
        n = atoll(argv[1]);
    }
    int64_t acc = 0;
    for (int64_t i = 0; i < n; i++) {
        int64_t m = i % 3;
        Shape *s = (Shape *)malloc(sizeof(Shape));
        if (s == NULL) {
            return 1;
        }
        if (m == 0) {
            s->fn = rectArea;
            s->a = i % 97 + 1;
            s->b = i % 89 + 2;
        } else if (m == 1) {
            s->fn = triArea;
            s->a = i % 83 + 1;
            s->b = i % 79 + 2;
        } else {
            s->fn = sqArea;
            s->a = i % 71 + 3;
            s->b = 0;
        }
        acc += s->fn(s->a, s->b);
        free(s);
    }
    printf("RESULT %lld\n", (long long)acc);
    return 0;
}
