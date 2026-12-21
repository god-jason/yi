// ============================================================================
// YI 运行时（YI 语言实现）—— 对象基类 Object
//
// 所有类（String / Vector / Map / Buffer / Error 以及用户类）在类本身没有
// 显式父类时，由编译器隐式继承 Object。Object 不带字段，只提供默认方法，
// 因此不会改变任何类的对象布局：
//   toString()  字符串表示（默认类型名，子类可覆盖）
//   typeName()  类型名（取类型描述符里的名字）
//   equals()    相等判定（默认引用相等，子类可覆盖）
//
// 运行时对象头的 [16] 是父类型描述符指针，"x is Object" 对任何类实例为真。
// ============================================================================

export class Object {
    /* 类型名（类型描述符里的名字；无描述符返回空串） */
    typeName(): string {
        var tn = rt_type_name(this)
        if tn == 0 {
            return ""
        }
        return String.fromCString(tn)
    }

    /* 默认字符串表示：类型名 */
    toString(): string {
        return this.typeName()
    }

    /* 默认相等：引用相等（子类可覆盖） */
    equals(other: Object): bool {
        return this == other
    }
}
