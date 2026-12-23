import AppKit
import ServiceManagement
import Carbon.HIToolbox

enum Target: String { case windows, mac
    var title: String { self == .windows ? "Windows'a geç" : "Mac'e geç" }
    var defaultInput: UInt8 { self == .windows ? 0x0F : 0x11 }  // DisplayPort 1 / HDMI 1
}

/// Standart giriş kodu (VCP 0x60), adı ve LG'nin özel kodu (VCP 0xF4).
let inputs: [(code: UInt8, name: String, lg: UInt8)] = [
    (0x0F, "DisplayPort 1", 0xD0), (0x10, "DisplayPort 2", 0xD1),
    (0x11, "HDMI 1", 0x90), (0x12, "HDMI 2", 0x91), (0x1B, "USB-C", 0xD2),
]
func inputName(_ c: UInt8) -> String { inputs.first { $0.code == c }?.name ?? String(format: "0x%02X", c) }

struct Monitor {
    let service: CFTypeRef
    let name: String
    let id: String
    let isLG: Bool

    static func all() -> [Monitor] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var found: [Monitor] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let av = IOAVServiceCreateWithService(nil, s) else { continue }
            var data: CFData?
            guard IOAVServiceCopyEDID(av, &data) == kIOReturnSuccess, let d = data as Data?, d.count >= 128 else { continue }
            let e = [UInt8](d)
            var name = "Ekran"
            for o in stride(from: 54, to: 126, by: 18) where e[o] == 0 && e[o + 1] == 0 && e[o + 3] == 0xFC {
                name = String(decoding: e[(o + 5)..<(o + 18)], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let id = e[8..<16].map { String(format: "%02X", $0) }.joined()
            found.append(Monitor(service: av, name: name, id: id, isLG: e[8] == 0x1E && e[9] == 0x6D))
        }
        return found.sorted { $0.name < $1.name }
    }

    func input(for t: Target) -> UInt8 {
        let v = UserDefaults.standard.integer(forKey: "\(id).\(t.rawValue)")
        return v == 0 ? t.defaultInput : UInt8(truncatingIfNeeded: v)
    }
    func setInput(_ c: UInt8, for t: Target) { UserDefaults.standard.set(Int(c), forKey: "\(id).\(t.rawValue)") }

    /// Gönderilecek paketler: (kaynak adresi, VCP kodu, değer)
    func commands(for t: Target) -> [(src: UInt8, vcp: UInt8, value: UInt8)] {
        let code = input(for: t)
        var list: [(src: UInt8, vcp: UInt8, value: UInt8)] = [(0x51, 0x60, code)]
        if isLG, let lg = inputs.first(where: { $0.code == code })?.lg { list.append((0x50, 0xF4, lg)) }
        return list
    }

    static func packet(src: UInt8, vcp: UInt8, value: UInt8) -> [UInt8] {
        let p: [UInt8] = [0x84, 0x03, vcp, 0x00, value]
        return p + [p.reduce(0x6E ^ src, ^)]
    }

    /// Bazı USB-C→HDMI adaptörleri paketin ilk baytını (kaynak adresi) yutar.
    /// `embed` true ise o bayt verinin içine de konur, böylece ekrana sağlam paket ulaşır.
    func write(src: UInt8, _ payload: [UInt8], embed: Bool) -> Bool {
        var p = embed ? [src] + payload : payload
        return IOAVServiceWriteI2C(service, 0x37, UInt32(src), &p, UInt32(p.count)) == kIOReturnSuccess
    }

    func readVCP(_ code: UInt8, embed: Bool) -> UInt8? {
        var p: [UInt8] = [0x82, 0x01, code]
        p.append(p.reduce(0x6E ^ 0x51, ^))
        for _ in 0..<3 {
            var r = [UInt8](repeating: 0, count: 12)
            _ = write(src: 0x51, p, embed: embed)
            usleep(60_000)
            let ok = IOAVServiceReadI2C(service, 0x37, 0x51, &r, 12) == kIOReturnSuccess
            usleep(40_000)
            if ok, r[1] == 0x88, r[2] == 0x02, r[4] == code, r[0..<11].reduce(0x50, ^) == 0 { return r[9] }
        }
        return nil
    }

    /// Ekranın yanıt verdiği paket biçimi; hiçbiri yanıt vermezse ikisi de denenir.
    func framings() -> [Bool] {
        for e in [false, true] where readVCP(0x10, embed: e) != nil { return [e] }
        return [false, true]
    }

