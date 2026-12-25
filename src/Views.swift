import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 设计令牌
//
// 全部走系统语义色，深色模式由系统自动适配；不写死 hex（缩略图角标除外）。

enum UI {
    static let label     = Color(nsColor: .labelColor)
    static let secondary = Color(nsColor: .secondaryLabelColor)
    static let tertiary  = Color(nsColor: .tertiaryLabelColor)
    static let quaternary = Color(nsColor: .quaternaryLabelColor)
    static let separator = Color(nsColor: .separatorColor)
    static let grid      = Color(nsColor: .gridColor)
    static let panel     = Color(nsColor: .controlBackgroundColor)
    static let field     = Color(nsColor: .textBackgroundColor)

    // 圆角阶梯
    static let rControl: CGFloat = 8
    static let rPanel: CGFloat = 10
    static let rRow: CGFloat = 6

    // 行身材
    static let rowHeight: CGFloat = 28
    static let sizeColumn: CGFloat = 64
    static let dateColumn: CGFloat = 120
}

// MARK: - 可接管方向键的输入框

final class KeyTextField: NSTextField {
    var onMove: ((Int) -> Void)?
    var onPage: ((Int) -> Void)?
    var onJump: ((Bool) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCopyPath: (() -> Void)?
    var onReveal: (() -> Void)?
    var onFocus: ((Bool) -> Void)?
    var onTogglePreview: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onRefresh: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder()
        if r { onFocus?(true) }
        return r
    }

    override func resignFirstResponder() -> Bool {
        let r = super.resignFirstResponder()
        if r { onFocus?(false) }
        return r
    }

    override func keyDown(with event: NSEvent) {
        // 中文输入法组字期间（marked text）一律放行，绝不劫持按键
        if let editor = currentEditor() as? NSTextView, editor.hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let cmd = event.modifierFlags.contains(.command)
        let opt = event.modifierFlags.contains(.option)
        let ctrl = event.modifierFlags.contains(.control)

        switch event.keyCode {
        case 125:                                   // ↓
            if cmd { onJump?(false) } else if opt { onPage?(1) } else { onMove?(1) }
            return
        case 126:                                   // ↑
            if cmd { onJump?(true) } else if opt { onPage?(-1) } else { onMove?(-1) }
            return
        case 36, 76: onSubmit?(); return             // ↵
        case 53: onCancel?(); return                 // Esc
        case 45 where ctrl: onMove?(1); return       // ⌃N
        case 35 where ctrl: onMove?(-1); return      // ⌃P
        default: break
        }

        if cmd, let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "c" {
                let hasSel = (currentEditor()?.selectedRange.length ?? 0) > 0
                if !hasSel { onCopyPath?(); return }
            }
            if ch == "r" {
                // ⌘R / ⇧⌘R 都是重新扫描（与菜单一致），⌥⌘R 在访达中显示所选
                if event.modifierFlags.contains(.option) { onReveal?() } else { onRefresh?() }
                return
            }
            if ch == "i" { onTogglePreview?(); return }
            if ch == "y" { onQuickLook?(); return }
        }
        super.keyDown(with: event)
    }
}

struct SearchFieldView: NSViewRepresentable {
    @Binding var text: String
    var onMove: (Int) -> Void
    var onPage: (Int) -> Void
    var onJump: (Bool) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void
    var onCopyPath: () -> Void
    var onReveal: () -> Void
    var onFocusChange: (Bool) -> Void
    var onTogglePreview: () -> Void
    var onQuickLook: () -> Void
    var onRefresh: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> KeyTextField {
        let f = KeyTextField()
        f.delegate = context.coordinator
        f.isBordered = false
        f.isBezeled = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 15, weight: .regular)
        f.placeholderString = "搜索文件与文件夹"
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.lineBreakMode = .byClipping
        f.textColor = .labelColor
        f.allowsEditingTextAttributes = false
        bind(f)
        DispatchQueue.main.async {
            f.window?.makeFirstResponder(f)
            if let editor = f.currentEditor() {
                editor.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0)
            }
        }
        return f
    }

    private func bind(_ f: KeyTextField) {
        f.onMove = onMove
        f.onPage = onPage
        f.onJump = onJump
        f.onSubmit = onSubmit
        f.onCancel = onCancel
        f.onCopyPath = onCopyPath
        f.onReveal = onReveal
        f.onFocus = onFocusChange
        f.onTogglePreview = onTogglePreview
        f.onQuickLook = onQuickLook
        f.onRefresh = onRefresh
    }

    func updateNSView(_ f: KeyTextField, context: Context) {
        context.coordinator.parent = self
        bind(f)
        if f.stringValue != text { f.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchFieldView
        init(_ p: SearchFieldView) { parent = p }

        func controlTextDidChange(_ obj: Notification) {
            guard let f = obj.object as? NSTextField else { return }
            parent.text = f.stringValue
        }
    }
}

