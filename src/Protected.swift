import Foundation
import AppKit
import Darwin

// MARK: - TCC 保护位置策略
//
// 设计原则：
// 1. 扫描前主动剪枝，而不是等 fts 深入目录后被系统逐个弹窗；
// 2. 未得到用户明确选择前，不做任何可能触发 TCC 授权弹窗的探测（只 stat 路径是否存在、
//    只读探测受 FDA 保护的用户级路径判断是否已有完全磁盘访问）；
// 3. 用户跳过 / 系统拒绝的位置持久化到独立集合，重启、FSEvents 重建、手动重扫都不再重试；
// 4. 照片图库 / 音乐资料库这类包结构按名称规则整体剪枝，不进入包内遍历。

/// 一个受系统隐私保护的位置（设置页「系统保护位置」分组的一行）
struct ProtectedLocation: Identifiable, Equatable {
    enum Kind: Equatable {
        case folder          // 桌面 / 文稿 / 下载 / iCloud Drive 等 TCC 文件夹
        case photosLibrary   // 照片图库包
        case musicLibrary    // 音乐资料库结构
    }

    let path: String
    let kind: Kind
    let name: String
    let detail: String

    var id: String { path }
}

/// 一次扫描实际生效的保护规则（由用户决策 + FDA 状态合成）
struct PathGate: Equatable {
    /// 路径前缀规则：命中目录即整棵剪枝
    var prefixes: [String] = []
    /// 名称 / 通配规则：任意层级的目录或文件名命中即剪枝（如 *.photoslibrary）
    var namePatterns: [String] = []

    static let empty = PathGate()

    var isEmpty: Bool { prefixes.isEmpty && namePatterns.isEmpty }

    /// 绝对路径是否被前缀规则命中（完全相等或位于规则目录内）
    func blocksPath(_ raw: String) -> Bool {
        let p = Exclusion.normalizePath(raw)
        for rule in prefixes {
            if p == rule || p.hasPrefix(rule + "/") { return true }
        }
        return false
    }

    /// 路径中是否有任意一级组件命中名称通配（用于 FSEvents 事件路径，事件可能位于包内部）
    func blocksEventPath(_ raw: String) -> Bool {
        guard !namePatterns.isEmpty else { return blocksPath(raw) }
        if blocksPath(raw) { return true }
        let comps = (raw as NSString).pathComponents
        for comp in comps {
            let lower = comp.lowercased()
            let bytes = Array(lower.utf8)
            for pat in namePatterns {
                if bytes.withUnsafeBufferPointer({ buf in
                    Exclusion.glob(pat, buf.baseAddress!, buf.count)
                }) { return true }
            }
        }
        return false
    }
}

enum ProtectedGuard {

    // MARK: 固定保护位置

    /// 桌面 / 文稿 / 下载 / iCloud Drive：未授权访问会由系统弹出「文件与文件夹」授权框
    static func folderDefinitions() -> [ProtectedLocation] {
        let home = NSHomeDirectory()
        return [
            ProtectedLocation(path: "\(home)/Desktop", kind: .folder,
                              name: "桌面", detail: "~/Desktop"),
            ProtectedLocation(path: "\(home)/Documents", kind: .folder,
                              name: "文稿", detail: "~/Documents"),
            ProtectedLocation(path: "\(home)/Downloads", kind: .folder,
                              name: "下载", detail: "~/Downloads"),
            ProtectedLocation(path: "\(home)/Library/Mobile Documents", kind: .folder,
                              name: "iCloud Drive", detail: "~/Library/Mobile Documents"),
        ]
    }

    /// 照片 / 音乐资料库的名称通配（任意磁盘、任意层级的图库包都整体跳过）
    static let libraryNamePatterns: [String] = [
        "*.photoslibrary", "*.photolibrary", "*.musiclibrary", "*.itl",
    ]

    /// 音乐 App 的媒体库数据目录（含数据库与媒体文件），旧版 iTunes 同理
    static func musicDataPaths() -> [String] {
        let home = NSHomeDirectory()
        return ["\(home)/Music/Music", "\(home)/Music/iTunes"]
    }

    static let photosGroup = ProtectedLocation(
        path: "pattern:*.photoslibrary", kind: .photosLibrary,
        name: "照片图库", detail: "*.photoslibrary / *.photolibrary")

    static let musicGroup = ProtectedLocation(
        path: "pattern:music-library", kind: .musicLibrary,
        name: "音乐资料库", detail: "~/Music/Music、*.musiclibrary、*.itl")

