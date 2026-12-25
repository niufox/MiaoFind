import Foundation
import AppKit

struct RowModel: Identifiable {
    let id: Int32
    let name: String
    let ext: String
    let path: String
    let parent: String
    let isDir: Bool
    let size: Int64
    let mtime: Date
}

/// 最近打开的文件（本地落盘，不联网）
struct RecentFile: Codable, Identifiable, Equatable {
    var path: String
    var name: String
    var date: Date
    var id: String { path }
}

/// 结果排序方式
enum SortKey: String, CaseIterable, Identifiable {
    case relevance, name, date, size, path
    var id: String { rawValue }
    var title: String {
        switch self {
        case .relevance: return L("相关度")
        case .name: return L("名称")
        case .date: return L("修改时间")
        case .size: return L("大小")
        case .path: return L("路径")
        }
    }
    var symbol: String {
        switch self {
        case .relevance: return "sparkle"
        case .name: return "textformat.abc"
        case .date: return "clock"
        case .size: return "arrow.up.arrow.down.square"
        case .path: return "folder"
        }
    }
}

/// 跨线程取消标志
final class CancelFlag {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
}

enum KindFilter: String, CaseIterable, Identifiable {
    case all, folder, document, image, code, media, archive
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return L("全部")
        case .folder: return L("文件夹")
        case .document: return L("文档")
        case .image: return L("图片")
        case .code: return L("代码")
        case .media: return L("音视频")
        case .archive: return L("压缩包")
        }
    }
    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2.fill"
        case .folder: return "folder.fill"
        case .document: return "doc.text.fill"
        case .image: return "photo.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .media: return "play.rectangle.fill"
        case .archive: return "archivebox.fill"
        }
    }
    var exts: Set<String> {
        switch self {
        case .all: return []
        case .folder: return []
        case .document: return ["pdf","doc","docx","txt","md","rtf","pages","xls","xlsx","csv","numbers","ppt","pptx","key","epub","log"]
        case .image: return ["png","jpg","jpeg","gif","heic","webp","tiff","bmp","svg","raw","psd","ico"]
        case .code: return ["swift","py","js","ts","jsx","tsx","go","rs","c","cpp","h","hpp","java","kt","sh","zsh","rb","php","json","yml","yaml","toml","xml","html","css","scss","sql","lua","vue","pl","m"]
        case .media: return ["mp4","mov","mkv","avi","webm","m4v","flv","mp3","wav","flac","aac","m4a","aiff","ogg"]
        case .archive: return ["zip","rar","7z","gz","tar","bz2","xz","dmg","iso","pkg"]
        }
    }
}

@MainActor

final class AppModel: ObservableObject {

    struct Settings: Codable {
        var roots: [String] = [NSHomeDirectory()]
        var skipBundles: Bool = true
        var showHidden: Bool = false
        /// 排除规则：含 `/` = 路径前缀（目录及子树），否则 = 名称/通配
        var excludes: [String] = []
        var backgroundPath: String? = nil
        var backgroundScrim: Double? = nil
        var backgroundBlur: Double? = nil
        /// 外观：system / light / dark（默认跟随系统）
        var appTheme: String = "system"

        // MARK: 系统保护位置决策（独立于用户黑名单）
        /// 用户显式允许访问的标准文件夹（未取得 FDA 时，扫描到这里会触发一次系统授权弹窗）
        var protectedEnabled: [String] = []
        /// 用户选择跳过 / 被系统拒绝后持久跳过的路径；重启、FSEvents 重建、手动重扫都不再重试
        var protectedSkipped: [String] = []
        /// 是否允许索引照片/音乐资料库包内部（即使开启，未取得 FDA 时仍实际剪枝）
        var mediaLibrariesOptIn: Bool = false
        /// 首次扫描的一次性应用内说明是否已处理
        var protectedGuideSeen: Bool = false

        init() {}

        // 手写解码：任何一项缺失都退回默认值，保证老配置升级后不丢 roots
        enum CodingKeys: String, CodingKey {
            case roots, skipBundles, showHidden, excludes
            case backgroundPath, backgroundScrim, backgroundBlur, appTheme
            case protectedEnabled, protectedSkipped, mediaLibrariesOptIn, protectedGuideSeen
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            roots = (try? c.decode([String].self, forKey: .roots)) ?? [NSHomeDirectory()]
            if roots.isEmpty { roots = [NSHomeDirectory()] }
            skipBundles = (try? c.decode(Bool.self, forKey: .skipBundles)) ?? true
            showHidden = (try? c.decode(Bool.self, forKey: .showHidden)) ?? false
            excludes = (try? c.decode([String].self, forKey: .excludes)) ?? []
            backgroundPath = try? c.decodeIfPresent(String.self, forKey: .backgroundPath)
            backgroundScrim = try? c.decodeIfPresent(Double.self, forKey: .backgroundScrim)
            backgroundBlur = try? c.decodeIfPresent(Double.self, forKey: .backgroundBlur)
            appTheme = (try? c.decode(String.self, forKey: .appTheme)) ?? "system"
            if !["system", "light", "dark"].contains(appTheme) { appTheme = "system" }
            protectedEnabled = (try? c.decode([String].self, forKey: .protectedEnabled)) ?? []
            protectedSkipped = (try? c.decode([String].self, forKey: .protectedSkipped)) ?? []
            mediaLibrariesOptIn = (try? c.decode(Bool.self, forKey: .mediaLibrariesOptIn)) ?? false
            protectedGuideSeen = (try? c.decode(Bool.self, forKey: .protectedGuideSeen)) ?? false
        }
    }

    /// 使用记录：最近打开的文件 + 最近搜索词
    struct Usage: Codable {
        var recent: [RecentFile] = []
        var queries: [String] = []
    }

    // MARK: 发布状态

