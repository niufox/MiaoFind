import Foundation
import AppKit
import Darwin

// MARK: - TCC 保护位置策略
//
// 设计原则：
// 1. 扫描前主动剪枝，而不是等 fts 深入目录后被系统逐个弹窗；
// 2. 未得到用户明确选择前，不做任何可能触发 TCC 授权弹窗的探测（只 stat 路径是否存在、
//    只读打开系统 TCC.db 判断是否已有完全磁盘访问）；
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

    /// 完全磁盘访问（FDA）是否已授权。
    /// 只读打开系统 TCC 数据库：未授权时内核/TCC 直接返回 EPERM，不会弹出任何授权框。
    /// 任何非 EPERM/EACCES 的异常都按「未知 = 未确认授权」处理，宁可保守剪枝。
    static func fdaGranted() -> Bool {
        let paths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        for p in paths {
            let fd = open(p, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
            let e = errno
            // EPERM/EACCES = 存在但无权（无 FDA）；ENOENT = 文件不存在（异常系统），继续尝试
            if e != EPERM && e != EACCES && e != ENOENT {
                // 其他错误（如 EIO）不代表授权，保守返回 false
                return false
            }
        }
        return false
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
