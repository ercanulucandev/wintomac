import AppKit
import Carbon.HIToolbox

/// Windows modundayken klavye ve mouse'u yakalar, Mac'e ulaşmasını engeller ve `send` ile iletir.
/// Mac modunda tamamen kapalıdır, hiçbir tuşu görmez.
final class Capture {
    var send: (([UInt8]) -> Void)?
    var onEscape: (() -> Void)?   // ⌃⌥⌘M
    private(set) var active = false
    private var tap: CFMachPort?
    private var keysDown = Set<UInt16>(), buttonsDown = Set<UInt8>()
    private var anchor = CGPoint.zero
    private var activity: NSObjectProtocol?
    private var naturalScroll = true

    /// Mac tuş kodu -> PC tarama kodu (0xE000: genişletilmiş). Fiziksel konumu korur, harfi Windows'un klavye düzeni belirler.
    static let scan: [Int: UInt16] = [
        0: 0x1E, 1: 0x1F, 2: 0x20, 3: 0x21, 4: 0x23, 5: 0x22, 6: 0x2C, 7: 0x2D, 8: 0x2E, 9: 0x2F, 10: 0x56, 11: 0x30,
        12: 0x10, 13: 0x11, 14: 0x12, 15: 0x13, 16: 0x15, 17: 0x14, 18: 0x02, 19: 0x03, 20: 0x04, 21: 0x05, 22: 0x07, 23: 0x06,
        24: 0x0D, 25: 0x0A, 26: 0x08, 27: 0x0C, 28: 0x09, 29: 0x0B, 30: 0x1B, 31: 0x18, 32: 0x16, 33: 0x1A, 34: 0x17, 35: 0x19,
        36: 0x1C, 37: 0x26, 38: 0x24, 39: 0x28, 40: 0x25, 41: 0x27, 42: 0x2B, 43: 0x33, 44: 0x35, 45: 0x31, 46: 0x32, 47: 0x34,
        48: 0x0F, 49: 0x39, 50: 0x29, 51: 0x0E, 53: 0x01,
        65: 0x53, 67: 0x37, 69: 0x4E, 71: 0x45, 75: 0xE035, 76: 0xE01C, 78: 0x4A, 81: 0x59,
        82: 0x52, 83: 0x4F, 84: 0x50, 85: 0x51, 86: 0x4B, 87: 0x4C, 88: 0x4D, 89: 0x47, 91: 0x48, 92: 0x49,
        96: 0x3F, 97: 0x40, 98: 0x41, 99: 0x3D, 100: 0x42, 101: 0x43, 103: 0x57, 105: 0xE037, 107: 0x46, 109: 0x44, 110: 0xE05D, 111: 0x58,
        114: 0xE052, 115: 0xE047, 116: 0xE049, 117: 0xE053, 118: 0x3E, 119: 0xE04F, 120: 0x3C, 121: 0xE051, 122: 0x3B,
        123: 0xE04B, 124: 0xE04D, 125: 0xE050, 126: 0xE048,
    ]
    /// Değiştirici tuşlar: K380s üzerindeki etiketlere göre (cmd|alt -> Alt, opt|start -> Win, sağ cmd|alt -> AltGr, sağ opt|ctrl -> Ctrl).
    static let modifiers: [Int: (scan: UInt16, mask: UInt64)] = [
        59: (0x1D, 0x1), 56: (0x2A, 0x2), 60: (0x36, 0x4), 55: (0x38, 0x8), 54: (0xE038, 0x10),
        58: (0xE05B, 0x20), 61: (0xE01D, 0x40), 62: (0xE01D, 0x2000),
    ]
    /// Medya tuşları (NX_KEYTYPE_*): ses +/-, sessiz, oynat, sonraki, önceki.
    static let media: [Int: UInt16] = [0: 0xE030, 1: 0xE02E, 7: 0xE020, 16: 0xE022, 17: 0xE019, 19: 0xE019, 18: 0xE010, 20: 0xE010]