// MARK: - 背景层（默认纯色；可选自定义图片）

struct BackgroundLayer: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if let img = model.backgroundImage {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: model.bgBlur)
                        .overlay(Color(nsColor: .windowBackgroundColor).opacity(model.bgScrim))
                }
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - 主界面

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var focused = false

    var body: some View {
        GeometryReader { geo in
            let showPane = model.showPreview && geo.size.width >= 1040 && !model.rows.isEmpty
            let listWidth = geo.size.width - (showPane ? 300 : 0)
            let nameWidth = min(320, max(170, (listWidth - 60) * 0.34))

            VStack(spacing: 0) {
                header
                hairline
                HStack(spacing: 0) {
                    content(nameWidth: nameWidth, listWidth: listWidth)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showPane {
                        verticalHairline
                        PreviewPane(row: model.selectedRow)
                            .frame(width: 300)
                            .padding(.vertical, 10)
                            .padding(.trailing, 10)
                    }
                }
                hairline
                footer
            }
            .background(BackgroundLayer())
        }
        .ignoresSafeArea()
        .frame(minWidth: 960, minHeight: 600)
        .overlay {
            if model.protectedGuidePending {
                ProtectedGuideOverlay()
                    .environmentObject(model)
            }
        }
        .onChange(of: model.showSettings) { presented in
            // 设置是独立偏好窗（即时生效，无「完成」保存步骤）
            if presented {
                SettingsWindowController.shared.show(model: model)
                model.showSettings = false
            }
        }
    }

    private var hairline: some View {
        Rectangle().fill(UI.separator).frame(height: 1)
    }

    private var verticalHairline: some View {
        Rectangle().fill(UI.separator).frame(width: 1)
    }

    // MARK: 顶栏

    private var header: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                searchField
                Spacer(minLength: 12)
                sortMenu
                toolButton(model.showPreview ? "sidebar.right" : "sidebar.squares.right",
                           hint: model.showPreview ? "隐藏预览面板 ⌘I" : "显示预览面板 ⌘I",
                           active: model.showPreview) {
                    model.showPreview.toggle()
                }
                toolButton("slider.horizontal.3", hint: "索引设置 ⌘,", active: false) {
                    model.showSettings = true
                }
            }
            filterBar
        }
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .padding(.top, 30)
        .padding(.bottom, 10)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(focused ? Color.accentColor : UI.secondary)

            SearchFieldView(
                text: $model.query,
                onMove: { model.moveSelection($0) },
                onPage: { model.moveSelection($0 * 10) },
                onJump: { model.jumpSelection(toTop: $0) },
                onSubmit: { model.activateSelected() },
                onCancel: { model.escape() },
                onCopyPath: { model.copySelectedPath() },
                onReveal: { model.revealSelected() },
                onFocusChange: { focused = $0 },
                onTogglePreview: { model.showPreview.toggle() },
                onQuickLook: { model.quickLookSelected() },
                onRefresh: { model.refreshIndex() }
            )
            .frame(height: 22)

            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(UI.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清空 ⌘A 后按 Delete，或按 Esc")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .frame(maxWidth: 620)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(UI.field)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused ? Color.accentColor.opacity(0.42) : UI.separator, lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.12), value: focused)
    }

    private var sortMenu: some View {
        Menu {
            ForEach(SortKey.allCases) { k in
                Button {
                    if model.sortKey == k {
                        model.sortAscending.toggle()
                    } else {
                        model.sortKey = k
                        model.sortAscending = (k != .date && k != .size)
                    }
                } label: {
                    if model.sortKey == k {
                        Label("\(k.title)  \(model.sortAscending ? "↑" : "↓")", systemImage: "checkmark")
                    } else {
                        Text(k.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.sortKey.title)
                    .font(.system(size: 11))
                if model.sortKey != .relevance {
                    Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
            }
            .foregroundStyle(UI.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("排序方式")
    }

    private var filterBar: some View {
        HStack(spacing: 4) {
            ForEach(KindFilter.allCases) { f in
                FilterTab(title: f.title, on: model.kindFilter == f, count: model.count(for: f)) {
                    model.kindFilter = f
                }
            }
            Spacer(minLength: 0)
        }
        .animation(.easeInOut(duration: 0.15), value: model.kindFilter)
    }

    private func toolButton(_ symbol: String, hint: String, active: Bool,
                            action: @escaping () -> Void) -> some View {
        ToolIconButton(symbol: symbol, hint: hint, active: active, action: action)
    }

    // MARK: 结果区

    @ViewBuilder
    private func content(nameWidth: CGFloat, listWidth: CGFloat) -> some View {
        if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
            EmptyState()
        } else if model.rows.isEmpty {
            NoResult()
        } else {
            VStack(spacing: 0) {
                ColumnHeader(nameWidth: nameWidth)
                hairline
                resultList(nameWidth: nameWidth)
            }
        }
    }

    private func resultList(nameWidth: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { idx, row in
                        ResultRow(row: row, query: model.query,
                                  selected: idx == model.selection,
                                  nameWidth: nameWidth)
                            .id(row.id)
                            .onTapGesture(count: 2) { model.activate(row) }
                            .onTapGesture { model.select(idx) }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(row.name)，\(row.path)")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { model.activate(row) }
                            .contextMenu {
                                Button("打开") { model.activate(row) }
                                Button("在访达中显示") { model.reveal(row) }
                                Button("快速查看") { model.quickLookSelected() }
                                Divider()
                                Button("拷贝路径") { model.copyPath(row) }
                                Button("拷贝此文件") { model.copyFile(row) }
                            }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selection) { new in
                guard new >= 0, new < model.rows.count else { return }
                proxy.scrollTo(model.rows[new].id, anchor: .center)
            }
        }
    }

    // MARK: 底栏

    private var footer: some View {
        HStack(spacing: 10) {
            if model.isIndexing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                        .frame(width: 12, height: 12)
                    Text("正在建立索引 · \(AppModel.grouped(model.scanned)) 项")
                }
                .font(.system(size: 11))
                .foregroundStyle(UI.secondary)
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(nsColor: .systemGreen))
                        .frame(width: 6, height: 6)
                    Text(model.query.isEmpty ? "就绪" : "\(AppModel.grouped(model.rows.count)) 项结果")
                        .font(.system(size: 11))
                        .foregroundStyle(UI.secondary)
                }
            }

            if model.truncated {
                // 橙色之外再加图标，别让颜色成为唯一载体
                Label(model.sortKey == .relevance
                      ? "结果较多，补充关键词可缩小范围"
                      : "结果较多，已按\(model.sortKey.title)排序前 \(AppModel.grouped(model.rows.count)) 条",
                      systemImage: "info.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .systemOrange))
            }

            if model.hiddenAutoIncluded {
                Text("查询以 . 开头，已包含隐藏项")
                    .font(.system(size: 11))
                    .foregroundStyle(UI.tertiary)
            }

            if !model.protectedDeniedPaths.isEmpty || model.protectedPrunedCount > 0 {
                Button {
                    model.showSettings = true
                } label: {
                    Label(model.protectedDeniedPaths.isEmpty
                          ? "已跳过 \(model.protectedPrunedCount) 个受保护位置"
                          : "\(model.protectedDeniedPaths.count) 个位置未授权，已跳过",
                          systemImage: "lock.shield")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
                .buttonStyle(.plain)
                .help("在设置「系统保护位置」中查看、授权或重新开启")
            }

            if model.sortKey != .relevance {
                Button {
                    model.sortByRelevance()
                } label: {
                    Text("回到相关度")
                        .font(.system(size: 10.5))
                        .foregroundStyle(UI.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )
                }
                .buttonStyle(.plain)
                .help("取消列排序，恢复相关度顺序")
            }

            Spacer(minLength: 8)

            HStack(spacing: 12) {
                if !model.rows.isEmpty {
                    Text(String(format: "%.0f ms", model.elapsedMS))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(UI.tertiary)
                }
                Text("\(AppModel.grouped(model.isIndexing ? model.scanned : model.indexCount)) 个条目")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(UI.tertiary)
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }
}

// MARK: - 首次权限引导（应用内说明，用户选择后才触发系统弹窗）

struct ProtectedGuideOverlay: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.accentColor)
                    Text("部分个人文件夹受系统保护")
                        .font(.system(size: 15, weight: .semibold))
                }

                Text("秒搜可以为以下位置建立文件名索引。你可以授权访问，也可以先跳过；跳过的位置会被持久记录，之后不会反复弹窗，可随时在「设置 › 系统保护位置」中重新开启。")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.guideLocations) { loc in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(loc.name)
                                .font(.system(size: 12, weight: .medium))
                            Text(loc.detail)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.10))
                )

                Text("秒搜只在本机建立文件名索引，不上传任何文件内容。照片与音乐资料库默认整体跳过，可在设置中单独开启。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button("打开系统设置授予完全磁盘访问") {
                        model.guideOpenFDA()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))

                    Spacer()

                    Button("暂时跳过") {
                        model.guideSkip()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("授权访问并扫描") {
                        model.guideAllow()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 480)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("系统保护位置访问说明")
    }
}

