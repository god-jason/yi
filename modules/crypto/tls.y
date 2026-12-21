// ============================================================================
// YI 标准库 —— crypto/tls
//
// TLS 记录层与握手消息编解码（纯 YI 实现）：
//   tls_record(kind, payload)      构造一条记录（5 字节头 + 数据）
//   tls_parse(bytes)               拆成记录列表（跨记录的部分数据会拼接）
//   tls_client_hello(host)         生成 TLS 1.3 ClientHello 记录（含 SNI）
//   tls_parse_hello(bytes)         从 ClientHello 里取 SNI 主机名
//   tls_handshake(records)         把所有 handshake 记录的负载拼起来
//
// 记录类型：20 变更密码规格、21 告警、22 握手、23 应用数据。
//
// 范围说明：本子包完成**记录层与握手消息结构**（可直接对接 socket 收发、
// 便于抓包分析/自测）。密钥交换与对称加密（X25519/RSA、AES-GCM、ChaCha20）
// 尚未实现，因此还不具备真正加密会话的能力。
// ============================================================================

export var TLS_CCS: int = 20
export var TLS_ALERT: int = 21
export var TLS_HANDSHAKE: int = 22
export var TLS_APP: int = 23

export class TlsRecord {
    var kind: int = 0
    var major: int = 3
    var minor: int = 3
    var data: byte[]

    init(k: int, payload: byte[]) {
        this.kind = k
        this.data = payload
    }
}

/* 构造一条记录：type(1) + version(2) + length(2) + payload */
export function tls_record(kind: int, payload: byte[]): byte[] {
    var buf = new Buffer()
    var n = 0
    if payload != nil {
        n = payload.length
    }
    buf.writeUint8(kind)
    buf.writeUint8(3)
    buf.writeUint8(3)
    buf.writeUint8((n >> 8) & 255)
    buf.writeUint8(n & 255)
    if n > 0 {
        buf.writeBytes(payload.data, n)
    }
    return buf.toArray()
}

/* 拆记录：数据不完整时丢弃尾巴（相当于等更多字节） */
export function tls_parse(b: byte[]): Vector<TlsRecord> {
    var out: Vector<TlsRecord> = []
    if b == nil {
        return out
    }
    var i = 0
    while i + 5 <= b.length {
        var kind = b[i] & 255
        var major = b[i + 1] & 255
        var minor = b[i + 2] & 255
        var n = (b[i + 3] & 255) * 256 + (b[i + 4] & 255)
        if i + 5 + n > b.length {
            break
        }
        var payload = new byte[](n)
        var k = 0
        while k < n {
            payload[k] = b[i + 5 + k] & 255
            k += 1
        }
        var rec = new TlsRecord(kind, payload)
        rec.major = major
        rec.minor = minor
        out.add(rec)
        i += 5 + n
    }
    return out
}

function tls_put24(buf: Buffer, v: int): void {
    buf.writeUint8((v >> 16) & 255)
    buf.writeUint8((v >> 8) & 255)
    buf.writeUint8(v & 255)
}

/* TLS 1.3 ClientHello（含 SNI 扩展），返回完整记录字节 */
export function tls_client_hello(host: string): byte[] {
    var hs = new Buffer()
    hs.writeUint8(1)                       /* handshake type = client_hello */
    hs.writeUint8(0)
    hs.writeUint8(0)
    hs.writeUint8(0)                       /* 长度占位（稍后回填） */
    hs.writeUint8(3)
    hs.writeUint8(3)                       /* legacy_version TLS 1.2 */
    /* 32 字节随机数：时间 + 递增序列（仅占位，不用于安全） */
    var t = now()
    var i = 0
    while i < 32 {
        hs.writeUint8((t + i * 37) & 255)
        i += 1
    }
    hs.writeUint8(0)                       /* session id 长度 0 */
    /* 密码套件：TLS_AES_128_GCM_SHA256 / AES_256 / CHACHA20 / ECDHE_RSA_AES128 */
    var suites: Vector<int> = [0x1301, 0x1302, 0x1303, 0xc02f]
    hs.writeUint8(0)
    hs.writeUint8(suites.length * 2)
    for s in suites {
        hs.writeUint8((s >> 8) & 255)
        hs.writeUint8(s & 255)
    }
    hs.writeUint8(1)                       /* 压缩方法：null */
    hs.writeUint8(0)
    /* SNI 扩展 */
    var ext = new Buffer()
    ext.writeUint8(0)
    ext.writeUint8(0)                      /* ext type = server_name */
    var nameLen = host.length
    var extLen = 5 + nameLen
    ext.writeUint8((extLen >> 8) & 255)
    ext.writeUint8(extLen & 255)
    var listLen = 3 + nameLen
    ext.writeUint8((listLen >> 8) & 255)
    ext.writeUint8(listLen & 255)
    ext.writeUint8(0)                      /* host_name 类型 */
    ext.writeUint8((nameLen >> 8) & 255)
    ext.writeUint8(nameLen & 255)
    ext.writeString(host)
    hs.writeUint8((ext.length() >> 8) & 255)
    hs.writeUint8(ext.length() & 255)
    hs.writeBytes(ext.data, ext.length())
    /* 回填握手长度（3 字节，不含自身 4 字节头） */
    var bodyLen = hs.length() - 4
    var hsb = hs.toArray()
    hsb[1] = (bodyLen >> 16) & 255
    hsb[2] = (bodyLen >> 8) & 255
    hsb[3] = bodyLen & 255
    return tls_record(TLS_HANDSHAKE, hsb)
}

/* 从 ClientHello 里取 SNI；不是 ClientHello 时返回空串 */
export function tls_parse_hello(b: byte[]): string {
    var recs = tls_parse(b)
    for rec in recs {
        if rec.kind != TLS_HANDSHAKE || rec.data.length < 40 {
            continue
        }
        if (rec.data[0] & 255) != 1 {
            continue
        }
        var d = rec.data
        var i = 4 + 2 + 32                      /* 跳过类型/长度/版本/随机数 */
        if i >= d.length {
            return ""
        }
        var sidLen = d[i] & 255
        i += 1 + sidLen
        if i + 1 >= d.length {
            return ""
        }
        var csLen = (d[i] & 255) * 256 + (d[i + 1] & 255)
        i += 2 + csLen
        if i >= d.length {
            return ""
        }
        var compLen = d[i] & 255
        i += 1 + compLen
        if i + 1 >= d.length {
            return ""
        }
        var extLen = (d[i] & 255) * 256 + (d[i + 1] & 255)
        i += 2
        var end = i + extLen
        while i + 4 <= end && i + 4 <= d.length {
            var etype = (d[i] & 255) * 256 + (d[i + 1] & 255)
            var elen = (d[i + 2] & 255) * 256 + (d[i + 3] & 255)
            i += 4
            if etype == 0 && i + 5 <= d.length {
                var nlen = (d[i + 3] & 255) * 256 + (d[i + 4] & 255)
                var buf = new Buffer()
                var k = 0
                while k < nlen && i + 5 + k < d.length {
                    buf.writeUint8(d[i + 5 + k] & 255)
                    k += 1
                }
                return buf.text()
            }
            i += elen
        }
    }
    return ""
}

/* 拼接所有握手记录的负载（握手消息可能跨记录） */
export function tls_handshake(recs: Vector<TlsRecord>): byte[] {
    var out = new Buffer()
    for rec in recs {
        if rec.kind == TLS_HANDSHAKE && rec.data != nil {
            out.writeBytes(rec.data.data, rec.data.length)
        }
    }
    return out.toArray()
}
