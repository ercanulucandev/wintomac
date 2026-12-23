import Foundation
import Network
import CryptoKit
import CommonCrypto

/// Windows uygulamasına şifreli TCP bağlantısı.
/// El sıkışma: sunucu 16 bayt, istemci 16 bayt rastgele sayı yollar; anahtarlar eşleştirme kodundan türetilir.
/// Çerçeve: uzunluk(2) | IV(16) | AES-256-CBC | HMAC-SHA256(sayaç | IV | şifreli)[0..<16]
final class Link {
    static let port: UInt16 = 47800
    enum Msg { static let key: UInt8 = 1, move: UInt8 = 2, button: UInt8 = 3, wheel: UInt8 = 4, allUp: UInt8 = 5, ping: UInt8 = 6 }

    var onChange: ((Bool) -> Void)?       // ana iş parçacığında çağrılır
    var onRequest: ((Target) -> Void)?    // ana iş parçacığında çağrılır
    private(set) var status = "Bağlı değil"

    private let queue = DispatchQueue(label: "link", qos: .userInteractive)
    private var host = "", code = "", port = Link.port
    private var conn: NWConnection?
    private var timer: DispatchSourceTimer?
    private var up = false, keyed = false
    private var last: UInt64 = 0
    private var encOut = Data(), macOut = Data(), encIn = Data(), macIn = Data()
    private var ctrOut: UInt64 = 0, ctrIn: UInt64 = 0

    static func normalize(_ s: String) -> String { s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    func start(host: String, code: String, port: UInt16 = Link.port) {
        queue.async {
            self.drop("Bağlanıyor…")
            self.host = host; self.code = Link.normalize(code); self.port = port
            if self.timer == nil {
                let t = DispatchSource.makeTimerSource(queue: self.queue)
                t.schedule(deadline: .now(), repeating: 2)
                t.setEventHandler { [weak self] in self?.tick() }
                t.resume()
                self.timer = t
            } else { self.tick() }
        }
    }
    func stop() { queue.async { self.timer?.cancel(); self.timer = nil; self.drop("Bağlı değil") } }
    func send(_ m: [UInt8]) { queue.async { if self.up { self.write(m) } } }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        if conn == nil { connect() }
        else if now - last > 6_000_000_000 { drop("Windows yanıt vermiyor") }
        else if up { write([Msg.ping]) }
    }

    private func connect() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        last = DispatchTime.now().uptimeNanoseconds
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c, self.conn === c else { return }
            switch s {
            case .ready: self.handshake(c)
            case .waiting, .failed: self.drop("Windows'a ulaşılamıyor")
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func drop(_ why: String) {
        let c = conn, was = up
        conn = nil; up = false; keyed = false
        c?.cancel()
        DispatchQueue.main.async { self.status = why; if was { self.onChange?(false) } }
    }

    private func read(_ c: NWConnection, _ n: Int, _ then: @escaping (Data) -> Void) {
        c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] d, _, _, _ in
            guard let self, self.conn === c else { return }
            guard let d, d.count == n else {
                self.drop(self.keyed && !self.up ? "Reddedildi, kod yanlış olabilir" : "Bağlantı koptu")
                return
            }
            then(Data(d))
        }
    }

    private func handshake(_ c: NWConnection) {
        read(c, 16) { ns in
            let nc = Link.random(16)
            let k = SymmetricKey(data: Data(self.code.utf8))
            func derive(_ label: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8) + ns + nc, using: k)) }
            self.encOut = derive("c2s-enc"); self.macOut = derive("c2s-mac")
            self.encIn = derive("s2c-enc"); self.macIn = derive("s2c-mac")
            self.ctrOut = 0; self.ctrIn = 0; self.keyed = true
            c.send(content: nc, completion: .idempotent)
            self.write([Msg.ping])
            self.readFrame(c)
        }
    }

    private func readFrame(_ c: NWConnection) {
        read(c, 2) { h in
            let n = Int(h[0]) << 8 | Int(h[1])
            guard n >= 48, n <= 512 else { return self.drop("Bozuk veri") }
            self.read(c, n) { f in
                guard let m = self.open(f), let type = m.first else { return self.drop("Doğrulama hatası") }
                self.last = DispatchTime.now().uptimeNanoseconds
                switch type {
                case 1 where !self.up:
                    self.up = true
                    DispatchQueue.main.async { self.status = "Bağlı"; self.onChange?(true) }
                case 3: DispatchQueue.main.async { self.onRequest?(.mac) }
                case 4: DispatchQueue.main.async { self.onRequest?(.windows) }
                default: break
                }
                self.readFrame(c)
            }
        }
    }

    private func write(_ m: [UInt8]) {
        guard let c = conn else { return }
        let iv = Link.random(16)
        guard let ct = Link.aes(CCOperation(kCCEncrypt), key: encOut, iv: iv, Data(m)) else { return drop("Şifreleme hatası") }
        let body = iv + ct + tag(macOut, ctrOut, iv + ct)
        ctrOut += 1
        c.send(content: Data([UInt8(body.count >> 8), UInt8(body.count & 255)]) + body, completion: .idempotent)
    }

    private func open(_ f: Data) -> Data? {
        let f = [UInt8](f), sealed = Data(f[0..<(f.count - 16)])
        let want = [UInt8](tag(macIn, ctrIn, sealed)), got = f[(f.count - 16)...]
        guard zip(want, got).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { return nil }
        ctrIn += 1
        return Link.aes(CCOperation(kCCDecrypt), key: encIn, iv: Data(f[0..<16]), Data(f[16..<(f.count - 16)]))
    }

    private func tag(_ key: Data, _ ctr: UInt64, _ d: Data) -> Data {
        let c = withUnsafeBytes(of: ctr.bigEndian) { Data($0) }
        return Data(Data(HMAC<SHA256>.authenticationCode(for: c + d, using: SymmetricKey(data: key))).prefix(16))
    }
    private static func random(_ n: Int) -> Data { var g = SystemRandomNumberGenerator(); return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }) }
    private static func aes(_ op: CCOperation, key: Data, iv: Data, _ d: Data) -> Data? {
        let k = [UInt8](key), v = [UInt8](iv), i = [UInt8](d)
        var out = [UInt8](repeating: 0, count: i.count + 16), n = 0
        let r = CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), k, k.count, v, i, i.count, &out, out.count, &n)
        return r == kCCSuccess ? Data(out[0..<n]) : nil
    }
}
