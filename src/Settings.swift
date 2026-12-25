import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 页签

enum SettingsTab: String, CaseIterable, Identifiable {
    case index
    case hotkey
    case appearance

    var id: String { rawValue }
    var title: String {
        switch self {
        case .index: return L("收录")
        case .hotkey: return L("快捷键")
        case .appearance: return L("外观")
        }
    }
    var symbol: String {
        switch self {
        case .index: return "folder.badge.gearshape"
        case .hotkey: return "command"
        case .appearance: return "photo"
        }
    }
}

// MARK: - 设计常量（全部落在 4/8 栅格上）

private enum G {
    static let pad: CGFloat = 20          // 内容左右边距
    static let gapS: CGFloat = 8
    static let gapM: CGFloat = 12
    static let gapL: CGFloat = 16
    static let section: CGFloat = 20      // 分组之间
    static let radius: CGFloat = 8
    static let row: CGFloat = 28          // 单行高度（范围行、规则行统一）
    static let cardPadH: CGFloat = 12
    static let cardPadV: CGFloat = 10
    static let listMax: CGFloat = 184     // 规则列表滚动上限
    static let rootsMax: CGFloat = 120
}

private enum F {
    static let title = Font.system(size: 12, weight: .semibold)
    static let body = Font.system(size: 12)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let hint = Font.system(size: 11)
    static let badge = Font.system(size: 10, weight: .medium)
    static let num = Font.system(size: 11, design: .monospaced)
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CardSurface<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, G.cardPadH)
            .padding(.vertical, G.cardPadV)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: G.radius, style: .continuous)
                    .fill(Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: G.radius, style: .continuous)
                    .stroke(Color.primary.opacity(0.16), lineWidth: 1)
            )
    }
}

private extension View {
    /// 说明文字：11pt + 比 .secondary 更实的灰（浅色下 .secondary 仅 4.2:1，读起来发虚）
    func hintText() -> some View {
        self.font(F.hint)
            .foregroundStyle(Color.primary.opacity(0.72))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 统一的卡片底：填充 + 描边对齐同一套公式（深色下用 secondary 层，保证可见）
    func cardChrome() -> some View {
        self
            .padding(.horizontal, G.cardPadH)
            .padding(.vertical, G.cardPadV)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: G.radius, style: .continuous)
                    .fill(Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: G.radius, style: .continuous)
                    .stroke(Color.primary.opacity(0.16), lineWidth: 1)
            )
    }
}

