// ============================================================================
// YI 运行时（YI 语言实现）—— any / 装箱值
//
// `any` 的运行时表示是 16 字节装箱值 {tag, payload}（tag：0 nil、1 bool、2 int、
// 3 uint、4 float、5 ref）。基础类型 any 绑定到本文件的 class Any：装箱原语
// 就是 Any 的**实例方法**（this 即装箱值地址）。
//
// 编译器（codegen）在表达式/赋值处直接调用这些方法（Any.copy / setAuto / text），
// 运行期的容器则用 common.y 的 coll_box_copy 做裸 16 字节复制。
// ============================================================================

import "reflect"
import "strconv"

/* 全局共享的 nil 箱（首次使用时分配） */
export function rt_nil(): int {
    if g_nilbox == 0 {
        g_nilbox = rt_alloc(16)
        *((Ptr<int>)((int)g_nilbox + 0)) = reflect.Tag.Nil
        *((Ptr<int>)((int)g_nilbox + 8)) = 0
    }
    return g_nilbox
}

/* ---------------------------------------------------------------- class Any
 * 装箱值的成员方法：this 指向 16 字节装箱值。 */

export class Any {
    /* 标签：0 nil、1 bool、2 int、3 uint、4 float、5 ref */
    tag(): int {
        return *((Ptr<int>)((int)(((int)this)) + 0))
    }

    /* 载荷（整数/浮点位模式/对象指针） */
    value(): int {
        return *((Ptr<int>)((int)(((int)this)) + 8))
    }

    /* 直接写入标签与载荷 */
    set(tag: int, v: int): void {
        var p = ((int)this)
        *((Ptr<int>)((int)p + 0)) = tag
        *((Ptr<int>)((int)p + 8)) = v
    }

    /* 从另一个装箱值（地址 src）整箱复制 */
    copy(src: int): void {
        var p = ((int)this)
        *((Ptr<int>)((int)p + 0)) = *((Ptr<int>)((int)src + 0))
        *((Ptr<int>)((int)p + 8)) = *((Ptr<int>)((int)src + 8))
    }

    /* 整箱复制并持有：目标槽是持有者（泛型字段/全局）时用。
     * 引用载荷必须 retain 一次，否则装箱来源的临时值被归还后，
     * 槽里的载荷就成了悬垂指针（Generic< string > 字段读出空串就是这么来的）。 */
    copyHold(src: int): void {
        var p = ((int)this)
        *((Ptr<int>)((int)p + 0)) = *((Ptr<int>)((int)src + 0))
        *((Ptr<int>)((int)p + 8)) = *((Ptr<int>)((int)src + 8))
        rt_coll_retain_box(p)
    }

    /* 静态类型未知（any）时的装箱：按堆区间判断是否为对象指针 */
    setAuto(payload: int): void {
        var p = ((int)this)
        if payload == 0 {
            *((Ptr<int>)((int)p + 0)) = reflect.Tag.Nil
            *((Ptr<int>)((int)p + 8)) = 0
            return
        }
        if payload >= g_heap_lo && payload < g_heap_hi && (payload - (payload / 8) * 8) == 0 {
            *((Ptr<int>)((int)p + 0)) = reflect.Tag.Ref
            *((Ptr<int>)((int)p + 8)) = payload
            return
        }
        *((Ptr<int>)((int)p + 0)) = reflect.Tag.Int
        *((Ptr<int>)((int)p + 8)) = payload
    }

    /* 转文本：按标签分派（泛型值拼接/打印用） */
    text(): string {
        var p = ((int)this)
        var tag = *((Ptr<int>)((int)p + 0))
        var v = *((Ptr<int>)((int)p + 8))
        if tag == reflect.Tag.Ref {
            /* 载荷就是对象指针：按位直通，不做数值格式化 */
            return rt_mem_as_string(v)
        }
        if tag == reflect.Tag.Nil {
            return "nil"
        }
        if tag == reflect.Tag.Bool {
            return strconv.bool_text(v != 0)
        }
        if tag == reflect.Tag.Float {
            return strconv.format_float_g(strconv.bits_f64(v))
        }
        return strconv.itoa(v)
    }

    isNil(): bool {
        return *((Ptr<int>)((int)(((int)this)) + 0)) == reflect.Tag.Nil
    }
}
