import SwiftUI
import AppKit
import Carbon.HIToolbox


// MARK: - 组合键模型

/// 一个全局热键组合：Carbon 虚拟键码 + Carbon 修饰键
struct HotKeyCombo: Equatable, Codable {
    var keyCode: UInt32
    var mods: UInt32

    static let `default` = HotKeyCombo(keyCode: UInt32(kVK_ANSI_F),
                                       mods: UInt32(optionKey | cmdKey))

    /// 至少要有 ⌘ / ⌥ / ⌃ 之一（单按 ⇧ + 字母会干扰正常输入）
    var hasStrongModifier: Bool {
        mods & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    var display: String { HotKeyCombo.describe(keyCode: keyCode, mods: mods) }

    static func describe(keyCode: UInt32, mods: UInt32) -> String {
        var s = ""
        if mods & UInt32(controlKey) != 0 { s += "⌃" }
        if mods & UInt32(optionKey) != 0 { s += "⌥" }
        if mods & UInt32(shiftKey) != 0 { s += "⇧" }
        if mods & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_A: return "A"; case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"; case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"; case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"; case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"; case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"; case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"; case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"; case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"; case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"; case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"; case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"; case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"; case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"; case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"; case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"; case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"; case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"; case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"; case kVK_F2: return "F2"
        case kVK_F3: return "F3"; case kVK_F4: return "F4"
        case kVK_F5: return "F5"; case kVK_F6: return "F6"
        case kVK_F7: return "F7"; case kVK_F8: return "F8"
        case kVK_F9: return "F9"; case kVK_F10: return "F10"
        case kVK_F11: return "F11"; case kVK_F12: return "F12"
        case kVK_F13: return "F13"; case kVK_F14: return "F14"
        case kVK_F15: return "F15"; case kVK_F16: return "F16"
        case kVK_F17: return "F17"; case kVK_F18: return "F18"
        case kVK_F19: return "F19"; case kVK_F20: return "F20"
        default: return L("键 ") + "\(code)"
        }
    }

    static func isFunctionKey(_ code: UInt32) -> Bool {
        let c = Int(code)
        return c >= kVK_F1 && c <= kVK_F20
    }

    /// 从 NSEvent 提取（只认 ⌃⌥⇧⌘ 四个修饰键）
    static func from(event: NSEvent) -> HotKeyCombo? {
        let code = UInt32(event.keyCode)
        var mods: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.control) { mods |= UInt32(controlKey) }
        if f.contains(.option) { mods |= UInt32(optionKey) }
        if f.contains(.shift) { mods |= UInt32(shiftKey) }
        if f.contains(.command) { mods |= UInt32(cmdKey) }
        let combo = HotKeyCombo(keyCode: code, mods: mods)
        // 允许：有 ⌘/⌥/⌃，或者功能键单按
        guard combo.hasStrongModifier || isFunctionKey(code) else { return nil }
        return combo
    }
}

// MARK: - 系统占用的组合键

/// macOS 的「符号热键」表（系统级快捷键）会在我们的热键之前拿到按键。
/// RegisterEventHotKey 对这类组合**照样返回 noErr**，但按键永远不会到达我们这里，
/// 表现为「注册成功、按了没反应」。所以要主动读表并提示。
enum SystemHotKeys {
    struct Entry {
        let keyCode: UInt32
        let mods: UInt32
        let name: String
    }

    /// 符号热键 id → 人类可读名字（只列常见的）
    private static let names: [Int: String] = [
        64: L("Spotlight 搜索"),
        65: L("访达「搜索这台 Mac」"),
        60: L("选择上一个输入法"),
        61: L("选择输入法菜单中的下一个输入法"),
        27: L("访达「显示简介」"),
        32: L("调度中心"),
        33: L("调度中心：显示桌面"),
        34: L("调度中心：应用窗口"),
        36: L("调度中心：显示桌面"),
        79: L("调度中心：向左移动空间"),
        80: L("调度中心：向右移动空间"),
        98: L("截图与录屏"),
        175: L("听写"),
        179: L("朗读所选内容"),
        181: L("切换全键盘控制"),
        184: L("打开／关闭缩放"),
    ]

    private static var cache: [Entry]?

