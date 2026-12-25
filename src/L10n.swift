import Foundation
import AppKit

// MARK: - 界面语言

enum AppLanguage: String, CaseIterable, Identifiable {
    case zh = "zh"
    case en = "en"
    case ru = "ru"

    var id: String { rawValue }

    /// 语言的自称，任何界面语言下都这么写
    var nativeName: String {
        switch self {
        case .zh: return "简体中文"
        case .en: return "English"
        case .ru: return "Русский"
        }
    }
}

// MARK: - 文案查表

enum L10n {
    static let defaultsKey = "MiaoFindLanguage"

    /// 命令行指定的语言：--lang zh|en|ru；--selftest 一律用中文，避免自检断言受语言影响
    /// 用户手动切换语言后可清除，不再强行覆盖偏好
    static private(set) var argOverride: AppLanguage? = {
        let args = CommandLine.arguments
        if args.contains("--selftest") { return .zh }
        if let i = args.firstIndex(of: "--lang"), i + 1 < args.count,
           let lang = AppLanguage(rawValue: args[i + 1].lowercased()) {
            return lang
        }
        return nil
    }()

    /// 已保存的语言偏好；没有保存过时默认简体中文（主语言）
    static var stored: AppLanguage {
        if let s = UserDefaults.standard.string(forKey: defaultsKey),
           let l = AppLanguage(rawValue: s) {
            return l
        }
        return .zh
    }

    static var current: AppLanguage {
        get { argOverride ?? stored }
        set {
            // 命令行 --lang 覆盖运行期语言时，用户切换语言必须生效，不能被 argOverride 顶回去
            if argOverride != nil { L10n.argOverride = nil }
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    /// 取指定语言的文案（默认取当前语言）
    static func text(_ zh: String, _ lang: AppLanguage? = nil) -> String {
        let target = lang ?? current
        guard target != .zh else { return zh }
        guard let tr = L10nTable.table[zh] else { return zh }
        return target == .en ? tr.en : tr.ru
    }

    /// 切换语言：写偏好，然后提示重启（SwiftUI 的菜单与窗口标题无法热更）
    static func apply(_ lang: AppLanguage) {
        guard lang != stored else { return }
        current = lang
        let alert = NSAlert()
        alert.messageText = text("界面语言已切换", lang)
        alert.informativeText = text("重启秒搜后，界面与菜单会整体切换到新语言。", lang)
        alert.addButton(withTitle: text("立即重启", lang))
        alert.addButton(withTitle: text("稍后", lang))
        alert.alertStyle = .informational
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            relaunch()
        }
    }

    static func relaunch() {
        let url = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// 统一入口：中文原文即 key，查不到就回退中文
func L(_ zh: String) -> String { L10n.text(zh) }