// MARK: - 设置窗

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var hotKey = HotKeyCenter.shared

    @State private var tab: SettingsTab = SettingsWindowController.initialTab ?? .index
    @State private var newPattern: String = ""
    @State private var confirmClear = false
    @State private var confirmRemoveBackground = false
    @FocusState private var patternFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            ScrollView(.vertical) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, G.pad)
                    .padding(.vertical, G.section)
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                        }
                    )
            }
            if tab == .index {
                Divider()
                indexFooter
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffectBackground())
        .onPreferenceChange(ContentHeightKey.self) { height in
            SettingsWindowController.shared.fit(contentHeight: height, tab: tab)
        }
        .alert(L("清空全部排除规则？"), isPresented: $confirmClear) {
            Button(L("取消"), role: .cancel) {}
            Button(L("清空"), role: .destructive) { model.clearExclusions() }
        } message: {
            Text(L("只会删除这里的排除规则，不会删除磁盘上的文件；之后可以重新添加。系统默认规则不受影响。"))
        }
        .alert(L("移除背景图？"), isPresented: $confirmRemoveBackground) {
            Button(L("取消"), role: .cancel) {}
            Button(L("移除"), role: .destructive) { model.setBackground(nil) }
        } message: {
            Text(L("只是不再把这张图当背景，原图片文件不会被删除。"))
        }
        .alert(L("无法开始扫描"), isPresented: blockedAlertBinding) {
            Button(L("知道了"), role: .cancel) { model.clearRebuildBlockedReason() }
        } message: {
            Text(model.rebuildBlockedReason ?? "")
        }
    }

    private var blockedAlertBinding: Binding<Bool> {
        Binding(get: { model.rebuildBlockedReason != nil },
                set: { if !$0 { model.clearRebuildBlockedReason() } })
    }

    // MARK: 顶部分段

    private var tabBar: some View {
        Picker(L("设置页签"), selection: $tab) {
            ForEach(SettingsTab.allCases) { t in
                Text(t.title).tag(t)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 320)
        .padding(.horizontal, G.pad)
        .padding(.vertical, G.gapM)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(L("设置页签"))
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .index: indexPane
        case .hotkey: hotkeyPane
        case .appearance: appearancePane
        }
    }

    // MARK: - 通用小件

    private func sectionTitle(_ text: String, subtitle: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: G.gapS) {
            Text(text)
                .font(F.title)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(F.hint)
                    .foregroundStyle(Color.primary.opacity(0.6))
            }
            Spacer(minLength: 0)
        }
    }

    private func iconButton(_ symbol: String, label: String, help: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)          // 热区放大到 20，太小点不中
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(label)
    }

    private func kindBadge(isPath: Bool) -> some View {
        Text(isPath ? L("文件夹") : L("名称"))
            .font(F.badge)
            .foregroundStyle(Color.primary.opacity(0.8))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.secondary.opacity(0.18))
            )
            .accessibilityHidden(true)      // 信息已并入整行朗读
    }

    // MARK: - 收录页

    private var indexPane: some View {
        VStack(alignment: .leading, spacing: G.section) {
            rootsSection
            protectedSection
            excludeSection
            behaviorSection
        }
    }

    private var rootsSection: some View {
        VStack(alignment: .leading, spacing: G.gapS) {
            HStack(spacing: G.gapS) {
                sectionTitle(L("收录的文件夹"))
                Button {
                    pickFolder()
                } label: {
                    Label(L("添加…"), systemImage: "plus")
                        .font(F.hint)
                }
                .buttonStyle(.borderless)
                .help(L("选择要建立索引的文件夹，也可以直接把文件夹拖进下面的列表"))
                .accessibilityLabel(L("添加收录的文件夹"))
            }

            CardSurface {
                VStack(spacing: 0) {
                    ForEach(model.settings.roots, id: \.self) { root in
                        HStack(spacing: G.gapS) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 14)
                                .accessibilityHidden(true)
                            Text(AppModel.tildePath(root))
                                .font(F.body)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(root)
                            Spacer(minLength: G.gapS)
                            if model.settings.roots.count > 1 {
                                iconButton("minus.circle.fill", label: L("不收录 ") + "\(root)",
                                           help: L("不再收录这个文件夹（不删除文件）")) {
                                    model.removeRoot(matching: root)
                                }
                            }
                        }
                        .frame(minHeight: G.row)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button(L("拷贝路径")) { copyToPasteboard(root) }
                            Button(L("在访达中显示")) { revealInFinder(root) }
                            if model.settings.roots.count > 1 {
                                Divider()
                                Button(L("不再收录")) { model.removeRoot(matching: root) }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(L("收录文件夹 ") + "\(AppModel.tildePath(root))")
                        if root != model.settings.roots.last { Divider().padding(.leading, 22) }
                    }
                }
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                acceptDrop(providers, intoRoots: true)
            }

            if !model.rejectedRoots.isEmpty {
                Text(L("这些不是有效的文件夹路径，已忽略：") + model.rejectedRoots.joined(separator: L("、")))
                    .font(F.hint)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.unreachableRoots.isEmpty {
                unreachableNotice
            }
        }
    }

    private var unreachableNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L("有 ") + "\(model.unreachableRoots.count)" + L(" 个文件夹打不开，里面的文件没能收录"), systemImage: "exclamationmark.triangle.fill")
                .font(F.hint)
                .foregroundStyle(.orange)
            Text(model.unreachableRoots.prefix(3).map { AppModel.tildePath($0) }.joined(separator: L("、")))
                .font(F.hint)
                .foregroundStyle(Color.primary.opacity(0.72))
            HStack(spacing: G.gapS) {
                Text(L("如果是权限问题，去「系统设置 › 隐私与安全性 › 完全磁盘访问权限」里允许秒搜。"))
                    .hintText()
                Button(L("打开系统设置")) { openPrivacySettings() }
                    .controlSize(.small)
            }
        }
        .padding(G.cardPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: G.radius, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
    }

    // MARK: 系统保护位置

    private var protectedSection: some View {
        VStack(alignment: .leading, spacing: G.gapS) {
            HStack(alignment: .firstTextBaseline, spacing: G.gapS) {
                sectionTitle(L("系统保护位置"), subtitle: L("与你的排除规则分开保存，授权前不会主动弹窗"))
                Spacer(minLength: 0)
                Button {
                    model.openPrivacySettings(filesAndFolders: false)
                } label: {
                    Label(L("完全磁盘访问"), systemImage: "lock.shield")
                        .font(F.hint)
                }
                .buttonStyle(.borderless)
                .help(L("打开 系统设置 › 隐私与安全性 › 完全磁盘访问权限"))
                .accessibilityLabel(L("打开完全磁盘访问设置"))
                Button {
                    model.openPrivacySettings(filesAndFolders: true)
                } label: {
                    Label(L("文件与文件夹"), systemImage: "folder.badge.gearshape")
                        .font(F.hint)
                }
                .buttonStyle(.borderless)
                .help(L("打开 系统设置 › 隐私与安全性 › 文件与文件夹"))
                .accessibilityLabel(L("打开文件与文件夹设置"))
            }

            CardSurface {
                VStack(spacing: 0) {
                    fdaRow
                    if !model.protectedFolders.isEmpty {
                        dividerLeading(34)
                        ForEach(model.protectedFolders) { loc in
                            protectedFolderRow(loc)
                            if loc != model.protectedFolders.last { dividerLeading(34) }
                        }
                    }
                    dividerLeading(34)
                    mediaLibraryRow(
                        symbol: "photo.on.rectangle",
                        title: L("照片图库"),
                        detail: L("*.photoslibrary / *.photolibrary 整体跳过，不进入包内遍历"),
                        isOn: model.settings.mediaLibrariesOptIn) {
                            model.setMediaLibrariesOptIn($0)
                        }
                    dividerLeading(34)
                    mediaLibraryRow(
                        symbol: "music.note.list",
                        title: L("音乐资料库"),
                        detail: L("~/Music/Music、*.musiclibrary、*.itl 等库结构整体跳过"),
                        isOn: model.settings.mediaLibrariesOptIn) {
                            model.setMediaLibrariesOptIn($0)
                        }
                }
            }

            if !model.protectedDeniedPaths.isEmpty {
                deniedNotice
            }

            if model.settings.mediaLibrariesOptIn && !model.fdaGranted {
                Label(L("已开启资料库收录，但尚未取得完全磁盘访问；授权前仍会先跳过，不会反复弹出系统授权框。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(F.hint)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(L("秒搜只在本机建立文件名索引，不会读取或上传文件内容。关闭开关即持久跳过对应位置；开启后需重新扫描，系统可能要求授权一次。"))
                .hintText()
        }
    }

    private var fdaRow: some View {
        HStack(spacing: G.gapS) {
            Image(systemName: model.fdaGranted ? "checkmark.shield.fill" : "shield")
                .font(.system(size: 13))
                .foregroundStyle(model.fdaGranted ? Color.green : Color.orange)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.fdaGranted ? L("完全磁盘访问：已授权") : L("完全磁盘访问：未授权"))
                    .font(F.body)
                Text(model.fdaGranted
                     ? L("可访问桌面、文稿、下载与图库等位置；仍尊重你手动关闭的开关。")
                     : L("授权后可一次访问所有受保护位置；也可以逐文件夹授权或跳过。"))
                    .font(F.hint)
                    .foregroundStyle(Color.primary.opacity(0.66))
            }
            Spacer(minLength: G.gapS)
            if !model.fdaGranted {
                Button(L("授权后重新检测")) { model.recheckAuthorizationAndRescan() }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func protectedFolderRow(_ loc: ProtectedLocation) -> some View {
        let p = Exclusion.normalizePath(loc.path)
        let skipped = model.settings.protectedSkipped.contains(p)
        let enabled = model.isProtectedFolderOn(loc.path)
        let status: String = {
            if skipped { return L("已跳过，不再弹窗") }
            if model.fdaGranted { return L("完全磁盘访问已授权") }
            if model.settings.protectedEnabled.contains(p) { return L("下次扫描时请求访问") }
            return L("未授权，默认跳过")
        }()
        return HStack(spacing: G.gapS) {
            Image(systemName: folderSymbol(for: loc))
                .font(.system(size: 12))
                .foregroundStyle(skipped ? Color.secondary : Color.accentColor)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(L(loc.name))
                    .font(F.body)
                Text(status)
                    .font(F.hint)
                    .foregroundStyle(skipped ? Color.primary.opacity(0.55)
                                     : (model.fdaGranted ? Color.green : Color.primary.opacity(0.62)))
            }
            Spacer(minLength: G.gapS)
            Toggle(L("允许索引 ") + L(loc.name), isOn: Binding(
                get: { enabled },
                set: { model.setProtectedFolder(loc.path, enabled: $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L(loc.name) + L("，") + status)
    }

    private func mediaLibraryRow(symbol: String, title: String, detail: String,
                                 isOn: Bool, onChange: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: G.gapS) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(F.body)
                Text(detail)
                    .font(F.hint)
                    .foregroundStyle(Color.primary.opacity(0.62))
            }
            Spacer(minLength: G.gapS)
            Toggle(L("索引") + "\(title)" + L("内部"), isOn: Binding(get: { isOn }, set: onChange))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }

    private var deniedNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L("有 ") + "\(model.protectedDeniedPaths.count)" + L(" 个位置被系统拒绝，已自动跳过且不会反复请求"),
                  systemImage: "hand.raised.fill")
                .font(F.hint)
                .foregroundStyle(.orange)
            Text(model.protectedDeniedPaths.prefix(3)
                .map { AppModel.tildePath($0) }.joined(separator: L("、")))
                .font(F.hint)
                .foregroundStyle(Color.primary.opacity(0.7))
            HStack(spacing: G.gapS) {
                Button(L("授予完全磁盘访问后重新扫描")) {
                    model.openPrivacySettings(filesAndFolders: false)
                }
                .controlSize(.small)
                Button(L("立即重新检测并扫描")) { model.recheckAuthorizationAndRescan() }
                    .controlSize(.small)
            }
        }
        .padding(G.cardPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: G.radius, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
    }

    private func dividerLeading(_ leading: CGFloat) -> some View {
        Divider().padding(.leading, leading)
    }

    private func folderSymbol(for loc: ProtectedLocation) -> String {
        switch loc.name {
        case "桌面": return "macwindow"
        case "文稿": return "doc.text"
        case "下载": return "arrow.down.circle"
        case "iCloud Drive": return "icloud"
        default: return "folder"
        }
    }

    private var excludeSection: some View {
        let rules = model.settings.excludes
        return VStack(alignment: .leading, spacing: G.gapS) {
            HStack(alignment: .firstTextBaseline, spacing: G.gapS) {
                sectionTitle(L("不收录的位置"), subtitle: L("不扫描，也不会出现在结果里"))
                Spacer(minLength: 0)
                Button {
                    pickExcludeFolders()
                } label: {
                    Label(L("添加文件夹…"), systemImage: "folder.badge.plus")
                        .font(F.hint)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("添加不收录的文件夹"))
                Button {
                    confirmClear = true
                } label: {
                    Label(L("清空"), systemImage: "trash")
                        .font(F.hint)
                }
                .buttonStyle(.borderless)
                .disabled(rules.isEmpty)
                .help(L("删除全部自定义规则（会先确认）"))
                .accessibilityLabel(L("清空全部自定义规则"))
            }

            if rules.isEmpty {
                CardSurface {
                    Text(L("还没有排除规则。把缓存、依赖库、编译产物这类大文件夹加进来，收录会更快、结果更干净。"))
                        .hintText()
                }
            } else {
                let height = min(G.listMax, CGFloat(rules.count) * G.row + 12)
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(rules, id: \.self) { rule in
                            excludeRow(rule: rule)
                            if rule != rules.last { Divider().padding(.leading, 20) }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(height: height)
                .cardChrome()
                .accessibilityLabel(L("不收录的位置，共 ") + "\(rules.count)" + L(" 条"))
            }

            HStack(spacing: G.gapS) {
                TextField(L("按名称排除，如 node_modules、.git、*.raw（含 / 按路径）"), text: $newPattern)
                    .textFieldStyle(.roundedBorder)
                    .font(F.hint)
                    .focused($patternFocused)
                    .onSubmit { addPattern() }
                    .accessibilityLabel(L("新增排除规则"))
                Button(L("添加")) { addPattern() }
                    .controlSize(.small)
                    .disabled(newPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel(L("添加这条排除规则"))
            }

            if !model.rejectedRules.isEmpty {
                Text(L("这几条不是有效路径，没加进去：") + model.rejectedRules.joined(separator: L("、")) + L("。路径要以 / 开头（如 ~/Library/Caches），或者去掉 / 按名称填写。"))
                    .font(F.hint)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DisclosureGroup {
                Text(Self.systemRulesDescription)
                    .font(F.hint)
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            } label: {
                Text(L("系统默认不收录（") + "\(Exclusion.systemPathRules.count + Exclusion.systemNameRules.count)" + L(" 类，不可删除）"))
                    .font(F.hint)
                    .foregroundStyle(Color.primary.opacity(0.72))
            }
            .accessibilityLabel(L("系统默认不收录的位置，共 ") + "\(Exclusion.systemPathRules.count + Exclusion.systemNameRules.count)" + L(" 类"))
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            acceptDrop(providers, intoRoots: false)
        }
    }

    private func excludeRow(rule: String) -> some View {
        let isPath = Exclusion.isPathRule(rule)
        return HStack(spacing: G.gapS) {
            Image(systemName: isPath ? "folder.badge.minus" : "textformat")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(isPath ? AppModel.tildePath(rule) : rule)
                .font(isPath ? F.body : F.mono)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(isPath ? rule : L("名称或通配：") + "\(rule)")
            Spacer(minLength: G.gapS)
            kindBadge(isPath: isPath)
            iconButton("xmark.circle.fill", label: L("删除规则 ") + "\(rule)", help: L("删除这条规则（不删除文件）")) {
                model.removeExclusion(matching: rule)
            }
        }
        .padding(.horizontal, 2)
        .frame(minHeight: G.row)
        .contentShape(Rectangle())
        .contextMenu {
            Button(L("拷贝")) { copyToPasteboard(rule) }
            if isPath {
                Button(L("在访达中显示")) { revealInFinder(rule) }
            }
            Divider()
            Button(L("删除这条规则")) { model.removeExclusion(matching: rule) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L(isPath ? "不收录文件夹" : "不收录名称") + " " + rule)
    }

    private var behaviorSection: some View {
        VStack(alignment: .leading, spacing: G.gapM) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(L("跳过 App、framework 等程序包内部（更快，条目更少）"), isOn: Binding(
                    get: { model.settings.skipBundles },
                    set: { model.setSkipBundles($0) }))
                    .accessibilityHint(L("改动后需要重新扫描才生效；照片与音乐资料库由上方「系统保护位置」单独控制"))
                Text(L("改动后需要重新扫描才生效。"))
                    .hintText()
                    .padding(.leading, 2)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L("在结果中包含隐藏文件（以 . 开头）"), isOn: Binding(
                    get: { model.settings.showHidden },
                    set: { model.setShowHidden($0) }))
                    .accessibilityHint(L("勾选后立即生效，不需要重新扫描"))
                Text(L("默认不显示 .git、.DS_Store、.config 这类隐藏项；它们仍在收录里，勾选立刻生效、不用重新扫描。搜索以 . 开头的名字（如 .zshrc）时会自动包含。"))
                    .hintText()
                    .padding(.leading, 2)
            }
        }
        .font(F.body)
    }

    // MARK: 底部状态 + 唯一扫描 CTA

    private var indexFooter: some View {
        let busy = model.isIndexing || model.isRebuilding
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: G.gapM) {
                VStack(alignment: .leading, spacing: 3) {
                    if busy {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                            Text(L("正在扫描 · ") + "\(AppModel.grouped(model.scanned))" + L(" 项"))
                                .font(F.hint)
                                .foregroundStyle(.orange)
                        }
                    } else if model.lastRebuildCancelled {
                        Label(L("已取消扫描，仍在用上次的结果"), systemImage: "pause.circle.fill")
                            .font(F.hint)
                            .foregroundStyle(.orange)
                    } else if model.needsRebuild {
                        Label(L("改动后需要重新扫描才生效"), systemImage: "exclamationmark.triangle.fill")
                            .font(F.hint)
                            .foregroundStyle(.orange)
                    }
                    Text(statsText)
                        .font(F.num)
                        .foregroundStyle(Color.primary.opacity(0.72))
                    if let err = model.indexSaveError {
                        Text(L("索引没能保存：") + "\(err)")
                            .font(F.hint)
                            .foregroundStyle(.orange)
                    } else if model.needsRebuild && !busy {
                        Text(L("上面的数字是上次扫描的结果，扫描后按当前规则重新统计。"))
                            .hintText()
                    } else {
                        Text(L("改动会自动保存，不需要重启。"))
                            .hintText()
                    }
                }
                Spacer(minLength: G.gapS)
                if busy {
                    Button(L("取消")) { model.cancelReindex() }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .accessibilityLabel(L("取消正在进行的扫描"))
                } else {
                    scanButton
                }
            }
        }
        .padding(.horizontal, G.pad)
        .padding(.vertical, G.gapM)
    }

    @ViewBuilder
    private var scanButton: some View {
        let label = Text(model.needsRebuild ? L("立即扫描") : L("重新扫描"))
            .font(.system(size: 12, weight: model.needsRebuild ? .semibold : .regular))
        let action = { model.reindex(showProgress: true) }
        if model.needsRebuild {
            Button(action: action) { label }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .help(L("按当前范围与规则重新扫描（⌘⇧R，菜单里也有）"))
                .accessibilityLabel(L("立即重新扫描"))
        } else {
            Button(action: action) { label }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help(L("按当前范围与规则重新扫描（⌘⇧R，菜单里也有）"))
                .accessibilityLabel(L("重新扫描"))
        }
    }

    private var statsText: String {
        let n = AppModel.grouped(model.indexCount)
        let m = (model.excludedExact ? "" : L("约 ")) + AppModel.grouped(model.excludedCount)
        if model.needsRebuild {
            return L("上次收录 ") + "\(n)" + L(" 项 · 上次跳过 ") + "\(m)" + L(" 项")
        }
        return L("已收录 ") + "\(n)" + L(" 项 · 已跳过 ") + "\(m)" + L(" 项")
    }

    // MARK: - 快捷键页

    private var hotkeyPane: some View {
        VStack(alignment: .leading, spacing: G.gapM) {
            CardSurface {
                VStack(alignment: .leading, spacing: G.gapM) {
                    HStack(spacing: G.gapS) {
                        sectionTitle(L("全局快捷键"))
                        Spacer()
                        Text(L("启用"))
                            .font(F.hint)
                            .foregroundStyle(Color.primary.opacity(0.72))
                        Toggle(L("启用全局快捷键"), isOn: Binding(
                            get: { hotKey.enabled },
                            set: { on in if on { hotKey.enable() } else { hotKey.disable() } }))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .accessibilityLabel(L("启用全局快捷键"))
                        Button(L("恢复默认")) { hotKey.restoreDefault() }
                            .controlSize(.small)
                            .accessibilityLabel(L("恢复默认快捷键"))
                    }

                    HStack(alignment: .top, spacing: G.gapM) {
                        HotKeyRecorder(combo: hotKey.enabled ? hotKey.combo : nil, disabled: !hotKey.enabled) { c in
                            if let c { _ = hotKey.apply(c, enabled: true) } else { hotKey.disable() }
                        }
                        .frame(width: 140, height: 30)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: hotKey.status.isOK ? "checkmark.circle.fill"
                                                    : (hotKey.status.isProblem ? "exclamationmark.triangle.fill" : "minus.circle"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(hotKey.status.isOK ? Color.green
                                                     : (hotKey.status.isProblem ? Color.orange : Color.secondary))
                                    .accessibilityHidden(true)
                                Text(hotKey.status.text)
                                    .font(F.hint)
                                    .foregroundStyle(hotKey.status.isProblem ? Color.orange : Color.primary.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(hotKey.status.text)
                            .accessibilityAddTraits(hotKey.status.isProblem ? .isStaticText : [])
                            if let t = hotKey.lastFired {
                                Text(L("上次触发 ") + "\(t.formatted(date: .omitted, time: .standard))")
                                    .font(F.num)
                                    .foregroundStyle(Color.primary.opacity(0.6))
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    if hotKey.status.isProblem, !candidateCombos.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("换一个试试："))
                                .font(F.hint)
                                .foregroundStyle(Color.primary.opacity(0.72))
                            HStack(spacing: 6) {
                                ForEach(candidateCombos, id: \.label) { item in
                                    Button(item.label) { _ = hotKey.apply(item.combo, enabled: true) }
                                        .controlSize(.small)
                                        .accessibilityLabel(L("改用 ") + "\(item.label)")
                                }
                            }
                        }
                    }

                    Text(L("点左侧方框后直接按下组合键（须含 ⌘ / ⌥ / ⌃，或单按 F1–F12）；按 ⌫ 清空组合键等于停用，Esc 取消。"))
                        .hintText()
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// 系统快捷键表里没被占用的候选，冲突时直接给可点的替代
    private var candidateCombos: [(label: String, combo: HotKeyCombo)] {
        SystemHotKeys.candidates.filter { SystemHotKeys.conflict(with: $0.1) == nil }
    }

    // MARK: - 外观页

    private var appearancePane: some View {
        VStack(alignment: .leading, spacing: G.section) {
            VStack(alignment: .leading, spacing: G.gapS) {
                sectionTitle(L("主题"))
                Picker(L("主题"), selection: Binding(
                    get: { model.settings.appTheme },
                    set: { model.setAppTheme($0); SettingsWindowController.shared.applyTheme($0) })) {
                    Text(L("跟随系统")).tag("system")
                    Text(L("浅色")).tag("light")
                    Text(L("深色")).tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                .accessibilityLabel(L("外观主题"))
            }

            VStack(alignment: .leading, spacing: G.gapM) {
                HStack(spacing: G.gapS) {
                    Text(L("背景图"))
                        .font(F.title)
                        .accessibilityAddTraits(.isHeader)
                    Text(model.bgName ?? L("未设置"))
                        .font(F.hint)
                        .foregroundStyle(Color.primary.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.settings.backgroundPath ?? L("未设置背景图"))
                    Spacer(minLength: G.gapS)
                    Button(L("选择图片…")) { pickImage() }
                        .controlSize(.small)
                        .accessibilityLabel(L("选择背景图片"))
                    Button(L("移除")) { confirmRemoveBackground = true }
                        .controlSize(.small)
                        .disabled(model.bgName == nil)
                        .help(L("只清除背景设置，不会删除原图片"))
                        .accessibilityLabel(L("移除背景图"))
                }

                sliderRow(label: L("遮罩"),
                          value: Binding(get: { model.bgScrim },
                                         set: { model.setBackgroundScrim($0) }),
                          range: 0.55...0.95,
                          text: "\(Int(model.bgScrim * 100))%",
                          a11y: L("背景遮罩强度"))
                sliderRow(label: L("模糊"),
                          value: Binding(get: { model.bgBlur },
                                         set: { model.setBackgroundBlur($0) }),
                          range: 0...40,
                          text: model.bgBlur <= 0.5 ? "0 pt" : "\(Int(model.bgBlur)) pt",
                          a11y: L("背景模糊强度"))
                    .disabled(model.bgName == nil)

                Text(L("背景压暗越高，前景文字越清晰；为保证可读性，遮罩最低 55%。模糊单位为 pt。"))
                    .hintText()
            }
            .cardChrome()

            VStack(alignment: .leading, spacing: G.gapS) {
                sectionTitle(L("界面语言"))
                Picker(L("界面语言"), selection: Binding(
                    get: { L10n.current },
                    set: { lang in DispatchQueue.main.async { L10n.apply(lang) } })) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.nativeName).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                .accessibilityLabel(L("界面语言"))

                Text(L("切换后需要重启秒搜，界面才会整体切换到新语言。"))
                    .hintText()
            }
            Spacer(minLength: 0)
        }
    }

    /// 滑杆标签列宽：中文两字 28pt 足够，英/俄按当前语言的实际字宽取，两条滑杆仍对齐
    private var sliderLabelWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11)
        let widest = [L("遮罩"), L("模糊")]
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(28, ceil(widest) + 2)
    }

    private func sliderRow(label: String, value: Binding<Double>, range: ClosedRange<Double>,
                           text: String, a11y: String) -> some View {
        HStack(spacing: G.gapM) {
            Text(label)
                .font(F.hint)
                .foregroundStyle(Color.primary.opacity(0.72))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: sliderLabelWidth, alignment: .leading)
            Slider(value: value, in: range)
                .accessibilityLabel(a11y)
                .accessibilityValue(text)
            Text(text)
                .font(F.num)
                .foregroundStyle(Color.primary.opacity(0.72))
                .frame(width: 46, alignment: .trailing)
        }
    }

    private static var systemRulesDescription: String {
        let paths = Exclusion.systemPathRules.map { AppModel.tildePath($0) }.joined(separator: L("、"))
        let names = Exclusion.systemNameRules.joined(separator: L("、"))
        return "\(paths)" + L("；") + "\(names)" + L("。App / framework 等程序包内部由下方「跳过程序包内部」开关控制；桌面、文稿、下载、照片与音乐资料库见上方「系统保护位置」。")
    }

    // MARK: - 文件选择 / 拖放 / 系统入口

    private func addPattern() {
        let t = newPattern.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        let rejected = model.addExclusions([t])
        // 被拒绝时保留输入内容，让用户改，而不是清空了事
        if rejected.isEmpty { newPattern = "" }
    }

    private func pickExcludeFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("不收录")
        panel.message = L("选择不建立索引的文件夹（目录会连同子目录一起跳过）")
        if panel.runModal() == .OK {
            model.addExclusions(panel.urls.map { $0.path })
        }
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = L("用作背景")
        panel.message = L("选择一张图片作为窗口背景")
        if panel.runModal() == .OK, let url = panel.url {
            model.setBackground(url.path)
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("收录")
        panel.message = L("选择要建立索引的文件夹")
        if panel.runModal() == .OK {
            model.updateRoots(model.settings.roots + panel.urls.map { $0.path })
        }
    }

    /// 从访达拖文件夹进来：范围只收目录，排除位置目录/文件都收
    private func acceptDrop(_ providers: [NSItemProvider], intoRoots: Bool) -> Bool {
        let box = PathBox()
        let group = DispatchGroup()
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            var paths = box.paths
            guard !paths.isEmpty else { return }
            if intoRoots {
                paths = paths.filter { isDirectory($0) }
                guard !paths.isEmpty else { return }
                model.updateRoots(model.settings.roots + paths)
            } else {
                model.addExclusions(paths)
            }
        }
        return true
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func copyToPasteboard(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    private func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

private final class PathBox {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ url: URL) {
        lock.lock(); items.append(url.path); lock.unlock()
    }
    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return items
    }
}