    static func entries() -> [Entry] {
        if let c = cache { return c }
        var result: [Entry] = []
        let path = ("~/Library/Preferences/com.apple.symbolichotkeys.plist" as NSString).expandingTildeInPath
        if let data = FileManager.default.contents(atPath: path),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let table = plist["AppleSymbolicHotKeys"] as? [String: Any] {
            for (idText, raw) in table {
                guard let id = Int(idText),
                      let dict = raw as? [String: Any],
                      let enabled = dict["enabled"] as? Bool, enabled,
                      let value = dict["value"] as? [String: Any],
                      let params = value["parameters"] as? [Any], params.count >= 3,
                      let code = params[1] as? Int,
                      let nsMods = params[2] as? Int else { continue }
                if let name = names[id] {
                    result.append(Entry(keyCode: UInt32(code), mods: carbon(fromNS: nsMods), name: name))
                }
            }
        }
        cache = result
        return result
    }

    /// NSEvent 修饰位 → Carbon 修饰位
    private static func carbon(fromNS m: Int) -> UInt32 {
        var out: UInt32 = 0
        if m & (1 << 20) != 0 { out |= UInt32(cmdKey) }
        if m & (1 << 19) != 0 { out |= UInt32(optionKey) }
        if m & (1 << 18) != 0 { out |= UInt32(controlKey) }
        if m & (1 << 17) != 0 { out |= UInt32(shiftKey) }
        return out
    }

    /// 该组合是否被系统占用；占用则返回原因
    static func conflict(with combo: HotKeyCombo) -> String? {
        for e in entries() where e.keyCode == combo.keyCode && e.mods == combo.mods {
            return e.name
        }
        // 表情与符号面板（不写在符号热键表里，由输入法模块处理）
        if combo.keyCode == UInt32(kVK_Space),
           combo.mods == UInt32(controlKey | cmdKey) {
            return L("表情与符号面板")
        }
        return nil
    }

    /// 推荐给用户的候选（全部避开系统表里的组合）
    static let candidates: [(String, HotKeyCombo)] = [
        ("⌥⌘F", HotKeyCombo(keyCode: UInt32(kVK_ANSI_F), mods: UInt32(optionKey | cmdKey))),
        ("⌃⌥F", HotKeyCombo(keyCode: UInt32(kVK_ANSI_F), mods: UInt32(controlKey | optionKey))),
        ("⇧⌘Space", HotKeyCombo(keyCode: UInt32(kVK_Space), mods: UInt32(shiftKey | cmdKey))),
        ("⌥⌘S", HotKeyCombo(keyCode: UInt32(kVK_ANSI_S), mods: UInt32(optionKey | cmdKey))),
        ("F8", HotKeyCombo(keyCode: UInt32(kVK_F8), mods: 0)),
    ]
}

// MARK: - 注册中心

final class HotKeyCenter: ObservableObject {
    static let shared = HotKeyCenter()

    enum Status: Equatable {
        case disabled
        case active
        case failed(OSStatus)
        case conflict(String)

        var isOK: Bool { self == .active }
        var isProblem: Bool { if case .failed = self { return true }; if case .conflict = self { return true }; return false }

        var text: String {
            switch self {
            case .disabled: return L("已禁用；点程序坞图标可重新打开，或回到这里启用")
            case .active: return L("已生效")
            case .failed: return L("注册失败，该组合可能被其他 App 占用，请换一个")
            case .conflict(let why): return L("与系统快捷键「") + "\(why)" + L("」冲突，请换一个组合")
            }
        }
    }

    @Published private(set) var combo: HotKeyCombo = .default
    @Published private(set) var enabled = true
    @Published private(set) var status: Status = .disabled
    @Published private(set) var lastFired: Date?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var handlerInstalled = false
    private(set) var installStatus: OSStatus = -1

    private static let signature: OSType = 0x4D46_484B   // 'MFHK'
    private static let defaultsKey = "MiaoFindHotKey"

    // MARK: 生命周期

    func start() {
        load()
        if enabled { _ = apply(combo, enabled: true, persist: false) }
        else { status = .disabled }
    }

    /// 只读检查：在不改注册/不写偏好的前提下，某个组合是否与系统快捷键冲突（供录制回滚自检）
    static func conflictPreview(with combo: HotKeyCombo) -> String? {
        SystemHotKeys.conflict(with: combo)
    }