// MARK: - 工具栏图标按钮

struct ToolIconButton: View {
    let symbol: String
    let hint: String
    let active: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(active ? UI.label : UI.secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(hovered ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
        .help(hint)
    }
}

// MARK: - 类型筛选标签

struct FilterTab: View {
    let title: String
    let on: Bool
    let count: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: on ? .medium : .regular))
                if on && count > 0 {
                    Text(AppModel.grouped(count))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(UI.tertiary)
                }
            }
            .foregroundStyle(on ? UI.label : UI.secondary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: UI.rControl, style: .continuous)
                    .fill(on ? Color.accentColor.opacity(0.14)
                              : Color.primary.opacity(hovered ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}

// MARK: - 列头

struct ColumnHeader: View {
    @EnvironmentObject var model: AppModel
    let nameWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            HeaderCell(title: "名称", key: .name, width: nameWidth, align: .leading)
            HeaderCell(title: "位置", key: .path, width: nil, align: .leading)
            HeaderCell(title: "大小", key: .size, width: UI.sizeColumn, align: .trailing)
            HeaderCell(title: "修改时间", key: .date, width: UI.dateColumn, align: .trailing)
        }
        .font(.system(size: 10.5))
        .padding(.leading, 48)
        .padding(.trailing, 16)
        .frame(height: 22)
    }
}

