// ============================================================================
// YI 标准库 —— net/mqtt（MQTT 3.1.1 最小客户端）
//
//   var c = new MqttClient("yi-demo")
//   if c.connect("127.0.0.1", 1883) {
//       c.subscribe("demo/topic")
//       c.publish("demo/topic", "hello")
//       var m = c.next()               // 读到一条 PUBLISH
//       print(m.topic, m.payload)
//       c.ping()
//       c.disconnect()
//   }
//
// 支持的控制包：CONNECT/CONNACK、PUBLISH(QoS0)、SUBSCRIBE/SUBACK、
//               PINGREQ/PINGRESP、DISCONNECT。
// 剩余长度用 varint 编解码；不做 QoS1/2、不做遗嘱与保留消息。
// next() 只返回 PUBLISH，其它包（SUBACK/PINGRESP）内部跳过。
// ============================================================================

/* 子包只带自己目录的文件：TCP 连接在父包 net 里，整包引入 */
import "net"

export class MqttMessage {
    var topic: string = ""
    var payload: string = ""
    var qos: int = 0

    init(topic: string, payload: string, qos: int) {
        this.topic = topic
        this.payload = payload
        this.qos = qos
    }

    text(): string {
        return this.payload
    }
}

/* 一个已解码的控制包：固定头类型 + 可变部分原始字节 */
export class MqttPacket {
    var typ: int = 0
    var data: string = ""
}

/* 两字节大端 → 字符串字节（可能含 0 字节，必须走 Buffer） */
export function mqtt_bytes2(hi: int, lo: int): string {
    var b = new Buffer()
    b.writeUint8(hi & 255)
    b.writeUint8(lo & 255)
    return b.textAt(0, 2)
}

export function mqtt_byte(v: int): string {
    var b = new Buffer()
    b.writeUint8(v & 255)
    return b.textAt(0, 1)
}

/* MQTT 字符串：2 字节长度 + 内容 */
export function mqtt_string(s: string): string {
    return mqtt_bytes2((s.length >> 8) & 255, s.length & 255) + s
}

/* 拼一个完整控制包（固定头 + 剩余长度 varint + 可变部分） */
export function mqtt_packet(typ: int, body: string): string {
    var b = new Buffer()
    b.writeUint8(typ)
    var rem = body.length
    while true {
        var d = rem % 128
        rem = rem / 128
        if rem > 0 {
            d = d + 128
        }
        b.writeUint8(d)
        if rem == 0 {
            break
        }
    }
    if body.length > 0 {
        b.writeString(body)
    }
    return b.textAt(0, b.length())
}

/* 发一个控制包，返回写出的字节数（失败 -1） */
export function mqtt_write(st: NetStream, typ: int, body: string): int {
    return net_stream_write_text(st, mqtt_packet(typ, body))
}

/* 读一个控制包；连接断开返回 nil */
export function mqtt_next_packet(st: NetStream): MqttPacket {
    var typ = net_stream_read_byte(st)
    if typ < 0 {
        return nil
    }
    var len = 0
    var mult = 1
    var i = 0
    while i < 4 {
        var d = net_stream_read_byte(st)
        if d < 0 {
            return nil
        }
        len = len + (d & 127) * mult
        if (d & 128) == 0 {
            break
        }
        mult = mult * 128
        i += 1
    }
    var p = new MqttPacket()
    p.typ = typ
    if len > 0 {
        p.data = net_stream_read_exact(st, len)
    }
    return p
}

/* PUBLISH 的可变部分 → 消息（QoS0 没有包标识） */
export function mqtt_parse_publish(body: string): MqttMessage {
    if body.length < 2 {
        return nil
    }
    var tl = (body.charCodeAt(0) & 255) * 256 + (body.charCodeAt(1) & 255)
    if tl + 2 > body.length {
        return nil
    }
    var topic = body.substring(2, tl)
    var payload = body.substring(2 + tl, body.length - 2 - tl)
    return new MqttMessage(topic, payload, 0)
}

export class MqttClient {
    var clientId: string = "yi"
    var st: NetStream
    var connected: bool = false
    var keepAlive: int = 60
    var nextId: int = 1

    init(clientId: string) {
        this.clientId = clientId
    }

    isConnected(): bool {
        if !this.connected || this.st == nil {
            return false
        }
        return this.st.isOpen()
    }

    /* 连接并完成 CONNECT/CONNACK 握手 */
    connectSync(host: string, port: int): bool {
        this.st = tcp_connect_sync(host, port)
        if this.st == nil {
            return false
        }
        var body = mqtt_string("MQTT")
        body = body + mqtt_bytes2(4, 2)                 /* 协议级别 4，clean session */
        body = body + mqtt_bytes2((this.keepAlive >> 8) & 255, this.keepAlive & 255)
        body = body + mqtt_string(this.clientId)
        if mqtt_write(this.st, 16, body) < 0 {
            this.st.close()
            this.st = nil
            return false
        }
        var p = mqtt_next_packet(this.st)
        if p == nil || p.typ != 32 {
            this.st.close()
            this.st = nil
            return false
        }
        if p.data.length < 2 || p.data.charCodeAt(1) != '\0' {
            this.st.close()
            this.st = nil
            return false
        }
        this.connected = true
        return true
    }

    /* 发布 QoS0 消息 */
    publishSync(topic: string, payload: string): bool {
        if !this.isConnected() {
            return false
        }
        var body = mqtt_string(topic) + payload
        return mqtt_write(this.st, 48, body) > 0
    }

    /* 订阅（QoS0），等 SUBACK */
    subscribeSync(topic: string): bool {
        if !this.isConnected() {
            return false
        }
        var id = this.takeId()
        var body = mqtt_bytes2((id >> 8) & 255, id & 255)
        body = body + mqtt_string(topic)
        body = body + mqtt_byte(0)
        if mqtt_write(this.st, 130, body) < 0 {
            return false
        }
        var p = mqtt_next_packet(this.st)
        if p == nil {
            return false
        }
        return p.typ == 144
    }

    takeId(): int {
        var id = this.nextId
        this.nextId += 1
        if this.nextId > 65535 {
            this.nextId = 1
        }
        return id
    }

    /* 等一条 PUBLISH（其它控制包跳过）；连接断开返回 nil */
    nextSync(): MqttMessage {
        if !this.isConnected() {
            return nil
        }
        while true {
            var p = mqtt_next_packet(this.st)
            if p == nil {
                this.connected = false
                return nil
            }
            if p.typ == 48 {
                return mqtt_parse_publish(p.data)
            }
        }
        return nil
    }

    /* 心跳，等 PINGRESP */
    pingSync(): bool {
        if !this.isConnected() {
            return false
        }
        if mqtt_write(this.st, 192, "") < 0 {
            return false
        }
        var p = mqtt_next_packet(this.st)
        return p != nil && p.typ == 208
    }

    /* ---------------------------------------------------------------- 异步接口 */
    /* 网络等待都在工作线程里完成，await 期间调用者不被阻塞 */

    async connect(host: string, port: int): bool {
        return this.connectSync(host, port)
    }

    async publish(topic: string, payload: string): bool {
        return this.publishSync(topic, payload)
    }

    async subscribe(topic: string): bool {
        return this.subscribeSync(topic)
    }

    async next(): MqttMessage {
        return this.nextSync()
    }

    async ping(): bool {
        return this.pingSync()
    }

    disconnect(): void {
        if this.st == nil {
            return
        }
        if this.connected {
            mqtt_write(this.st, 224, "")
        }
        this.connected = false
        this.st.close()
        this.st = nil
    }
}