    /// 仅返回本机真实存在的标准文件夹（fileExists 只做 stat，不会触发 TCC 弹窗）
    static func existingFolders() -> [ProtectedLocation] {
        folderDefinitions().filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// 判断一个目录名是否是照片 / 音乐资料库包（扫描热路径用，纯字符串）
    static func isLibraryBundleName(_ name: String) -> Bool {
        let lower = name.lowercased()
        for pat in libraryNamePatterns where pat.hasPrefix("*.") {
            let suffix = String(pat.dropFirst(1))   // ".photoslibrary"
            if lower.hasSuffix(suffix) { return true }
        }
        return false
    }

    /// 路径是否属于音乐资料库数据结构（前缀匹配）
    static func isMusicDataPath(_ raw: String) -> Bool {
        let p = Exclusion.normalizePath(raw)
        return musicDataPaths().contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    // MARK: 无弹窗授权探测

    /// 用户级 FDA 探测路径。
    ///
    /// 这些位置由 kTCCServiceSystemPolicyAllFiles（完全磁盘访问）管理：
    /// 无 FDA 时只读 open 直接返回 EPERM/EACCES，不会弹出授权框；
    /// 有 FDA 时可读。注意不能拿桌面/文稿/下载/iCloud Drive 来探测：
    /// 它们属于「文件与文件夹」授权，未授权时 open/opendir 会触发系统弹窗。
    static func fdaProbePaths() -> [String] {
        // 自检可通过 probePathsForSelfTest 临时替换，用不可读目录模拟无授权场景
        if let override = probePathsForSelfTest { return override }
        let home = NSHomeDirectory()
        return [
            "\(home)/Library/Mail",
            "\(home)/Library/Mail/V10/MailData/Envelope Index",
            "\(home)/Library/Safari",
            "\(home)/Library/Safari/Bookmarks.plist",
            "\(home)/Library/Messages",
            "\(home)/Library/Messages/chat.db",
            "\(home)/Library/Cookies",
            "\(home)/Library/HomeKit",
            "\(home)/Library/Suggestions",
            "\(home)/Library/Containers/com.apple.mail",
            "\(home)/Library/Application Support/CallHistoryDB",
            "\(home)/Library/Application Support/AddressBook",
            "\(home)/Library/Metadata/CoreSpotlight",
        ]
    }

    /// 自检专用：临时替换探测路径（正常为 nil）。绝不在生产路径上设置。
    static var probePathsForSelfTest: [String]? = nil

    /// 单次探测的结论（纯数据，便于自检构造假阳性场景）
    enum FDAProbeState: Equatable {
        case granted   // 受保护路径存在且可读
        case denied    // 受保护路径存在但被 TCC/POSIX 拒绝（EPERM/EACCES）
        case unknown   // 没有可用的受保护路径（全部不存在或为其他错误）
    }

    /// 只读探测一批路径，判断 FDA 是否生效（不读文件内容、不递归、不弹窗）。
    /// - 存在 EPERM/EACCES 的候选：保守按未授权处理（优先于可读，避免混入假阳性）；
    /// - 至少一个候选可读：已授权；
    /// - 全部不存在或异常：未知，交由调用方决定是否回退。
    static func probeUserProtectedData(paths: [String] = fdaProbePaths()) -> FDAProbeState {
        var sawReadable = false
        var sawDenied = false
        for p in paths {
            // fileExists 只做 lstat，不会触发 TCC 弹窗；不存在则跳过
            guard FileManager.default.fileExists(atPath: p) else { continue }
            errno = 0
            let fd = open(p, O_RDONLY)
            if fd >= 0 {
                close(fd)
                sawReadable = true
                continue
            }
            let e = errno
            if e == EPERM || e == EACCES {
                sawDenied = true
            }
        }
        if sawDenied { return .denied }
        if sawReadable { return .granted }
        return .unknown
    }

    /// 系统级 TCC.db 只读探测：仅当本机所有用户级候选路径都不存在时的兜底。
    /// 不能只凭它判 FDA —— 某些环境（如从已获 FDA 的终端启动子进程）它可读，
    /// 并不代表本 App 自身已获授权；必须与用户级受保护路径探测配合。
    static func systemTCCDBReadable() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 {
            close(fd)
            return true
        }
        return false
    }

    /// 纯函数：合并用户级探测与系统级兜底，得到最终 FDA 判定。
    /// 独立出来便于自检验证「系统 TCC.db 可读但受保护路径被拒」不会误判为已授权。
    static func fdaDecision(userProbe: FDAProbeState, systemTCCReadable: Bool) -> Bool {
        switch userProbe {
        case .granted: return true
        case .denied: return false
        case .unknown: return systemTCCReadable
        }
    }

    /// 完全磁盘访问（FDA）是否已授权。
    /// 主判据是用户级受保护路径的只读可达性（无弹窗、真实反映授权）；
    /// 只有本机所有候选路径都不存在时，才退回系统 TCC.db 只读探测。
    /// 任何不确定情况都按未授权处理，宁可保守剪枝，也不因误判 true 触发连环弹窗。
    static func fdaGranted() -> Bool {
        fdaDecision(userProbe: probeUserProtectedData(),
                    systemTCCReadable: systemTCCDBReadable())
    }

    /// 在用户明确点击「授权访问」后调用：尝试列目录以触发系统 TCC 弹窗 / 验证授权。
    /// 返回 true = 可读取；false = 被拒绝或无法读取。不得在用户确认前调用。
    static func probeDirectoryReadable(_ path: String) -> Bool {
        guard let dir = opendir(path) else { return false }
        defer { closedir(dir) }
        // 只需读到第一个目录项即可证明有列目录权限；readdir 本身不递归、不读文件内容
        _ = readdir(dir)
        return true
    }

    // MARK: 系统设置跳转

    static let fdaSettingsURL =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    static let filesAndFoldersSettingsURL =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"

    static func openPrivacySettings(filesAndFolders: Bool = false) {
        let s = filesAndFolders ? filesAndFoldersSettingsURL : fdaSettingsURL
        if let url = URL(string: s) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 生效规则合成

    /// 根据持久化决策与当前 FDA 状态，合成扫描 / FSEvents 共用的路径闸门。
    ///
    /// - Parameters:
    ///   - roots: 当前收录根（只对位于根内的标准文件夹生成前缀，减少无效规则）
    ///   - enabledFolders: 用户显式选择「允许」的标准文件夹（FDA 缺失时扫描会触发一次系统弹窗）
    ///   - skippedPaths: 用户跳过或系统拒绝后持久化的路径（最高优先级，任何情况下都剪枝）
    ///   - mediaLibrariesOptIn: 用户是否要求索引照片/音乐资料库内部；即使为 true，无 FDA 时仍剪枝
    ///   - fda: 当前完全磁盘访问状态
    static func gate(roots: [String],
                     enabledFolders: Set<String>,
                     skippedPaths: Set<String>,
                     mediaLibrariesOptIn: Bool,
                     fda: Bool) -> PathGate {
        var g = PathGate()
        let normRoots = Set(roots.map { Exclusion.normalizePath($0) })

        // 1) 显式跳过 / 被系统拒绝的位置：永远剪枝，即使用户开过 FDA（尊重用户手动关闭）
        for raw in skippedPaths {
            let p = Exclusion.normalizePath(raw)
            guard p.hasPrefix("/") else { continue }
            if !g.prefixes.contains(p) { g.prefixes.append(p) }
        }

        // 2) 未取得 FDA 时，未被用户显式允许的标准 TCC 文件夹默认剪枝（不探测、不弹窗）
        if !fda {
            for loc in existingFolders() {
                let p = Exclusion.normalizePath(loc.path)
                if skippedPaths.contains(p) { continue }
                if enabledFolders.contains(p) { continue }
                let underRoot = normRoots.contains { r in
                    p == r || p.hasPrefix(r + "/") || r.hasPrefix(p + "/")
                }
                if underRoot, !g.prefixes.contains(p) { g.prefixes.append(p) }
            }
        }

        // 3) 照片 / 音乐资料库：默认整体剪枝；用户显式开启且 FDA 就绪后才放行
        let librariesAccessible = mediaLibrariesOptIn && fda
        if !librariesAccessible {
            g.namePatterns.append(contentsOf: libraryNamePatterns)
            for raw in musicDataPaths() {
                let p = Exclusion.normalizePath(raw)
                if FileManager.default.fileExists(atPath: p), !g.prefixes.contains(p) {
                    g.prefixes.append(p)
                }
            }
        }

        return g
    }

    /// 扫描出的不可读目录是否属于「权限拒绝」（区别于盘未挂载 / 路径不存在）
    static func isPermissionErrno(_ e: Int32) -> Bool {
        e == EPERM || e == EACCES
    }

    /// 路径是否像受保护的个人数据位置（用于决定是否把拒绝结果归入「系统保护位置」）
    static func isPersonalDataPath(_ raw: String) -> Bool {
        let p = Exclusion.normalizePath(raw)
        let home = NSHomeDirectory()
        if p == home || p.hasPrefix(home + "/") { return true }
        if p.hasPrefix("/Volumes/") { return true }
        return false
    }
}