    @Published var query: String = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published private(set) var rows: [RowModel] = []
    @Published private(set) var elapsedMS: Double = 0
    @Published private(set) var truncated: Bool = false
    @Published var selection: Int = 0
    @Published private(set) var isIndexing: Bool = false
    @Published private(set) var scanned: Int = 0
    @Published private(set) var indexCount: Int = 0
    /// 本次建索引实际排除的条目数（被剪掉子树里的条目 + 命中的文件）
    @Published private(set) var excludedCount: Int = 0
    @Published private(set) var excludedExact: Bool = true
    /// 被排除条目数是否已算定（剪枝子树先粗算，随后后台精算并回填）
    @Published private(set) var excludedSettled: Bool = true
    /// 是否有重建在跑（含不显示进度的静默重建），调试与自检据此等待，不依赖 isIndexing
    private(set) var isRebuilding = false
    /// 完成过多少次重建，用来确认「这一次」真的跑完了
    private(set) var rebuildSeq = 0
    /// 排除规则改了但还没重建
    @Published private(set) var needsRebuild: Bool = false
    @Published private(set) var stage: String = L("启动中")
    /// 扫描时打不开的目录（权限不足 / 外接盘没插），用于给明确提示，而不是只给 0 条
    @Published private(set) var unreachableRoots: [String] = []
    /// 重建被拦下的原因（例如排除规则把收录范围整个剪掉）
    @Published private(set) var rebuildBlockedReason: String? = nil
    /// 上次重建被用户取消
    @Published private(set) var lastRebuildCancelled = false
    /// 被拒绝的排除规则输入（相对路径等），用于行内提示；成功后清空
    @Published var rejectedRules: [String] = []
    /// 被拒绝的收录文件夹输入
    @Published var rejectedRoots: [String] = []
    /// 索引落盘失败原因（磁盘满等）
    @Published private(set) var indexSaveError: String? = nil
    @Published private(set) var settings: Settings
    @Published private(set) var backgroundImage: NSImage?
    @Published var showSettings: Bool = false
    @Published var showPreview: Bool = true

    // MARK: 系统保护位置 / TCC
    /// 完全磁盘访问状态（每次启动、从系统设置返回、手动重检时无弹窗探测）
    @Published private(set) var fdaGranted: Bool = false
    /// 首次扫描前的应用内一次性引导
    @Published var protectedGuidePending: Bool = false
    /// 最近一次扫描被保护闸门剪掉的位置数（设置页 / 底栏提示用）
    @Published private(set) var protectedPrunedCount: Int = 0
    /// 最近一次扫描被系统拒绝并自动持久跳过的目录
    @Published private(set) var protectedDeniedPaths: [String] = []
    /// 引导中将要询问的标准文件夹（仅在 pending 时有意义）
    @Published private(set) var guideLocations: [ProtectedLocation] = []
    /// 调试截图用：强制展示「已跳过」示例状态（不落盘）
    @Published var protectedDemo: Bool = false
    /// 自检 / 调试环境关闭自动引导拦截（真实 App 默认开启）
    var protectedGuideEnabled = true
    /// 调试截图用：右侧预览直接展示指定文件（不依赖列表选中与索引）
    @Published var previewOverride: RowModel?
    /// 调试截图用：抑制启动后的自动重建，避免 snapshot 等待扫描
    var debugSuppressAutoScan = false
    @Published private(set) var recentFiles: [RecentFile] = []
    @Published private(set) var recentQueries: [String] = []
    @Published var sortKey: SortKey = .relevance {
        didSet { if sortKey != oldValue, !suspendAutoApply { applySearchNow(keepSelection: true) } }
    }
    @Published var sortAscending: Bool = true {
        didSet { if sortAscending != oldValue, !suspendAutoApply { applySearchNow(keepSelection: true) } }
    }

    /// 批量改排序状态时挂起自动重排，避免一次点击排两遍
    private var suspendAutoApply = false
    @Published var kindFilter: KindFilter = .all {
        didSet { if kindFilter != oldValue { applySearchNow(keepSelection: true) } }
    }

    // MARK: 内部

    private var store = IndexStore()
    private var lastQuery = ""
    var lastQueryForDebug: String { lastQuery }
    private var lastHits: [Int32] = []
    private var generation = 0
    private var flag: CancelFlag?
    private var updatesSinceSave = 0
    private let watcher = FSWatcher()
    private var searchWork: DispatchWorkItem?

