import AppKit
import SwiftUI

// MARK: - 独立设置窗（macOS 原生偏好窗形态：标题栏 + 顶部分段，无「完成」按钮）

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    /// 调试截图用：启动时指定初始页签
    nonisolated(unsafe) static var initialTab: SettingsTab?

    private weak var window: NSWindow?
    /// 自动 fit 正在改窗时忽略 windowDidResize，避免把自动动画误判成用户手动调窗
    private var fitting = false

    /// 分段栏 + 索引页底栏的高度（自适应窗口高度时预留）
    private static func chromeHeight(for tab: SettingsTab) -> CGFloat {
        let bar: CGFloat = 12 + 24 + 12 + 1          // 分段栏上内边距 + 控件 + 下内边距 + 分隔线
        return bar + (tab == .index ? 78 : 0)        // 索引页底栏：三行文字 + 上下内边距
    }

    /// 内容高度 → 窗口内容高度（下限 180 兜底、上限 640 封顶），抽成纯函数便于自检
    static func height(for contentHeight: CGFloat, tab: SettingsTab) -> CGFloat {
        min(max(contentHeight + chromeHeight(for: tab), 180), 640)
    }

    func show(model: AppModel) {
        if let w = window {
            model.applySavedTheme()
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }

        let host = NSHostingController(rootView: SettingsView().environmentObject(model))
        let w = NSWindow(contentViewController: host)
        w.title = L("秒搜设置")
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.titlebarAppearsTransparent = false
        w.titleVisibility = .visible
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 500, height: 160)
        w.center()
        w.delegate = self
        // Esc 关闭：把关闭按钮的等效键设成 Esc，和原生偏好窗一致（比藏一个隐形按钮干净）
        w.standardWindowButton(.closeButton)?.keyEquivalent = "\u{1b}"
        window = w

        let tab = SettingsWindowController.initialTab ?? .index
        model.applySavedTheme()          // 尊重保存的主题，同时不覆盖 MF_DARK / MF_LIGHT
        let height = max(180, host.view.fittingSize.height + Self.chromeHeight(for: tab))
        fitting = true
        w.setContentSize(NSSize(width: 560, height: min(height, 640)))
        fitting = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.performClose(nil)
    }

    /// 用户是否手动调过窗口：一旦手动调整，自动 fit 不再覆盖用户尺寸
    private var userResized = false

    /// 按内容实际高度收缩/伸展窗口（切页签、出现提示行时都跟着变），只动下边缘，顶部不跳
    func fit(contentHeight: CGFloat, tab: SettingsTab) {
        guard let w = window, contentHeight > 1, !userResized else { return }
        let desired = Self.height(for: contentHeight, tab: tab)
        let current = w.contentLayoutRect.height
        guard abs(desired - current) > 6 else { return }      // 死区：避免「测量 → 布局 → 再测量」来回抖
        let frame = w.frame
        let titleBar = frame.height - w.contentLayoutRect.height
        let newSize = NSSize(width: frame.width, height: desired + titleBar)
        let newOrigin = NSPoint(x: frame.minX, y: frame.maxY - newSize.height)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
            w.animator().setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        }
        // 动画帧可能异步到达，延迟解除 fit 标记，避免把自动动画误判成用户手动调窗
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.fitting = false
        }
    }

    /// 外观主题：system / light / dark
    func applyTheme(_ theme: String) {
        switch theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        SettingsWindowController.initialTab = nil
    }

    func windowDidResize(_ notification: Notification) {
        // 自动 fit 的动画帧不算用户操作；只有用户拖拽/双击标题栏等手动改窗才锁定尺寸
        guard !fitting, window != nil else { return }
        userResized = true
    }
}