/// 单个可点击列头：整块热区 + hover 反馈 + 排序箭头（方向与 sortAscending 一致）
private struct HeaderCell: View {
    @EnvironmentObject var model: AppModel
    let title: String
    let key: SortKey
    let width: CGFloat?
    let align: Alignment

    @State private var hovered = false

    private var active: Bool { model.sortKey == key }
    private var trailing: Bool { align == .trailing }

    var body: some View {
        Button {
            model.sortBy(key)
        } label: {
            content
                .padding(.horizontal, 6)
                .frame(width: width, height: 20, alignment: align)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: align)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(hovered ? 0.05 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            hovered = h
            if h { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .help(active ? "按\(title)排序（当前\(model.sortAscending ? "升序" : "降序")，点击反向）"
                     : "按\(title)排序")
    }

    @ViewBuilder
    private var content: some View {
        HStack(spacing: 3) {
            if active && trailing { arrow }
            Text(title)
                .foregroundStyle(active ? Color.primary.opacity(0.85) : UI.secondary)
            if active && !trailing { arrow }
        }
    }

    private var arrow: some View {
        Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .transition(.opacity)
    }
}

// MARK: - 结果行

struct ResultRow: View {
    let row: RowModel
    let query: String
    let selected: Bool
    let nameWidth: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            FileIconView(row: row, size: 16)
                .frame(width: 24, alignment: .center)
                .padding(.trailing, 8)

            highlightedName
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: nameWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            Text(row.parent)
                .font(.system(size: 11))
                .foregroundStyle(UI.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)

            Text(row.isDir ? "—" : AppModel.readableSize(row.size))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(UI.secondary)
                .frame(width: UI.sizeColumn, alignment: .trailing)
                .padding(.trailing, 12)

            Text(ResultRow.dateString(row.mtime))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(UI.secondary)
                .frame(width: UI.dateColumn, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: UI.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: UI.rRow, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(scheme == .dark ? 0.20 : 0.13)
                               : Color.primary.opacity(hovered ? 0.055 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: UI.rRow, style: .continuous)
                .strokeBorder(selected ? Color.accentColor.opacity(scheme == .dark ? 0.45 : 0.30)
                                       : Color.clear,
                              lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.1), value: selected)
        .help(row.path)
    }

    private var highlightedName: Text {
        let q = query.trimmingCharacters(in: .whitespaces)
        let tokens = q.split(separator: " ").map(String.init).filter { !$0.isEmpty && !$0.contains("/") }
        guard !tokens.isEmpty else {
            var plain = AttributedString(row.name)
            plain.font = .system(size: 12)
            return Text(plain)
        }
        var pieces: [(String, Bool)] = []
        var cursor = row.name.startIndex
        while cursor < row.name.endIndex {
            var hitRange: Range<String.Index>? = nil
            for t in tokens {
                if let r = row.name.range(of: t, options: [.caseInsensitive, .diacriticInsensitive],
                                          range: cursor..<row.name.endIndex) {
                    if hitRange == nil || r.lowerBound < hitRange!.lowerBound { hitRange = r }
                }
            }
            guard let r = hitRange else {
                pieces.append((String(row.name[cursor...]), false))
                break
            }
            if r.lowerBound > cursor {
                pieces.append((String(row.name[cursor..<r.lowerBound]), false))
            }
            pieces.append((String(row.name[r]), true))
            cursor = r.upperBound
        }
        guard pieces.contains(where: { $0.1 }) else {
            var plain = AttributedString(row.name)
            plain.font = .system(size: 12)
            return Text(plain)
        }
        var attributed = AttributedString()
        for (s, hit) in pieces {
            var piece = AttributedString(s)
            piece.font = .system(size: 12, weight: hit ? .semibold : .regular)
            piece.foregroundColor = hit ? Color.accentColor : UI.label
            attributed.append(piece)
        }
        return Text(attributed)
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func dateString(_ d: Date) -> String {
        if d.timeIntervalSince1970 <= 0 { return "" }
        return formatter.string(from: d)
    }
}

// MARK: - 真实文件图标

enum FileIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        return c
    }()

