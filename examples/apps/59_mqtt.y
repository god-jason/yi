// 59 MQTT 客户端：线程里跑一个最小假 broker（CONNACK/SUBACK/回显/PINGRESP）
var g_broker: TcpListener

function brokerLoop(): void {
    var st = g_broker.acceptSync()
    if st == nil {
        return
    }
    while true {
        var p = mqtt_next_packet(st)
        if p == nil {
            break
        }
        if p.typ == 16 {                        /* CONNECT → CONNACK */
            mqtt_write(st, 32, mqtt_bytes2(0, 0))
        } else if p.typ == 130 {                /* SUBSCRIBE → SUBACK */
            var id = (p.data.charCodeAt(0) & 255) * 256 + (p.data.charCodeAt(1) & 255)
            mqtt_write(st, 144, mqtt_bytes2((id >> 8) & 255, id & 255) + mqtt_byte(0))
        } else if p.typ == 48 {                 /* PUBLISH → 原样回显 */
            mqtt_write(st, 48, p.data)
        } else if p.typ == 192 {                /* PINGREQ → PINGRESP */
            mqtt_write(st, 208, "")
        } else if p.typ == 224 {                /* DISCONNECT */
            break
        }
    }
    st.close()
}

async function main(): void {
    g_broker = new TcpListener(0, 4)
    print("broker listen " + (string)g_broker.isOpen())
    var port = g_broker.port()
    var th = Thread.start(function(): void { brokerLoop() })

    var c = new MqttClient("yi-demo")
    print("connect " + (string)await c.connect("127.0.0.1", port))
    print("subscribe " + (string)await c.subscribe("demo/topic"))
    print("publish " + (string)await c.publish("demo/topic", "hello mqtt"))
    var m = await c.next()
    if m != nil {
        print("message " + m.topic + " = " + m.payload + " qos" + (string)m.qos)
    }
    print("ping " + (string)await c.ping())
    c.disconnect()
    print("disconnected " + (string)!c.isConnected())

    Thread.join(th)
    g_broker.close()
    print("broker closed " + (string)!g_broker.isOpen())
    print("done")
}