    private static let settingsKey = "MiaoFindSettings"
    private static let usageKey = "MiaoFindUsage"
    private var usage = Usage()

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = s
        } else {
            settings = Settings()
        }
        backgroundImage = Self.loadImage(settings.backgroundPath)
        fdaGranted = ProtectedGuard.fdaGranted()
        loadUsage()
    }

    // MARK: 系统保护位置决策

    /// 当前收录范围内实际存在的标准 TCC 文件夹（设置分组展示用）
    var protectedFolders: [ProtectedLocation] {
        let roots = settings.roots.map { Exclusion.normalizePath($0) }
        return ProtectedGuard.existingFolders().filter { loc in
            let p = Exclusion.normalizePath(loc.path)
            return roots.contains { r in p == r || p.hasPrefix(r + "/") || r.hasPrefix(p + "/") }
        }
    }

    /// 合成当前生效的路径闸门（扫描、FSEvents、排除计数共用同一真相）
    func currentGate() -> PathGate {
        ProtectedGuard.gate(
            roots: settings.roots,
            enabledFolders: Set(settings.protectedEnabled.map(Exclusion.normalizePath)),
            skippedPaths: Set(settings.protectedSkipped.map(Exclusion.normalizePath)),
            mediaLibrariesOptIn: settings.mediaLibrariesOptIn,
            fda: fdaGranted)
    }

    func refreshFDA() {
        fdaGranted = ProtectedGuard.fdaGranted()
    }

    /// 某标准文件夹当前是否处于「允许索引」状态（设置页 Toggle）
    func isProtectedFolderOn(_ path: String) -> Bool {
        let p = Exclusion.normalizePath(path)
        if settings.protectedSkipped.contains(p) { return false }
        if fdaGranted { return true }
        return settings.protectedEnabled.contains(p)
    }

    /// 设置页开关：开启 = 移出跳过集合并标记允许（无 FDA 时下次扫描触发一次系统弹窗）；
    /// 关闭 = 写入持久跳过集合，之后不再访问。
    func setProtectedFolder(_ path: String, enabled: Bool) {
        let p = Exclusion.normalizePath(path)
        if enabled {
            settings.protectedSkipped.removeAll { Exclusion.normalizePath($0) == p }
            if !fdaGranted, !settings.protectedEnabled.contains(p) {
                settings.protectedEnabled.append(p)
            }
        } else {
            settings.protectedEnabled.removeAll { Exclusion.normalizePath($0) == p }
            if !settings.protectedSkipped.contains(p) { settings.protectedSkipped.append(p) }
        }
        persistSettings()
        needsRebuild = true
    }

    /// 照片/音乐资料库开关。无 FDA 时只记录意图，闸门仍剪枝，避免反复触发授权。
    func setMediaLibrariesOptIn(_ on: Bool) {
        settings.mediaLibrariesOptIn = on
        persistSettings()
        needsRebuild = true
    }

    /// 打开系统隐私设置（FDA / 文件与文件夹）
    func openPrivacySettings(filesAndFolders: Bool = false) {
        ProtectedGuard.openPrivacySettings(filesAndFolders: filesAndFolders)
    }

    /// 从系统设置返回后：重新探测 FDA，若已授权则按当前规则重扫
    func recheckAuthorizationAndRescan() {
        let wasFDA = fdaGranted
        refreshFDA()
        if fdaGranted && !wasFDA {
            // FDA 就绪后，之前因「无 FDA 且未显式允许」而剪枝的目录自动放行；
            // 用户手动跳过的仍保持跳过（尊重明确选择）。
            reindex(showProgress: true, force: true)
        } else {
            needsRebuild = true
        }
    }

    // MARK: 首次引导

    /// 是否需要在首次扫描前展示一次性应用内说明。纯函数，自检可直接验证。
    static func guideNeeded(fda: Bool, guideSeen: Bool,
                            folders: [ProtectedLocation]) -> Bool {
        guard !fda, !guideSeen else { return false }
        return !folders.isEmpty
    }

    /// 扫描入口调用：未处理首次引导时拦截自动扫描，返回是否已拦截。
    @discardableResult
    private func presentGuideIfNeeded() -> Bool {
        guard protectedGuideEnabled else { return false }
        guard Self.guideNeeded(fda: fdaGranted,
                               guideSeen: settings.protectedGuideSeen,
                               folders: protectedFolders) else { return false }
        guideLocations = protectedFolders
        protectedGuidePending = true
        return true
    }

    /// 引导操作：授权访问（仅此时才允许扫描触发系统 TCC 弹窗）
    func guideAllow() {
        let paths = guideLocations.map { Exclusion.normalizePath($0.path) }
        for p in paths {
            settings.protectedSkipped.removeAll { Exclusion.normalizePath($0) == p }
            if !settings.protectedEnabled.contains(p) { settings.protectedEnabled.append(p) }
        }
        settings.protectedGuideSeen = true
        persistSettings()
        protectedGuidePending = false
        reindex(showProgress: true, force: true)
    }

    /// 引导操作：全部跳过并扫描（写入持久跳过集合，不再弹窗）
    func guideSkip() {
        let paths = guideLocations.map { Exclusion.normalizePath($0.path) }
        for p in paths where !settings.protectedSkipped.contains(p) {
            settings.protectedSkipped.append(p)
        }
        settings.protectedGuideSeen = true
        persistSettings()
        protectedGuidePending = false
        reindex(showProgress: true, force: true)
    }

    /// 引导操作：先去系统设置授予完全磁盘访问；本次按安全策略跳过并扫描其余位置
    func guideOpenFDA() {
        let paths = guideLocations.map { Exclusion.normalizePath($0.path) }
        for p in paths where !settings.protectedSkipped.contains(p) {
            settings.protectedSkipped.append(p)
        }
        settings.protectedGuideSeen = true
        persistSettings()
        protectedGuidePending = false
        ProtectedGuard.openPrivacySettings(filesAndFolders: false)
        reindex(showProgress: true, force: true)
    }

    /// 调试截图：在不落盘的前提下制造「已跳过」分组状态
    func debugSeedProtectedSkipped() {
        protectedDemo = true
        let folders = protectedFolders
        for loc in folders.prefix(2) {
            let p = Exclusion.normalizePath(loc.path)
            if !settings.protectedSkipped.contains(p) { settings.protectedSkipped.append(p) }
        }
        protectedPrunedCount = folders.count + 2
        protectedDeniedPaths = Array(folders.prefix(1).map { Exclusion.normalizePath($0.path) })
    }

    /// 调试截图：强制展示首次引导卡片（即使本机目录状态不满足真实拦截条件）
    func debugShowGuide() {
        protectedGuideEnabled = true
        let real = protectedFolders
        guideLocations = real.isEmpty ? ProtectedGuard.folderDefinitions() : real
        protectedGuidePending = true
    }

    private static func loadImage(_ path: String?) -> NSImage? {
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        return NSImage(contentsOfFile: path)
    }

    // MARK: 外观

    var bgScrim: Double { settings.backgroundScrim ?? 0.62 }
    var bgBlur: Double { settings.backgroundBlur ?? 18 }
    var bgName: String? {
        guard let p = settings.backgroundPath else { return nil }
        return (p as NSString).lastPathComponent
    }

    /// 背景图拷进 App 自己的目录再记路径：从照片 App 拖来的图常被放在
    /// /private/var/folders/.../TemporaryItems 里，重启系统就没了
    static func stableBackgroundPath(_ path: String) -> String {
        guard path.contains("/TemporaryItems/") || path.hasPrefix("/var/folders/")
                || path.hasPrefix("/private/var/folders/") else { return path }
        let dir = IndexPersistence.indexURL.deletingLastPathComponent()
        let dest = dir.appendingPathComponent("background-" + (path as NSString).lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) { return dest.path }
        guard (try? FileManager.default.copyItem(atPath: path, toPath: dest.path)) != nil else { return path }
        return dest.path
    }

    func setBackground(_ path: String?) {
        let stored = path.map { Self.stableBackgroundPath($0) }
        settings.backgroundPath = stored
        persistSettings()
        backgroundImage = Self.loadImage(stored)
    }

    func setBackgroundScrim(_ v: Double) {
        settings.backgroundScrim = v
        persistSettingsSoon()
    }

    func setBackgroundBlur(_ v: Double) {
        settings.backgroundBlur = v
        persistSettingsSoon()
    }

    /// 拖动滑杆这类连续变更：界面立刻生效，落盘合并到 0.35s 后写一次，避免每个 tick 都 encode + 写偏好
    private var settingsFlushItem: DispatchWorkItem?

    private func persistSettingsSoon() {
        guard persistSettingsEnabled else { return }
        settingsFlushItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.settingsFlushItem = nil
            self?.persistSettings()
        }
        settingsFlushItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    /// 关窗 / 退出前把合并中的写入立刻落盘
    func flushSettings() {
        settingsFlushItem?.cancel()
        settingsFlushItem = nil
        persistSettings()
    }

    func setAppTheme(_ theme: String) {
        guard theme != settings.appTheme else { return }
        settings.appTheme = theme
        persistSettings()
        applySavedTheme()
    }

    /// 把保存的主题作用到 App 外观（MF_DARK / MF_LIGHT 环境变量优先，供截图与调试）
    func applySavedTheme() {
        let env = ProcessInfo.processInfo.environment
        guard env["MF_DARK"] == nil, env["MF_LIGHT"] == nil else { return }
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            SettingsWindowController.shared.applyTheme(settings.appTheme)
        }
    }

    // MARK: 启动

    func bootstrap() {
        applySavedTheme()
        if let loaded = IndexPersistence.load(from: IndexPersistence.indexURL) {
            store = loaded
            indexCount = loaded.count
            excludedCount = UserDefaults.standard.integer(forKey: Self.excludedCountKey)
            if UserDefaults.standard.object(forKey: Self.excludedExactKey) != nil {
                excludedExact = UserDefaults.standard.bool(forKey: Self.excludedExactKey)
            }
            // 升级纠偏：没有「用户亲手设置」标记时，隐藏开关强制回默认 false
            if !UserDefaults.standard.bool(forKey: Self.showHiddenUserSetKey), settings.showHidden {
                settings.showHidden = false
                persistSettings()
            }
            stage = L("就绪")
            if let bg = settings.backgroundPath, Self.stableBackgroundPath(bg) != bg {
                settings.backgroundPath = Self.stableBackgroundPath(bg)
                persistSettings()
            }
            applySearchNow()
            startWatching()
            // 排除规则变过（含升级带来的默认规则变化）→ 后台静默重建，别让用户看到旧数据
            if rulesChangedSinceIndex {
                needsRebuild = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.reindex(showProgress: false)
                }
                return
            }
            // 索引超过 12 小时才在后台静默校准，避免每次启动都全盘重扫
            if Self.indexIsStale() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.reindex(showProgress: false)
                }
            }
        } else {
            reindex(showProgress: true)
        }
    }

    private static func indexIsStale() -> Bool {
        let url = IndexPersistence.indexURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return true }
        return Date().timeIntervalSince(date) > 12 * 3600
    }

    // MARK: 排除规则

    private static let rulesSigKey = "MiaoFindRulesSig"

    var rulesSignature: String {
        // 收录范围也纳入签名：改了范围没重建就退出，下次启动才会自动补扫，不会一直用旧范围的结果
        let protectedSig = [
            "fda:\(fdaGranted ? 1 : 0)",
            "lib:\(settings.mediaLibrariesOptIn ? 1 : 0)",
            "en:" + settings.protectedEnabled.map { Exclusion.normalizePath($0) }.sorted().joined(separator: ","),
            "skip:" + settings.protectedSkipped.map { Exclusion.normalizePath($0) }.sorted().joined(separator: ","),
        ].joined(separator: ";")
        return (settings.roots.map { Exclusion.normalizePath($0) }
            + settings.excludes
            + [settings.skipBundles ? "bundle:on" : "bundle:off", protectedSig])
            .sorted().joined(separator: " | ")
    }

    private func markRulesApplied() {
        // 只记「规则签名」；排除条目数只在算定时写，避免把估值当成精确值存下来
        UserDefaults.standard.set(rulesSignature, forKey: Self.rulesSigKey)
        // 调试路径会 exit(0)，同步一次保证签名能落盘
        UserDefaults.standard.synchronize()
    }

    private static let excludedCountKey = "MiaoFindExcludedCount"
    private static let excludedExactKey = "MiaoFindExcludedExact"

    /// 索引是按旧规则建的
    private var rulesChangedSinceIndex: Bool {
        (UserDefaults.standard.string(forKey: Self.rulesSigKey) ?? "<none>") != rulesSignature
    }

    func setExclusions(_ list: [String]) {
        // 列表没变就别把界面打成「需要重建」，否则每次打开设置都弹一条没意义的提醒
        guard list != settings.excludes else { return }
        settings.excludes = list
        persistSettings()
        needsRebuild = true
    }

    /// 返回被拒绝的原始输入（相对路径等）；界面据此给行内提示，不再静默丢弃
    @discardableResult
    func addExclusions(_ raws: [String]) -> [String] {
        var list = settings.excludes
        var rejected: [String] = []
        func key(_ s: String) -> String {
            Exclusion.isPathRule(s) ? Exclusion.normalizePath(s) : Exclusion.normalizeName(s)
        }
        for raw in raws {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            if Exclusion.isPathRule(t), !Exclusion.normalizePath(t).hasPrefix("/") {
                rejected.append(t)
                continue
            }
            let k = key(t)
            if !list.contains(where: { key($0) == k }) { list.append(k) }
        }
        if list != settings.excludes { setExclusions(list) }
        rejectedRules = rejected
        return rejected
    }

    /// 按规则值删除：列表用稳定 id，删哪行就是哪行，不受下标前移影响
    func removeExclusion(matching rule: String) {
        func key(_ s: String) -> String {
            Exclusion.isPathRule(s) ? Exclusion.normalizePath(s) : Exclusion.normalizeName(s)
        }
        var list = settings.excludes
        guard let i = list.firstIndex(where: { key($0) == key(rule) }) else { return }
        list.remove(at: i)
        setExclusions(list)
    }

    func removeExclusion(at index: Int) {
        guard index >= 0, index < settings.excludes.count else { return }
        var list = settings.excludes
        list.remove(at: index)
        setExclusions(list)
    }

    func clearExclusions() {
        setExclusions([])
    }

    /// 调试运行（--no-persist）时连偏好一起不落盘
    var persistSettingsEnabled = true

    private func persistSettings() {
        guard persistSettingsEnabled else { return }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    // MARK: 索引

    /// 排除规则是否会把某个收录根整个剪掉（含「规则是根的父目录」与「根名命中名称规则」）
    /// 命中时扫描会得到 0 条、旧索引看起来凭空消失，所以在开扫之前就拦下来并说明原因
    static func rootConflictReason(roots: [String], excludes: [String],
                                    gate: PathGate = .empty) -> String? {
        func globMatch(_ pattern: String, _ name: String) -> Bool {
            let n = Array(name.utf8)
            if n.isEmpty { return pattern.isEmpty }
            return n.withUnsafeBufferPointer { buf in
                Exclusion.glob(pattern, buf.baseAddress!, n.count)
            }
        }
        let systemRules = Exclusion.systemPathRules + Exclusion.systemNameRules
        for root in roots {
            let rootName = (root as NSString).lastPathComponent.lowercased()

            // 系统保护闸门（未授权默认剪枝 / 用户跳过 / 图库包）：给出可操作的明确原因
            for p in gate.prefixes {
                if p == root || root.hasPrefix(p + "/") {
                    return L("系统保护位置「") + "\(AppModel.tildePath(p))" + L("」当前被跳过，不会收录；可在设置「系统保护位置」中授权后重新扫描。")
                }
            }
            for pat in gate.namePatterns where globMatch(pat, rootName) {
                return L("系统保护的资料库类型「") + "\(pat)" + L("」默认不索引内部；如需收录，请在设置「系统保护位置」中开启并授予完全磁盘访问。")
            }

            for (index, rule) in (excludes + systemRules).enumerated() {
                let t = rule.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { continue }
                let isSystem = index >= excludes.count
                if Exclusion.isPathRule(t) {
                    let p = Exclusion.normalizePath(t)
                    if p == root || root.hasPrefix(p + "/") {
                        return isSystem
                            ? L("系统默认规则「") + "\(t)" + L("」覆盖了收录文件夹「") + "\(root)" + L("」，这个文件夹不会被收录")
                            : L("排除规则「") + "\(t)" + L("」把收录文件夹「") + "\(root)" + L("」整个排除了")
                    }
                } else if globMatch(Exclusion.normalizeName(t), rootName) {
                    return isSystem
                        ? L("系统默认规则「") + "\(t)" + L("」命中了收录文件夹「") + "\(root)" + L("」的名字，这个文件夹不会被收录")
                        : L("排除规则「") + "\(t)" + L("」命中了收录文件夹「") + "\(root)" + L("」的名字")
                }
            }
        }
        return nil
    }

    /// force 排队决策（纯函数，自检可直接验证）：忙态只排队、已排队就去重、空闲才起新一轮
    nonisolated static func forceReindexDecision(isRebuilding: Bool, force: Bool, queued: Bool)
        -> (startNow: Bool, queue: Bool) {
        if isRebuilding { return (false, force && !queued) }
        return (true, false)
    }

    /// 上一代重建的结果不得交接给已被顶掉的新一代
    nonisolated static func shouldHandOffRebuild(generation: Int, captured: Int) -> Bool {
        generation == captured
    }

    /// force 请求在重建期间排队，等上一轮真正交接 / 取消后再起一轮；不并发写索引。
    private var pendingForceReindex: (showProgress: Bool, generationAtRequest: Int)? = nil
    /// 仅供自检 / 调试确认「force 请求已排队」的探针
    var debugForceQueued: Bool { pendingForceReindex != nil }

    /// 在跑重建结束后消费排队的 force 请求（取消分支也要调用）
    private func drainForceReindex() {
        guard let p = pendingForceReindex else { return }
        pendingForceReindex = nil
        guard !isRebuilding, p.generationAtRequest != generation else { return }
        reindex(showProgress: p.showProgress, force: true)
    }

    func reindex(showProgress: Bool = true, force: Bool = false) {
        // 忙态互斥：菜单、空结果页、设置页、force 请求共用这一个入口，
        // 绝不允许两路全盘扫描并行写索引。force 也不能顶掉在跑的重建：
        // 记录请求并排队，上一轮结束（含取消）后再串行执行。
        let decision = Self.forceReindexDecision(isRebuilding: isRebuilding, force: force,
                                                 queued: pendingForceReindex != nil)
        if !decision.startNow {
            // 记录请求并排队，上一轮结束（含取消）后再串行执行；多次 force 去重为一条
            if decision.queue { pendingForceReindex = (showProgress, generation) }
            return
        }
        pendingForceReindex = nil

        // 调试截图模式：不做启动自动重建（仅 --preview-file 时设置）
        if debugSuppressAutoScan { return }

        // 首次遇到受保护位置：先在应用内说明，用户选择前不扫描、不触发系统弹窗
        if presentGuideIfNeeded() {
            needsRebuild = true
            return
        }

        // 本轮扫描的保护闸门（主线程合成，后台只使用不可变副本）
        let gate = currentGate()

        // 规则把收录范围整个剪掉时扫描会得到 0 条，旧索引看起来凭空消失；先拦下并说明原因
        if let conflict = Self.rootConflictReason(roots: settings.roots,
                                                  excludes: settings.excludes,
                                                  gate: gate) {
            rebuildBlockedReason = conflict
            needsRebuild = true
            return
        }
        rebuildBlockedReason = nil
        lastRebuildCancelled = false

        let keepPath = selectedRow?.path
        generation &+= 1
        let gen = generation
        flag?.cancel()
        let myFlag = CancelFlag()
        flag = myFlag

        let roots = settings.roots
        let skipBundles = settings.skipBundles
        let excludes = settings.excludes
        isRebuilding = true
        if showProgress {
            isIndexing = true
            scanned = 0
            stage = L("建立索引")
        }

        // 进度节流：147 万条 × 每 5000 条一次 ≈ 294 次主线程唤醒，限量到 4 次/秒，避免重建时 UI 抖动
        var lastPublishAt = 0.0
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Indexer.walk(roots: roots, skipBundles: skipBundles, excludes: excludes,
                                      gate: gate,
                                      progress: { n in
                let now = Date().timeIntervalSinceReferenceDate
                if now - lastPublishAt < 0.25 { return }
                lastPublishAt = now
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.scanned = n
                }
            }, isCancelled: {
                myFlag.isCancelled
            })
            let newStore = result.store
            // 别让「数排除条目」挡住结果交接：先给只算命中文件的快速值，精确值随后回填。
            // （曾有用户机器在 Containers/Caches 上 fts 卡住，导致扫描早已结束、界面一直停在「扫描中」）
            let excluded = result.stats.skippedFiles
            let exact = result.stats.prunedDirs.isEmpty

            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                if myFlag.isCancelled {
                    // 取消：保留旧索引，明确告诉用户「这次没生效」，不要留下半份结果
                    self.lastRebuildCancelled = true
                    self.isRebuilding = false
                    self.isIndexing = false
                    self.stage = L("就绪")
                    self.needsRebuild = true
                    self.rebuildSeq &+= 1
                    self.unreachableRoots = []
                    self.drainForceReindex()
                    return
                }
                let firstBuild = self.store.count == 0
                self.unreachableRoots = result.stats.unreachableDirs

                // 被系统拒绝（TCC EPERM/EACCES）的个人目录：写入持久跳过集合，
                // 之后启动、FSEvents 重建、手动重扫都在 fts 之前剪枝，不再重试或连环弹窗。
                let denied = result.stats.permissionDeniedDirs
                if !denied.isEmpty {
                    var changed = false
                    for raw in denied where ProtectedGuard.isPersonalDataPath(raw) {
                        let p = Exclusion.normalizePath(raw)
                        if !self.settings.protectedSkipped.contains(p) {
                            self.settings.protectedSkipped.append(p)
                            changed = true
                        }
                        self.settings.protectedEnabled.removeAll { Exclusion.normalizePath($0) == p }
                    }
                    if changed { self.persistSettings() }
                    self.protectedDeniedPaths = denied.map { Exclusion.normalizePath($0) }
                } else {
                    self.protectedDeniedPaths = []
                }

                // 被保护闸门剪掉的位置单独计数；这些目录不做二次 fts 计数（可能再次触发授权）
                self.protectedPrunedCount = result.stats.prunedDirs
                    .filter { gate.blocksEventPath($0) }.count

                self.store = newStore
                self.indexCount = newStore.count
                self.excludedCount = excluded
                self.excludedExact = exact
                self.excludedSettled = exact || result.stats.prunedDirs.isEmpty
                self.needsRebuild = false
                self.markRulesApplied()
                if exact, self.persistIndexEnabled {
                    UserDefaults.standard.set(self.excludedCount, forKey: Self.excludedCountKey)
                    UserDefaults.standard.set(true, forKey: Self.excludedExactKey)
                }
                self.lastSilentReindex = Date()
                self.isRebuilding = false
                self.rebuildSeq &+= 1
                self.isIndexing = false
                self.stage = L("就绪")
                self.lastHits = []
                self.lastQuery = ""
                self.lastSearchHidden = nil
                self.lastSearchTruncated = false
                self.applySearchNow()
                if let keepPath, let idx = self.rows.firstIndex(where: { $0.path == keepPath }) {
                    self.selection = idx
                }
                self.startWatching()
                self.indexDirty = true
                self.saveIndex()
                self.updatesSinceSave = 0
                // 重建期间排队的 force 请求在这里（状态已交接完）串行放行
                self.drainForceReindex()

                // 剪枝子树条目数先给个快速估值，再在后台精算回填（用户看到「约 N 条」→「N 条」）
                if !self.excludedSettled {
                    // 保护位置（桌面/图库等）不参与二次计数：打开它们做 fts 可能再次触发 TCC 弹窗
                    let dirs = result.stats.prunedDirs.filter { !gate.blocksEventPath($0) }
                    let extraFiles = result.stats.skippedFiles
                    guard !dirs.isEmpty || extraFiles > 0 else {
                        self.excludedCount = 0
                        self.excludedExact = true
                        self.excludedSettled = true
                        return
                    }
                    DispatchQueue.global(qos: .utility).async {
                        let precise = Exclusion.countEntries(in: dirs, deadline: 30, gate: gate)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == gen else { return }
                            self.excludedCount = precise.count + extraFiles
                            self.excludedExact = precise.exact
                            self.excludedSettled = precise.exact
                            // 调试/自检的临时范围不得污染用户偏好里的排除统计
                            if self.persistIndexEnabled {
                                UserDefaults.standard.set(self.excludedCount, forKey: Self.excludedCountKey)
                                UserDefaults.standard.set(self.excludedExact, forKey: Self.excludedExactKey)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 调试用：临时指定索引范围时禁止落盘，避免覆盖用户真实索引
    var persistIndexEnabled = true

    /// 索引有未落盘的改动（退出时据此决定要不要同步写 141MB）
    private var indexDirty = false
    /// 当前索引快照代数：保存队列按代数丢弃旧代写盘，避免旧索引回退
    private var saveGeneration: UInt64 = IndexSaveQueue.currentGeneration

    private func saveIndex() {
        guard persistIndexEnabled else { return }
        guard store.count > 0 else { return }
        let snapshot = store
        let gen = IndexSaveQueue.advance()      // 换代：排队中的旧代保存全部作废
        saveGeneration = gen
        indexDirty = true
        IndexSaveQueue.enqueue(store: snapshot, url: IndexPersistence.indexURL, gen: gen) { [weak self] failure in
            guard let self else { return }
            guard IndexSaveQueue.isCurrent(gen), self.saveGeneration == gen else { return }
            // 只有「当前代」的保存结果能改脏标记 / 报错，旧代保存不影响界面
            if let failure {
                self.indexSaveError = failure
            } else {
                self.indexDirty = false
                self.indexSaveError = nil
            }
        }
    }

    /// force=false 时只有「确实没落盘」才写，避免每次退出都同步写整份索引。
    /// 与后台保存共用串行队列 + 唯一 tmp + 代数检查。
    func saveIndexNow(force: Bool = false) {
        // 临时索引范围（--roots 调试）不得覆盖用户真实索引
        guard persistIndexEnabled, store.count > 0 else { return }
        guard force || indexDirty else { return }
        let snapshot = store
        let gen = saveGeneration
        guard IndexSaveQueue.isCurrent(gen) else {
            // 内存里已有更新一代的索引，退出保存不能拿旧代覆盖
            indexDirty = true
            return
        }
        if let failure = IndexSaveQueue.performSync(store: snapshot, url: IndexPersistence.indexURL, gen: gen) {
            indexSaveError = failure
        } else {
            indexDirty = false
            indexSaveError = nil
        }
    }

    /// 关掉根冲突提示（设置页弹窗「知道了」）
    func clearRebuildBlockedReason() {
        rebuildBlockedReason = nil
    }

    /// 用户取消正在跑的重建（设置页底栏「取消」按钮 / Esc 之后的状态复位）
    func cancelReindex() {
        guard isRebuilding || isIndexing else { return }
        flag?.cancel()
    }

    // MARK: 实时更新

    private func startWatching() {
        watcher.onChange = { [weak self] dirs in
            DispatchQueue.main.async { self?.applyChanges(dirs) }
        }
        // 每次（重新）启动监听都捕获最新保护闸门；闸门是值类型，后台回调无需访问可变状态
        let gate = currentGate()
        watcher.pathBlocked = { p in gate.blocksEventPath(p) }
        watcher.start(roots: settings.roots)
    }

    private var lastSilentReindex = Date.distantPast
    private var pendingReindex: DispatchWorkItem?

    /// 文件系统有变化时：不猜增量，做一次静默全量重建（不重不漏），并做节流
    private func applyChanges(_ dirs: [String]) {
        // 静默重建时 isIndexing 为 false，但 isRebuilding 为 true；此时再排一次全量扫描会两路抢 CPU
        guard !dirs.isEmpty, !isIndexing, !isRebuilding else { return }
        let validRoots = settings.roots
        let gate = currentGate()
        let rules = Exclusion(userRules: settings.excludes, gate: gate)
        // 自己写 index.dat 也会产生 FSEvent，不排掉会「写索引 → 触发重建 → 又写索引」自激
        let ownDir = IndexPersistence.indexURL.deletingLastPathComponent().path
        let interesting = dirs.contains { d in
            guard d != ownDir, !d.hasPrefix(ownDir + "/") else { return false }
            guard validRoots.contains(where: { d == $0 || d.hasPrefix($0 + "/") }) else { return false }
            // 系统保护位置 / 图库包的事件不触发静默重建（拒绝后不再重试）
            if gate.blocksEventPath(d) { return false }
            return !rules.matchesPathString(d)
        }
        guard interesting else { return }

        pendingReindex?.cancel()
        let since = Date().timeIntervalSince(lastSilentReindex)
        let wait = max(6.0, 90.0 - since)
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isIndexing, !self.isRebuilding else { return }
            self.lastSilentReindex = Date()
            self.reindex(showProgress: false)
        }
        pendingReindex = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    /// 手动刷新：立刻重建，底部显示进度
    func refreshIndex() {
        pendingReindex?.cancel()
        lastSilentReindex = Date()
        reindex(showProgress: true)
    }

    // MARK: 搜索

    private func scheduleSearch() {
        searchWork?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.applySearchNow() }
        searchWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015, execute: item)
    }

    /// 排序时需要的候选池上限：只对"相关度前 500 条"排序会让列表看起来「没按名称排」
    static let sortedPoolCap = 8000

    /// 调试开关（--legacy-sort）：复现旧行为，即无论怎么排序都只取相关度前 N 条再排
    var legacySortPools = false

    /// 查询里有点开头的词（如 .zshrc、config .env）就算「明确要找隐藏项」，
    /// 此时即使设置里没勾「包含隐藏文件」也放行隐藏项，否则「我就是要找 .zshrc」会完全无解
    nonisolated static func queryWantsHidden(_ q: String) -> Bool {
        IndexFold.queryWantsHidden(q)
    }

    /// 本次搜索是否因为查询本身带点而自动放行了隐藏项（底栏提示用）
    private(set) var hiddenAutoIncluded = false

    /// 上一次搜索实际用的隐藏策略，变了就不能复用增量候选
    private var lastSearchHidden: Bool? = nil
    /// 上一次候选池是否完整：被 20000 上限截断过就必须全量重算，不能继续收窄
    private var lastSearchTruncated = false

    /// 最近一次实际参与排序的候选数量（自检用于证明排序覆盖了 500 条以外）
    private(set) var poolCount = 0

    func applySearchNow(keepSelection: Bool = false) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { sortMS = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0 }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            rows = []
            elapsedMS = 0
            truncated = false
            poolCount = 0
            lastHits = []
            lastQuery = ""
            lastSearchHidden = nil
            lastSearchTruncated = false
            hiddenAutoIncluded = false
            if !keepSelection { selection = 0 }
            return
        }

        let displayCap = kindFilter == .all ? 500 : 3000
        let sorting = sortKey != .relevance
        let poolCap = (sorting && !legacySortPools) ? max(displayCap, Self.sortedPoolCap) : displayCap

        let autoHidden = Self.queryWantsHidden(q)
        let effectiveHidden = settings.showHidden || autoHidden
        // 隐藏策略变了、或上一轮候选池被截断，都不能复用增量候选（截断后继续打字会漏结果）
        let reusePrev = (lastSearchHidden == effectiveHidden) && !lastSearchTruncated
        let context = SearchContext(results: reusePrev ? lastHits : nil,
                                    query: reusePrev ? lastQuery : nil,
                                    truncated: lastSearchTruncated,
                                    hidden: lastSearchHidden)
        lastSearchHidden = effectiveHidden
        hiddenAutoIncluded = autoHidden && !settings.showHidden
        let outcome = store.search(query: q, showHidden: effectiveHidden,
                                   context: context, limit: poolCap)
        lastHits = outcome.hits
        lastQuery = IndexFold.normalizeQuery(q)
        lastSearchTruncated = outcome.truncated
        elapsedMS = outcome.elapsedMS

        var hits = outcome.hits
        if kindFilter != .all {
            let f = kindFilter
            hits = hits.filter { i in
                let ii = Int(i)
                guard ii < store.count, !store.isTomb(at: ii) else { return false }
                let isDir = store.isDir(at: ii)
                if f == .folder { return isDir }
                guard !isDir else { return false }
                return f.exts.contains((store.name(at: ii) as NSString).pathExtension.lowercased())
            }
        }
        poolCount = hits.count

        if sorting, hits.count > 1 {
            hits = Self.sortedHits(hits, store: store, key: sortKey, ascending: sortAscending)
        }

        truncated = outcome.truncated || hits.count > displayCap
        let shown = hits.count > displayCap ? Array(hits.prefix(displayCap)) : hits
        let built = makeRows(shown)
        let keepPath = keepSelection ? selectedRow?.path : nil
        rows = built
        if let keepPath, let idx = rows.firstIndex(where: { $0.path == keepPath }) {
            selection = idx
        } else if !keepSelection {
            selection = 0
        }
        if selection >= rows.count { selection = max(0, rows.count - 1) }
    }

    // MARK: 排序

    /// 名称列的比较规则（唯一真相，自检也用它）：系统标准比较，同名再按路径
    nonisolated static func nameResult(_ a: String, _ b: String) -> ComparisonResult {
        a.localizedStandardCompare(b)
    }

    /// 对候选集排序，返回排好的索引数组。同名用路径兜底，保证顺序稳定可复现。
    static func sortedHits(_ hits: [Int32], store: IndexStore, key: SortKey, ascending: Bool) -> [Int32] {
        switch key {
        case .name, .path:
            let byPath = (key == .path)
            var keys = [String]()
            keys.reserveCapacity(hits.count)
            for h in hits {
                keys.append(byPath ? store.path(at: Int(h)) : store.name(at: Int(h)))
            }
            var order = Array(0..<hits.count)
            order.sort { x, y in
                let c = nameResult(keys[x], keys[y])
                if c != .orderedSame {
                    return ascending ? c == .orderedAscending : c == .orderedDescending
                }
                if !byPath {
                    let p = nameResult(store.path(at: Int(hits[x])), store.path(at: Int(hits[y])))
                    if p != .orderedSame { return p == .orderedAscending }
                }
                return hits[x] < hits[y]
            }
            return order.map { hits[$0] }

        case .size, .date:
            let bySize = (key == .size)
            var order = hits
            order.sort { x, y in
                let a = bySize ? store.sizes[Int(x)] : Int64(store.mtimes[Int(x)])
                let b = bySize ? store.sizes[Int(y)] : Int64(store.mtimes[Int(y)])
                if a != b { return ascending ? a < b : a > b }
                let p = nameResult(store.path(at: Int(x)), store.path(at: Int(y)))
                if p != .orderedSame { return p == .orderedAscending }
                return x < y
            }
            return order

        case .relevance:
            return hits
        }
    }

    /// 一次性设定排序键与方向，只重排一次（设置面板 / 调试参数用）
    func setSort(_ key: SortKey, ascending: Bool) {
        suspendAutoApply = true
        sortKey = key
        sortAscending = ascending
        suspendAutoApply = false
        applySearchNow()
    }

    /// 最近一次 applySearchNow 的总耗时（含排序），毫秒
    private(set) var sortMS: Double = 0

    /// 回到相关度排序
    func sortByRelevance() {
        suspendAutoApply = true
        sortKey = .relevance
        sortAscending = true
        suspendAutoApply = false
        applySearchNow(keepSelection: true)
    }

    private func makeRows(_ hits: [Int32]) -> [RowModel] {
        var out: [RowModel] = []
        out.reserveCapacity(hits.count)
        for h in hits {
            let i = Int(h)
            guard i < store.count, !store.isTomb(at: i) else { continue }
            let path = store.path(at: i)
            let name = (path as NSString).lastPathComponent
            let parent = (path as NSString).deletingLastPathComponent
            out.append(RowModel(id: h, name: name, ext: (name as NSString).pathExtension.lowercased(), path: path,
                                parent: Self.tildePath(parent),
                                isDir: store.isDir(at: i),
                                size: store.sizes[i],
                                mtime: Date(timeIntervalSince1970: TimeInterval(store.mtimes[i]))))
        }
        return out
    }

    // MARK: 操作

    func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selection = min(max(0, selection + delta), rows.count - 1)
    }

    func jumpSelection(toTop: Bool) {
        guard !rows.isEmpty else { return }
        selection = toTop ? 0 : rows.count - 1
    }

    func select(_ index: Int) {
        guard index >= 0, index < rows.count else { return }
        selection = index
    }

    /// Esc：先清空关键词，再按一次收起窗口
    func escape() {
        if !query.isEmpty {
            query = ""
        } else {
            hideWindow()
        }
    }

    func hideWindow() {
        NSApp.keyWindow?.orderOut(nil)
    }

    func sortBy(_ key: SortKey) {
        suspendAutoApply = true
        defer {
            suspendAutoApply = false
            applySearchNow(keepSelection: true)
        }
        if sortKey == key {
            sortAscending.toggle()
        } else {
            sortKey = key
            sortAscending = (key != .date && key != .size)
        }
    }

    func count(for filter: KindFilter) -> Int {
        filter == kindFilter ? rows.count : 0
    }

    // MARK: 最近打开

    private func loadUsage() {
        guard let data = UserDefaults.standard.data(forKey: Self.usageKey),
              let u = try? JSONDecoder().decode(Usage.self, from: data) else { return }
        usage = u
        usage.recent = usage.recent.filter { FileManager.default.fileExists(atPath: $0.path) }
        recentFiles = usage.recent
        recentQueries = usage.queries
    }

    private func persistUsage() {
        if let data = try? JSONEncoder().encode(usage) {
            UserDefaults.standard.set(data, forKey: Self.usageKey)
        }
        recentFiles = usage.recent
        recentQueries = usage.queries
    }

    private func noteOpen(_ row: RowModel) {
        usage.recent.removeAll { $0.path == row.path }
        usage.recent.insert(RecentFile(path: row.path, name: row.name, date: Date()), at: 0)
        if usage.recent.count > 12 { usage.recent = Array(usage.recent.prefix(12)) }

        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            usage.queries.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
            usage.queries.insert(q, at: 0)
            if usage.queries.count > 8 { usage.queries = Array(usage.queries.prefix(8)) }
        }
        persistUsage()
    }

    func openRecent(_ item: RecentFile) {
        guard FileManager.default.fileExists(atPath: item.path) else {
            usage.recent.removeAll { $0.path == item.path }
            persistUsage()
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: item.path))
        usage.recent.removeAll { $0.path == item.path }
        usage.recent.insert(RecentFile(path: item.path, name: item.name, date: Date()), at: 0)
        persistUsage()
    }

    var selectedRow: RowModel? {
        guard selection >= 0, selection < rows.count else { return nil }
        return rows[selection]
    }

    func activate(_ row: RowModel) {
        noteOpen(row)
        NSWorkspace.shared.open(URL(fileURLWithPath: row.path))
    }

    func reveal(_ row: RowModel) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.path)])
    }

    func copyPath(_ row: RowModel) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(row.path, forType: .string)
    }

    func copyFile(_ row: RowModel) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: row.path) as NSURL])
    }

    func activateSelected() {
        if let r = selectedRow { activate(r) }
    }

    func revealSelected() {
        if let r = selectedRow { reveal(r) }
    }

    func quickLookSelected() {
        guard let r = selectedRow else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        p.arguments = ["-p", r.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    func copySelectedPath() {
        if let r = selectedRow { copyPath(r) }
    }

    func copySelectedFile() {
        if let r = selectedRow { copyFile(r) }
    }

    // MARK: 设置

    /// 调试用：临时替换索引范围（不写入偏好、不覆盖真实索引）
    func useTemporaryRoots(_ roots: [String]) {
        persistIndexEnabled = false
        persistSettingsEnabled = false
        settings.roots = roots
    }

    /// 返回被丢弃的输入（非绝对路径）；全部无效时保持原范围不变，绝不静默回退到家目录
    @discardableResult
    func updateRoots(_ roots: [String]) -> [String] {
        // 规范化并去重：~/x 与 /Users/.../x、带不带尾斜杠都算同一条
        var seen = Set<String>()
        var normalized: [String] = []
        var rejected: [String] = []
        for raw in roots {
            let path = Exclusion.normalizePath(raw)
            guard path.hasPrefix("/") else { rejected.append(raw); continue }
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            normalized.append(path)
        }
        rejectedRoots = rejected
        guard !normalized.isEmpty else { return rejected }
        guard normalized != settings.roots else { return rejected }
        settings.roots = normalized
        persistSettings()
        needsRebuild = true
        return rejected
    }

    func removeRoot(matching root: String) {
        let key = Exclusion.normalizePath(root)
        var list = settings.roots
        guard let i = list.firstIndex(where: { Exclusion.normalizePath($0) == key }) else { return }
        // 至少保留一个收录文件夹，否则没有任何可扫描的范围
        guard list.count > 1 else { return }
        list.remove(at: i)
        updateRoots(list)
    }

    func setSkipBundles(_ v: Bool) {
        guard v != settings.skipBundles else { return }
        settings.skipBundles = v
        persistSettings()
        // 结构类改动统一走「标记 + 唯一按钮」，不在这里偷偷起一次全盘扫描（用户看不到、也没法取消）
        needsRebuild = true
    }

    /// 只有用户在设置里亲手拨过开关，才允许把 true 当作「用户偏好」保留；
    /// 否则启动时一律回到默认 false（防止旧版自检/异常退出把 true 落盘污染）
    private static let showHiddenUserSetKey = "MiaoFindShowHiddenUserSet"

    func setShowHidden(_ v: Bool) {
        guard v != settings.showHidden else { return }
        settings.showHidden = v
        if persistSettingsEnabled {
            UserDefaults.standard.set(true, forKey: Self.showHiddenUserSetKey)
        }
        persistSettings()
        applySearchNow(keepSelection: true)
    }

    // MARK: 工具

    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func tildePath(_ p: String) -> String {
        let home = NSHomeDirectory()
        if p == home { return "~" }
        if p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    static func readableSize(_ bytes: Int64) -> String {
        if bytes < 0 { return "" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(bytes)
        var i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        if i == 0 { return "\(bytes) B" }
        let s = v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)
        return s + " " + units[i]
    }
}