    static func icon(for row: RowModel) -> NSImage {
        let key: String
        if row.isDir {
            key = "dir:" + row.path
        } else if row.ext == "app" {
            key = "app:" + row.path
        } else {
            key = "ext:" + row.ext
        }
        if let hit = cache.object(forKey: key as NSString) { return hit }

        let img: NSImage
        if row.isDir || row.ext == "app" {
            img = NSWorkspace.shared.icon(forFile: row.path)
        } else if let ut = UTType(filenameExtension: row.ext) {
            img = NSWorkspace.shared.icon(for: ut)
        } else {
            img = NSWorkspace.shared.icon(for: .data)
        }
        cache.setObject(img, forKey: key as NSString)
        return img
    }
}

struct FileIconView: View {
    let row: RowModel
    var size: CGFloat = 16

    var body: some View {
        Image(nsImage: FileIconCache.icon(for: row))
            .resizable()
            .interpolation(.high)
            .antialiased(true)
            .frame(width: size, height: size)
    }
}

// MARK: - 右侧预览

struct PreviewPane: View {
    let row: RowModel?
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if let row {
                detail(row)
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: UI.rPanel, style: .continuous)
                .fill(UI.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UI.rPanel, style: .continuous)
                .strokeBorder(UI.separator, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: UI.rPanel, style: .continuous))
    }

    private func detail(_ row: RowModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                FileIconView(row: row, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(UI.label)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(row.kindName)
                        .font(.system(size: 11))
                        .foregroundStyle(UI.secondary)
                }
                Spacer(minLength: 0)
            }

            FilePreviewBlock(row: row)

            VStack(spacing: 0) {
                metaLine("类型", row.kindName)
                metaLine("大小", row.isDir ? "文件夹" : AppModel.readableSize(row.size))
                metaLine("修改", ResultRow.dateString(row.mtime))
            }

            Text(row.path)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(UI.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? 0.07 : 0.045))
                )

            HStack(spacing: 8) {
                Button {
                    model.activate(row)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.forward.app").font(.system(size: 10))
                        Text("打开").font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: UI.rControl, style: .continuous)
                            .fill(Color.accentColor)
                    )
                    .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)

                Button {
                    model.reveal(row)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 10.5))
                        Text("访达").font(.system(size: 11))
                    }
                    .frame(width: 74, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: UI.rControl, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .foregroundStyle(UI.label)
                }
                .buttonStyle(.plain)
                .help("在访达中显示 ⌘R")
            }

            Text("⌘Y 快速查看 · ⌘R 访达 · ⌘C 路径")
                .font(.system(size: 10.5))
                .foregroundStyle(UI.tertiary)

            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "square.dashed")
                .font(.system(size: 20, weight: .ultraLight))
                .foregroundStyle(UI.quaternary)
            Text("选中一项查看详情")
                .font(.system(size: 11))
                .foregroundStyle(UI.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(12)
    }

    private func metaLine(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(k)
                .font(.system(size: 11))
                .foregroundStyle(UI.tertiary)
                .frame(width: 36, alignment: .leading)
            Text(v)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(UI.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - 空状态

struct EmptyState: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var hotKey = HotKeyCenter.shared

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)

            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .ultraLight))
                .foregroundStyle(UI.quaternary)

            Text("输入文件名开始搜索")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(UI.label)
                .padding(.top, 12)

            Text("空格分隔多个关键词 · 带 / 时按目录路径匹配")
                .font(.system(size: 11))
                .foregroundStyle(UI.secondary)
                .padding(.top, 5)

            if !model.recentFiles.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最近打开")
                        .font(.system(size: 11))
                        .foregroundStyle(UI.tertiary)
                        .padding(.bottom, 3)

                    ForEach(model.recentFiles.prefix(5)) { item in
                        RecentRow(item: item)
                    }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(.top, 22)
            } else if !model.recentQueries.isEmpty {
                recentQueries
                    .padding(.top, 22)
            }

            HStack(spacing: 14) {
                hint("↑↓", "选择")
                hint("⌥↑↓", "翻页")
                hint("↵", "打开")
                hint("⌘R", "访达")
                hint("⌘Y", "快速查看")
                hint("⌘I", "预览")
            }
            .padding(.top, 24)

            if hotKey.enabled {
                Text("任何时候按 \(hotKey.combo.display) 呼出或收起窗口")
                    .font(.system(size: 11))
                    .foregroundStyle(UI.tertiary)
                    .padding(.top, 8)
            }

            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var recentQueries: some View {
        HStack(spacing: 6) {
            ForEach(model.recentQueries.prefix(6), id: \.self) { s in
                Button {
                    model.query = s
                } label: {
                    Text(s)
                        .font(.system(size: 11))
                        .foregroundStyle(UI.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: UI.rControl, style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func hint(_ k: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(k)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(UI.secondary)
            Text(label).font(.system(size: 11)).foregroundStyle(UI.tertiary)
        }
    }
}

struct RecentRow: View {
    let item: RecentFile
    @EnvironmentObject var model: AppModel
    @State private var hovered = false

    var body: some View {
        Button {
            model.openRecent(item)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 15, height: 15)
                Text(item.name)
                    .font(.system(size: 12))
                    .foregroundStyle(UI.label)
                    .lineLimit(1)
                    .frame(width: 250, alignment: .leading)
                Text(AppModel.tildePath((item.path as NSString).deletingLastPathComponent))
                    .font(.system(size: 11))
                    .foregroundStyle(UI.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(relative(item.date))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(UI.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: UI.rRow, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.055 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(item.path)
    }

    private var icon: NSImage {
        NSWorkspace.shared.icon(forFile: item.path)
    }

    private func relative(_ d: Date) -> String {
        let f = DateFormatter()
        if Calendar.current.isDateInToday(d) {
            f.dateFormat = "今天 HH:mm"
        } else if Calendar.current.isDateInYesterday(d) {
            f.dateFormat = "昨天 HH:mm"
        } else {
            f.dateFormat = "MM-dd HH:mm"
        }
        return f.string(from: d)
    }
}

struct NoResult: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "questionmark.folder")
                .font(.system(size: 24, weight: .ultraLight))
                .foregroundStyle(UI.quaternary)
            Text("没有找到「\(model.query.trimmingCharacters(in: .whitespaces))」")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(UI.label)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.top, 12)
                .frame(maxWidth: 460)

            if model.isIndexing {
                Text("索引仍在建立，结果可能不完整（\(AppModel.grouped(model.scanned)) 项）")
                    .font(.system(size: 11))
                    .foregroundStyle(UI.secondary)
                    .padding(.top, 6)
            } else if model.kindFilter != .all {
                Button("在「全部」中重新搜索") { model.kindFilter = .all }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 8)
            } else {
                Text("只匹配文件名与目录路径，试试更短的关键词")
                    .font(.system(size: 11))
                    .foregroundStyle(UI.secondary)
                    .padding(.top, 6)
            }

            Button("重新扫描") { model.refreshIndex() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 14)
                .accessibilityLabel("重新扫描全部文件夹")
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 类型图标与类型名

extension RowModel {
    var symbol: String {
        if isDir { return "folder.fill" }
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg", "raw", "psd", "ico":
            return "photo"
        case "mov", "mp4", "mkv", "avi", "webm", "m4v", "flv":
            return "film"
        case "mp3", "wav", "flac", "aac", "m4a", "aiff", "ogg":
            return "waveform"
        case "pdf":
            return "doc.richtext"
        case "zip", "rar", "7z", "gz", "tar", "dmg", "iso", "bz2", "xz", "pkg":
            return "archivebox"
        case "app":
            return "app"
        case "swift", "py", "js", "ts", "jsx", "tsx", "go", "rs", "c", "cpp", "h", "hpp",
             "java", "kt", "sh", "zsh", "rb", "php", "json", "yml", "yaml", "toml", "xml",
             "html", "css", "scss", "sql", "lua", "vue", "pl", "m", "ipynb":
            return "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "log", "csv", "rtf", "doc", "docx", "pages", "epub":
            return "doc.text"
        case "xls", "xlsx", "numbers":
            return "tablecells"
        case "ppt", "pptx", "key":
            return "rectangle.on.rectangle"
        case "ttf", "otf", "woff", "woff2":
            return "character"
        default:
            return "doc"
        }
    }

    var kindName: String {
        if isDir { return "文件夹" }
        if ext.isEmpty { return "文件" }
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg", "raw", "psd", "ico":
            return "图像"
        case "mov", "mp4", "mkv", "avi", "webm", "m4v", "flv":
            return "视频"
        case "mp3", "wav", "flac", "aac", "m4a", "aiff", "ogg":
            return "音频"
        case "pdf":
            return "PDF 文档"
        case "zip", "rar", "7z", "gz", "tar", "dmg", "iso", "bz2", "xz", "pkg":
            return "压缩包"
        case "app":
            return "应用程序"
        case "swift", "py", "js", "ts", "go", "rs", "c", "cpp", "h", "java", "kt", "sh",
             "rb", "php", "json", "yml", "yaml", "toml", "xml", "html", "css", "sql":
            return "代码"
        case "md", "txt", "log", "csv", "rtf", "doc", "docx", "pages", "epub":
            return "文档"
        case "xls", "xlsx", "numbers":
            return "表格"
        case "ppt", "pptx", "key":
            return "演示文稿"
        default:
            return ext.uppercased() + " 文件"
        }
    }
}

// MARK: - 毛玻璃背景（设置面板用）

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