    /// Paketler hatta yazılabildiyse true. Monitörün gerçekten geçtiğini garanti etmez.
    func switchTo(_ t: Target) -> Bool {
        var ok = false
        for embed in framings() {
            for c in commands(for: t) {
                let p = Monitor.packet(src: c.src, vcp: c.vcp, value: c.value)
                for _ in 0..<2 {
                    if write(src: c.src, p, embed: embed) { ok = true }
                    usleep(50_000)
                }
            }
        }
        return ok
    }

    func currentInput() -> UInt8? {
        for e in [false, true] { if let v = readVCP(0x60, embed: e) { return v } }
        return nil
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    let queue = DispatchQueue(label: "ddc")
    let link = Link(), capture = Capture()
    var linked = false        // Windows uygulamasına bağlı mı
    var onWindows = false     // Klavye ve mouse Windows'a gitsin mi
    var peer: (host: String, code: String)? {
        let d = UserDefaults.standard
        guard let h = d.string(forKey: "peerHost"), let c = d.string(forKey: "peerCode") else { return nil }
        return (h, c)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Ekran geçişi")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        capture.send = { [link] in link.send($0) }
        capture.onEscape = { [weak self] in self?.go(.mac) }
        link.onChange = { [weak self] up in self?.linked = up; self?.updateCapture() }
        link.onRequest = { [weak self] t in self?.go(t) }
        registerHotKeys()
        if let p = peer { link.start(host: p.host, code: p.code) }
    }

    /// ⌃⌥⌘W: Windows, ⌃⌥⌘M: Mac. Ekranı görmeden de geri dönebilmek için.
    func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, e, ref in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let app = Unmanaged<App>.fromOpaque(ref!).takeUnretainedValue()
            let t: Target = id.id == 1 ? .windows : .mac
            DispatchQueue.main.async { app.go(t) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        for (id, key) in [(UInt32(1), kVK_ANSI_W), (2, kVK_ANSI_M)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x57544D43, id: id), GetApplicationEventTarget(), 0, &ref)
        }
    }

    func updateCapture() {
        if onWindows && linked {
            if !capture.start() { onWindows = false; alert("Klavye ve mouse yakalanamadı. Erişilebilirlik iznini kapatıp yeniden aç.") }
        } else { capture.stop() }
    }

    func add(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ obj: Any? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        i.representedObject = obj
        menu.addItem(i)
        return i
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for t in [Target.windows, .mac] {
            let i = add(menu, t.title, #selector(goClicked(_:)), t.rawValue)
            i.keyEquivalent = t == .windows ? "w" : "m"
            i.keyEquivalentModifierMask = [.control, .option, .command]
        }
        menu.addItem(.separator())
        let monitors = Monitor.all()
        if monitors.isEmpty { _ = add(menu, "Ekran bulunamadı", nil) }
        for m in monitors {
            let sub = NSMenu()
            for t in [Target.windows, .mac] {
                _ = add(sub, t == .windows ? "Windows'un bağlı olduğu giriş" : "Mac'in bağlı olduğu giriş", nil)
                for i in inputs {
                    let mi = add(sub, i.name, #selector(choose(_:)), { m.setInput(i.code, for: t) } as () -> Void)
                    mi.indentationLevel = 1
                    mi.state = m.input(for: t) == i.code ? .on : .off
                }
            }
            add(menu, m.name, nil).submenu = sub
        }
        menu.addItem(.separator())
        let kb = NSMenu()
        _ = add(kb, peer == nil ? "Ayarlanmadı" : "\(link.status) (\(peer!.host))", nil)
        _ = add(kb, "Windows'a bağla…", #selector(setPeer))
        if peer != nil { _ = add(kb, "Bağlantıyı kaldır", #selector(clearPeer)) }
        add(menu, "Klavye ve mouse", nil).submenu = kb
        add(menu, "Açılışta başlat", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        _ = add(menu, "Çıkış", #selector(quit))
    }

    @objc func goClicked(_ s: NSMenuItem) {
        if let raw = s.representedObject as? String, let t = Target(rawValue: raw) { go(t) }
    }

    @objc func setPeer() {
        let host = NSTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24))
        host.placeholderString = "Adres (ör. 192.168.1.34)"
        host.stringValue = peer?.host ?? ""
        let code = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        code.placeholderString = "Kod (ör. ABCD-EFGH-JKLM-NPQR)"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 58))
        box.addSubview(host); box.addSubview(code)
        host.nextKeyView = code
        let a = NSAlert()
        a.messageText = "Windows'a bağla"
        a.informativeText = "Windows uygulamasında \"Mac bağlantı bilgisi\"ne tıkla, oradaki adresi ve kodu yaz."
        a.accessoryView = box
        a.addButton(withTitle: "Bağlan")
        a.addButton(withTitle: "Vazgeç")
        a.window.initialFirstResponder = host
        NSApp.activate()
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let h = host.stringValue.trimmingCharacters(in: .whitespaces), c = Link.normalize(code.stringValue)
        guard !h.isEmpty, c.count == 16 else { return alert("Adres boş olamaz, kod 16 karakter olmalı.") }
        UserDefaults.standard.set(h, forKey: "peerHost")
        UserDefaults.standard.set(c, forKey: "peerCode")
        link.start(host: h, code: c)
        _ = Capture.trusted(prompt: true)
    }
    @objc func clearPeer() {
        onWindows = false
        capture.stop()
        link.stop()
        UserDefaults.standard.removeObject(forKey: "peerHost")
        UserDefaults.standard.removeObject(forKey: "peerCode")
    }

    func go(_ t: Target) {
        if t == .windows, peer != nil {
            guard Capture.trusted(prompt: true) else {
                return alert("Önce Sistem Ayarları > Gizlilik ve Güvenlik > Erişilebilirlik'te \"Ekran Geçişi\"ne izin ver.")
            }
            guard !IsSecureEventInputEnabled() else {
                return alert("Mac'te bir parola alanı açık, bu sırada tuşlar aktarılamaz. O pencereyi kapatıp tekrar dene.")
            }
        }
        onWindows = t == .windows && peer != nil
        updateCapture()
        queue.async {
            let monitors = Monitor.all()
            let failed = monitors.filter { !$0.switchTo(t) }.map(\.name)
            if monitors.isEmpty || !failed.isEmpty {
                let msg = monitors.isEmpty ? "Bağlı ekran bulunamadı." : "Komut gönderilemedi: " + failed.joined(separator: ", ")
                DispatchQueue.main.async { self.alert(msg) }
            }
        }
    }
    @objc func choose(_ s: NSMenuItem) { (s.representedObject as? () -> Void)?() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { alert("Açılış ayarı değiştirilemedi: \(error.localizedDescription)") }
    }
    @objc func quit() { NSApp.terminate(nil) }
    func alert(_ msg: String) {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = msg
        a.runModal()
    }
}

// Terminal kullanımı: --list | --dry-run windows|mac | --switch windows|mac [ekran adı]
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--link-test"), i + 3 < args.count {  // --link-test adres port kod
    let l = Link()
    l.onChange = { up in
        print(up ? "bağlandı" : "koptu")
        if up { for m: [UInt8] in [[1, 0xE0, 0x38, 1], [2, 0xFF, 0xFB, 0, 7], [3, 0, 1], [4, 0, 120, 0, 0], [5]] { l.send(m) } }
    }
    l.onRequest = { print("istek:", $0.rawValue) }
    l.start(host: args[i + 1], code: args[i + 3], port: UInt16(args[i + 2])!)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 5))
    print("durum:", l.status)
    exit(0)
}
if args.contains("--list") {
    for m in Monitor.all() {
        print("\(m.name) [\(m.id)] şu an: \(m.currentInput().map(inputName) ?? "okunamadı"), Windows: \(inputName(m.input(for: .windows))), Mac: \(inputName(m.input(for: .mac)))")
    }
} else if let i = args.firstIndex(where: { $0 == "--dry-run" || $0 == "--switch" }) {
    guard i + 1 < args.count, let t = Target(rawValue: args[i + 1]) else { print("windows veya mac yazın"); exit(2) }
    let only = i + 2 < args.count ? args[i + 2] : nil
    for m in Monitor.all() where only == nil || m.name.localizedCaseInsensitiveContains(only!) {
        if args[i] == "--switch" { print(m.name, m.switchTo(t) ? "gönderildi" : "HATA"); continue }
        for c in m.commands(for: t) {
            print(m.name, String(format: "src %02X:", c.src), Monitor.packet(src: c.src, vcp: c.vcp, value: c.value).map { String(format: "%02X", $0) }.joined(separator: " "))
        }
    }
} else {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