    /// 换一个组合（或启用/禁用）。返回值给 UI 立刻用。
    /// 冲突或注册失败时回滚旧组合并保留旧注册（或旧禁用状态），不把用户留在坏组合上。
    @discardableResult
    func apply(_ newCombo: HotKeyCombo, enabled newEnabled: Bool, persist: Bool = true) -> Status {
        let oldCombo = combo
        let oldEnabled = enabled
        let isChangingCombo = newCombo != oldCombo
        let failed: Status? = {
            unregister()
            combo = newCombo
            enabled = newEnabled
            if persist { save() }

            guard newEnabled else {
                status = .disabled
                return nil
            }
            installHandlerIfNeeded()

            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: HotKeyCenter.signature, id: 1)
            let st = RegisterEventHotKey(newCombo.keyCode, newCombo.mods, id,
                                         GetApplicationEventTarget(), 0, &ref)
            if st != noErr {
                unregister()
                status = .failed(st)
                return .failed(st)
            }
            hotKeyRef = ref
            if let why = SystemHotKeys.conflict(with: newCombo) {
                // 注册动作本身成功，但系统会先接管这个按键；同样需要先注销再回滚
                unregister()
                status = .conflict(why)
                return .conflict(why)
            }
            status = .active
            return nil
        }()

        if let failed {
            // 回滚：只有「录制新组合」才退回旧组合；启用旧组合失败时保留原组合本身
            let rollbackCombo = isChangingCombo ? oldCombo : newCombo
            let rollbackEnabled = isChangingCombo ? oldEnabled : false
            _ = apply(rollbackCombo, enabled: rollbackEnabled, persist: isChangingCombo)
            status = failed
        }
        return status
    }

    func clearLastFired() { lastFired = nil }

    /// 自检用：造一个 kEventHotKeyPressed 直接投递到本进程事件目标，
    /// 验证「事件 → 处理器 → 开关窗」这条链路（不经过窗口服务器的全局热键匹配）
    @discardableResult
    func postSyntheticHotKey() -> OSStatus {
        var evt: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                          0, EventAttributes(kEventAttributeNone), &evt) == noErr,
              let e = evt else { return OSStatus(paramErr) }
        var hkID = EventHotKeyID(signature: HotKeyCenter.signature, id: 1)
        SetEventParameter(e, EventParamName(kEventParamDirectObject),
                          EventParamType(typeEventHotKeyID),
                          MemoryLayout<EventHotKeyID>.size, &hkID)
        let st = SendEventToEventTarget(e, GetApplicationEventTarget())
        ReleaseEvent(e)
        return st
    }

    var debugHandlerInstalled: Bool { handlerInstalled }
    var debugInstallStatus: OSStatus { installStatus }
    var debugLastFired: Date? { lastFired }

    func disable() { _ = apply(combo, enabled: false) }
    func enable() { _ = apply(combo, enabled: true) }
    func restoreDefault() { _ = apply(.default, enabled: true) }

    private func unregister() {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let st = InstallEventHandler(GetApplicationEventTarget(), { (_, event, _) -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard err == noErr, hkID.signature == HotKeyCenter.signature else {
                return OSStatus(eventNotHandledErr)
            }
            // 碳事件处理器本来就在主线程；直接执行，少一次派发，响应更快
            if Thread.isMainThread {
                HotKeyCenter.shared.lastFired = Date()
                AppDelegate.toggleMainWindow()
            } else {
                DispatchQueue.main.async {
                    HotKeyCenter.shared.lastFired = Date()
                    AppDelegate.toggleMainWindow()
                }
            }
            return noErr
        }, 1, &type, nil, &handlerRef)
        installStatus = st
        handlerInstalled = (st == noErr)
    }

    // MARK: 持久化

    private func load() {
        guard let d = UserDefaults.standard.dictionary(forKey: HotKeyCenter.defaultsKey),
              let code = d["keyCode"] as? Int, let mods = d["mods"] as? Int else {
            combo = .default
            enabled = true
            return
        }
        combo = HotKeyCombo(keyCode: UInt32(code), mods: UInt32(mods))
        enabled = (d["enabled"] as? Bool) ?? true
    }

    private func save() {
        UserDefaults.standard.set(["keyCode": Int(combo.keyCode),
                                   "mods": Int(combo.mods),
                                   "enabled": enabled],
                                  forKey: HotKeyCenter.defaultsKey)
    }
}