    static func trusted(prompt: Bool) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary)
    }

    func start() -> Bool {
        if active { return true }
        if tap == nil {
            let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
            let mask = types.reduce(CGEventMask(1 << 14)) { $0 | (1 << CGEventMask($1.rawValue)) }
            guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, ref in
                    Unmanaged<Capture>.fromOpaque(ref!).takeUnretainedValue().handle(type, event) ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            tap = t
        }
        naturalScroll = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
        anchor = CGEvent(source: nil)?.location ?? .zero
        CGAssociateMouseAndMouseCursorPosition(0)
        // Mac uyur ya da kilitlenirse tuşlar iletilemez.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical], reason: "Klavye ve mouse Windows'a aktarılıyor")
        active = true
        CGEvent.tapEnable(tap: tap!, enable: true)
        return true
    }

    func stop() {
        guard active else { return }
        active = false
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        send?([Link.Msg.allUp])
        keysDown.removeAll(); buttonsDown.removeAll()
        CGAssociateMouseAndMouseCursorPosition(1)
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    private func key(_ s: UInt16, _ down: Bool) -> Bool {
        // Yakalama başlamadan basılmış tuşun bırakılması Mac'e gitsin, yoksa Mac'te basılı kalır.
        if down { keysDown.insert(s) } else if keysDown.remove(s) == nil { return false }
        send?([Link.Msg.key, UInt8(s >> 8), UInt8(s & 255), down ? 1 : 0])
        return true
    }
    private func pair(_ type: UInt8, _ a: Int, _ b: Int) {
        let x = UInt16(bitPattern: Int16(clamping: a)), y = UInt16(bitPattern: Int16(clamping: b))
        send?([type, UInt8(x >> 8), UInt8(x & 255), UInt8(y >> 8), UInt8(y & 255)])
    }

    /// true: olay Windows'a gitti, Mac'te yutulsun.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if active, let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        guard active else { return false }
        switch type {
        case .keyDown, .keyUp:
            var code = Int(e.getIntegerValueField(.keyboardEventKeycode))
            if type == .keyDown, code == kVK_ANSI_M, e.flags.isSuperset(of: [.maskControl, .maskAlternate, .maskCommand]) {
                DispatchQueue.main.async { self.onEscape?() }
                return true
            }
            // ISO klavyede Mac, 1'in ve Z'nin solundaki tuşların kodlarını yer değiştirir.
            if code == 10 || code == 50, KBGetLayoutType(Int16(truncatingIfNeeded: e.getIntegerValueField(.keyboardEventKeyboardType))) == OSType(kKeyboardISO) { code = 60 - code }
            guard let s = Capture.scan[code] else { return true }
            return key(s, type == .keyDown)
        case .flagsChanged:
            let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
            if code == kVK_CapsLock { _ = key(0x3A, true); _ = key(0x3A, false); return true }
            guard let m = Capture.modifiers[code] else { return false }
            return key(m.scan, e.flags.rawValue & m.mask != 0)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = Int(e.getIntegerValueField(.mouseEventDeltaX)), dy = Int(e.getIntegerValueField(.mouseEventDeltaY))
            if dx != 0 || dy != 0 { pair(Link.Msg.move, dx, dy) }
            if e.location != anchor { CGWarpMouseCursorPosition(anchor) }
            return true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let b = UInt8(truncatingIfNeeded: e.getIntegerValueField(.mouseEventButtonNumber))
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            if down { buttonsDown.insert(b) } else if buttonsDown.remove(b) == nil { return false }
            send?([Link.Msg.button, b, down ? 1 : 0])
            return true
        case .scrollWheel:
            func units(_ line: CGEventField, _ fixed: CGEventField, _ point: CGEventField) -> Int {
                if e.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return Int(e.getIntegerValueField(point)) * 4 }
                let n = e.getIntegerValueField(line), f = e.getDoubleValueField(fixed)
                return Int(max(-10, min(10, n != 0 ? n : (f > 0 ? 1 : f < 0 ? -1 : 0)))) * 120
            }
            let sign = naturalScroll ? -1 : 1
            let v = units(.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1) * sign
            let h = units(.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2) * -sign
            if v != 0 || h != 0 { pair(Link.Msg.wheel, v, h) }
            return true
        default:
            guard type.rawValue == 14, let n = NSEvent(cgEvent: e), n.subtype.rawValue == 8 else { return false }
            guard let s = Capture.media[(n.data1 >> 16) & 0xFFFF] else { return false }
            return key(s, (n.data1 >> 8) & 0xFF == 0x0A)
        }
    }
}
