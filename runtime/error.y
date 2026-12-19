// ============================================================================
// YI 运行时（YI 语言实现）—— 错误对象类 Error
//
// 对象布局：kind 24（8） msg 32（字符串对象指针） cap 40  data 48  aux 56（描述符）
// ============================================================================

class Error {
    var kind: int = 8
    var msg: string = ""
    var cap: int = 0
    var data: int = 0
    var aux: int = 0

    init(desc: int, text: string) {
        this.aux = desc
        this.msg = text
    }

    message(): string {
        return this.msg
    }

    /* 包装已有消息（无描述符） */
    static of(text: string): Error {
        return new Error(0, text)
    }
}
