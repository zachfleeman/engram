import Foundation
import CAdwaita

// MARK: - Closure Retaining Boxes for GLib Signal & Idle Bridges

final class VoidBox {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}

final class BoolBox {
    let handler: () -> Bool
    init(_ handler: @escaping () -> Bool) { self.handler = handler }
}

final class PtrBox {
    let handler: (UnsafeMutableRawPointer?) -> Void
    init(_ handler: @escaping (UnsafeMutableRawPointer?) -> Void) { self.handler = handler }
}

final class MarkSetBox {
    let handler: (OpaquePointer?, UnsafePointer<GtkTextIter>?, OpaquePointer?) -> Void
    init(_ handler: @escaping (OpaquePointer?, UnsafePointer<GtkTextIter>?, OpaquePointer?) -> Void) { self.handler = handler }
}

final class KeyBox {
    let handler: (guint, guint, GdkModifierType) -> Bool
    init(_ handler: @escaping (guint, guint, GdkModifierType) -> Bool) { self.handler = handler }
}

final class ClickBox {
    let handler: (Int32, Double, Double) -> Void
    init(_ handler: @escaping (Int32, Double, Double) -> Void) { self.handler = handler }
}

final class StringBox {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
}

final class OptionalStringBox {
    let handler: (String?) -> Void
    init(_ handler: @escaping (String?) -> Void) { self.handler = handler }
}

private func releaseAnyBox(_ raw: UnsafeMutableRawPointer?) {
    guard let raw else { return }
    Unmanaged<AnyObject>.fromOpaque(raw).release()
}

// MARK: - GLib Main-Loop Scheduling

func onGTKMain(_ work: @escaping @Sendable () -> Void) {
    let box = VoidBox(work)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    _ = engram_idle_add({ raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! VoidBox
        b.handler()
    }, ptr, releaseAnyBox)
}

@discardableResult
func scheduleGTKTimeout(ms: UInt32, _ work: @escaping () -> Void) -> guint {
    let box = VoidBox(work)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_timeout_add(ms, { raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! VoidBox
        b.handler()
    }, ptr, releaseAnyBox)
}

// MARK: - Signal Connection Wrappers

func rawPtr(_ p: OpaquePointer?) -> UnsafeMutableRawPointer? {
    p.map(UnsafeMutableRawPointer.init)
}