// MARK: - 快捷键录制器（AppKit 视图，SwiftUI 包装）

final class HotKeyRecorderView: NSView {
    var combo: HotKeyCombo?
    var onCapture: ((HotKeyCombo?) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?

    private var recording = false {
        didSet {
            needsDisplay = true
            onRecordingChanged?(recording)
        }
    }

    /// 全局热键被关掉时，录制框也不该能点进去录
    var isDisabled = false

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 132, height: 28) }

    // MARK: 无障碍（自绘 NSView 默认对 VoiceOver 是不可见元素）

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { L("全局快捷键") }
    override func accessibilityValue() -> Any? {
        guard let combo else { return L("未设置") }
        return combo.display
    }
    override func accessibilityHelp() -> String? {
        L("按一下开始录制，然后按下组合键；按删除键清空组合键并停用全局热键")
    }
    override func accessibilityPerformPress() -> Bool {
        guard !isDisabled else { return false }
        window?.makeFirstResponder(self)
        recording = true
        return true
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard !isDisabled else { return }
        window?.makeFirstResponder(self)
        recording = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording, event.type == .keyDown {
            capture(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        capture(event)
    }

    private func capture(_ event: NSEvent) {
        // Esc 取消
        if event.keyCode == UInt16(kVK_Escape) {
            recording = false
            return
        }
        // ⌫ / ⌦ 清空 = 禁用
        if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
            recording = false
            onCapture?(nil)
            return
        }
        guard let c = HotKeyCombo.from(event: event) else {
            NSSound.beep()   // 必须带 ⌘/⌥/⌃，或单按功能键
            return
        }
        recording = false
        onCapture?(c)
    }

    override func flagsChanged(with event: NSEvent) {
        // 录制中也刷新一下，让用户看到当前按住了哪些修饰键
        if recording { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
        (recording ? NSColor.controlAccentColor.withAlphaComponent(0.10)
                   : NSColor.controlBackgroundColor).setFill()
        path.fill()

        let borderColor: NSColor = recording
            ? NSColor.controlAccentColor
            : (window?.firstResponder === self ? NSColor.controlAccentColor.withAlphaComponent(0.55) : NSColor.separatorColor)
        borderColor.setStroke()
        path.lineWidth = recording ? 1.6 : 1
        path.stroke()

        let text: String
        let attrs: [NSAttributedString.Key: Any]
        if recording {
            text = L("按下组合键…")
            attrs = [.font: NSFont.systemFont(ofSize: 11.5),
                     .foregroundColor: NSColor.secondaryLabelColor]
        } else if let c = combo {
            text = c.display
            attrs = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                     .foregroundColor: NSColor.labelColor]
        } else {
            text = L("已禁用")
            attrs = [.font: NSFont.systemFont(ofSize: 11.5),
                     .foregroundColor: NSColor.tertiaryLabelColor]
        }
        let size = (text as NSString).size(withAttributes: attrs)
        let origin = NSPoint(x: (bounds.width - size.width) / 2,
                             y: (bounds.height - size.height) / 2)
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }
}

struct HotKeyRecorder: NSViewRepresentable {
    var combo: HotKeyCombo?
    var disabled: Bool
    var onCapture: (HotKeyCombo?) -> Void

    func makeNSView(context: Context) -> HotKeyRecorderView {
        let v = HotKeyRecorderView()
        v.combo = combo
        v.onCapture = onCapture
        return v
    }

    func updateNSView(_ v: HotKeyRecorderView, context: Context) {
        v.combo = combo
        v.onCapture = onCapture
        v.isDisabled = disabled
        v.setAccessibilityEnabled(!disabled)
        v.needsDisplay = true
    }
}


// MARK: - 轻量开关（自绘，保证在任意渲染路径下都一致）

struct MiniToggle: View {
    var isOn: Bool
    var onChange: (Bool) -> Void

    var body: some View {
        Button {
            onChange(!isOn)
        } label: {
            Capsule()
                .fill(isOn ? Color.accentColor : Color.primary.opacity(0.14))
                .frame(width: 34, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                        .padding(2)
                }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: isOn)
        .help(isOn ? L("点击禁用全局热键") : L("点击启用全局热键"))
    }
}