@discardableResult
func connectVoid(_ instance: UnsafeMutableRawPointer?, signal: String, _ handler: @escaping () -> Void) -> gulong {
    let box = VoidBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_void(instance, signal, { raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! VoidBox
        b.handler()
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectVoid(_ instance: OpaquePointer?, signal: String, _ handler: @escaping () -> Void) -> gulong {
    connectVoid(rawPtr(instance), signal: signal, handler)
}

@discardableResult
func connectBool(_ instance: UnsafeMutableRawPointer?, signal: String, _ handler: @escaping () -> Bool) -> gulong {
    let box = BoolBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_bool(instance, signal, { raw in
        guard let raw else { return 0 }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! BoolBox
        return b.handler() ? 1 : 0
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectPtr(_ instance: UnsafeMutableRawPointer?, signal: String, _ handler: @escaping (UnsafeMutableRawPointer?) -> Void) -> gulong {
    let box = PtrBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_ptr(instance, signal, { arg1, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! PtrBox
        b.handler(arg1)
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectNotify(_ instance: UnsafeMutableRawPointer?, property: String, _ handler: @escaping () -> Void) -> gulong {
    let box = VoidBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_notify(instance, "notify::\(property)", { raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! VoidBox
        b.handler()
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectNotify(_ instance: OpaquePointer?, property: String, _ handler: @escaping () -> Void) -> gulong {
    connectNotify(rawPtr(instance), property: property, handler)
}

@discardableResult
func connectSettingsChanged(_ settings: UnsafeMutablePointer<GSettings>?, key: String, _ handler: @escaping () -> Void) -> gulong {
    guard let settings else { return 0 }
    let box = VoidBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_settings_changed(settings, "changed::\(key)", { raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! VoidBox
        b.handler()
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectAction(_ action: OpaquePointer?, _ handler: @escaping () -> Void) -> gulong {
    let box = VoidBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_action(action, { raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! VoidBox
        b.handler()
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectMarkSet(_ buffer: UnsafeMutablePointer<GtkTextBuffer>?, _ handler: @escaping (OpaquePointer?, UnsafePointer<GtkTextIter>?, OpaquePointer?) -> Void) -> gulong {
    let box = MarkSetBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_mark_set(buffer, { buf, loc, mark, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! MarkSetBox
        b.handler(OpaquePointer(buf), loc, OpaquePointer(mark))
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectKeyPressed(_ ctrl: OpaquePointer?, _ handler: @escaping (guint, guint, GdkModifierType) -> Bool) -> gulong {
    let box = KeyBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_key_pressed(ctrl, { _, keyval, keycode, state, raw in
        guard let raw else { return 0 }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! KeyBox
        return b.handler(keyval, keycode, state) ? 1 : 0
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectClickReleased(_ gesture: OpaquePointer?, _ handler: @escaping (Int32, Double, Double) -> Void) -> gulong {
    let box = ClickBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_click_released(gesture, { _, nPress, x, y, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! ClickBox
        b.handler(nPress, x, y)
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectClickPressed(_ gesture: OpaquePointer?, _ handler: @escaping (Int32, Double, Double) -> Void) -> gulong {
    let box = ClickBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_click_pressed(gesture, { _, nPress, x, y, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! ClickBox
        b.handler(nPress, x, y)
    }, ptr, releaseAnyBox)
}

@discardableResult
func connectAlertResponse(_ dialog: UnsafeMutablePointer<AdwAlertDialog>?, _ handler: @escaping (String) -> Void) -> gulong {
    let box = StringBox(handler)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return engram_connect_alert_response(dialog, { response, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! StringBox
        let str = response.map { String(cString: $0) } ?? ""
        b.handler(str)
    }, ptr, releaseAnyBox)
}

// MARK: - Async File Dialog Wrappers

func selectFolderDialog(parent: UnsafeMutablePointer<GtkWindow>?, title: String, completion: @escaping (String?) -> Void) {
    let box = OptionalStringBox(completion)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    engram_file_dialog_select_folder(parent, title, { path, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! OptionalStringBox
        b.handler(path.map { String(cString: $0) })
    }, ptr, releaseAnyBox)
}

func openFileDialog(parent: UnsafeMutablePointer<GtkWindow>?, title: String, completion: @escaping (String?) -> Void) {
    let box = OptionalStringBox(completion)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    engram_file_dialog_open(parent, title, { path, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! OptionalStringBox
        b.handler(path.map { String(cString: $0) })
    }, ptr, releaseAnyBox)
}

func saveFileDialog(parent: UnsafeMutablePointer<GtkWindow>?, title: String, initialName: String, completion: @escaping (String?) -> Void) {
    let box = OptionalStringBox(completion)
    let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
    engram_file_dialog_save(parent, title, initialName, { path, raw in
        guard let raw else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! OptionalStringBox
        b.handler(path.map { String(cString: $0) })
    }, ptr, releaseAnyBox)
}

// MARK: - UTF-16 <-> Unicode Scalar Offset Mapper
// EngramCore.MarkdownParser & TextOperations use UTF-16 NSRange coordinates,
// whereas GtkTextBuffer iterators count Unicode scalar (code point) offsets.

struct UTF16ScalarMapper {
    let utf16ToScalar: [Int32]
    let scalarToUTF16: [Int]
    let totalUTF16: Int
    let totalScalars: Int32

    init(_ text: String) {
        let scalars = text.unicodeScalars
        var u16ToSc: [Int32] = []
        var scToU16: [Int] = []
        u16ToSc.reserveCapacity(text.utf16.count + 1)
        scToU16.reserveCapacity(scalars.count + 1)

        var scIdx: Int32 = 0
        var u16Idx: Int = 0
        for sc in scalars {
            scToU16.append(u16Idx)
            let width = sc.utf16.count
            for _ in 0..<width {
                u16ToSc.append(scIdx)
            }
            scIdx += 1
            u16Idx += width
        }
        u16ToSc.append(scIdx)
        scToU16.append(u16Idx)

        self.utf16ToScalar = u16ToSc
        self.scalarToUTF16 = scToU16
        self.totalUTF16 = u16Idx
        self.totalScalars = scIdx
    }

    func scalarOffset(forUTF16 offset: Int) -> Int32 {
        let clamped = max(0, min(offset, totalUTF16))
        return utf16ToScalar[clamped]
    }

    func utf16Offset(forScalar offset: Int32) -> Int {
        let clamped = max(0, min(Int(offset), Int(totalScalars)))
        return scalarToUTF16[clamped]
    }

    func scalarRange(for nsRange: NSRange) -> (start: Int32, end: Int32) {
        let s = scalarOffset(forUTF16: nsRange.location)
        let e = scalarOffset(forUTF16: nsRange.location + nsRange.length)
        return (s, max(s, e))
    }
}

// MARK: - Date Formatting Helper

enum RelativeDateFormatter {
    static func shortRelative(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let delta = Date().timeIntervalSince(date)
        if delta < 60 { return "Just now" }
        if delta < 3600 { return "\(Int(delta / 60))m" }
        if delta < 86400 { return "\(Int(delta / 3600))h" }
        if delta < 86400 * 7 { return "\(Int(delta / 86400))d" }
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return fmt.string(from: date)
    }

    static func fullDate(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt.string(from: date)
    }
}
