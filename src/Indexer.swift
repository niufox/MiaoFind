import Foundation
import Darwin

// MARK: - 扫描器（libc fts：逐目录批量读取，远快于 FileManager.enumerator）

/// 索引排除规则：含 `/` 视为路径前缀（目录及其整棵子树），否则按名称/通配匹配
struct Exclusion {

    struct PathRule {
        let bytes: [UInt8]      // 标准化后的绝对路径（无尾斜杠）
        let display: String
    }

    var paths: [PathRule] = []
    var names: [String] = []    // 小写，可含 * 与 ?

    /// 建索引时永远跳过的系统噪音（不可删，设置里以灰行展示）
    static let systemNameRules: [String] = [
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100",
        ".TemporaryItems", ".Trashes", ".vol", ".MobileBackups",
    ]

    /// 系统缓存/容器/日志/回收站：搜索价值极低，默认整棵跳过
    static let systemPathRules: [String] = [
        "~/Library/Caches", "~/Library/Containers", "~/Library/Application Support/Caches",
        "~/Library/Logs", "~/.Trash", "~/.cache", "/private/var/folders",
    ]

    static let empty = Exclusion()

    var isEmpty: Bool { paths.isEmpty && names.isEmpty }

    /// 规则归类：含 `/` 视为路径，否则视为名称/通配
    static func isPathRule(_ raw: String) -> Bool {
        raw.contains("/")
    }

    static func normalizePath(_ raw: String) -> String {
        var p = (raw as NSString).expandingTildeInPath
        if p.count > 1, p.hasSuffix("/") { p = String(p.dropLast()) }
        p = (p as NSString).standardizingPath
        return p
    }

    static func normalizeName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespaces).lowercased()
    }

    init() {}

    /// 由用户规则 + 系统默认规则合成
    init(userRules: [String], includeSystem: Bool = true) {
        self.init(userRules: userRules, gate: nil, includeSystem: includeSystem)
    }

    /// 由用户规则 + 系统默认规则 + 系统保护闸门合成。
    /// gate 中的路径已标准化、名称已小写，直接进匹配表（与用户黑名单分离，便于统计与回显）。
    init(userRules: [String], gate: PathGate? = nil, includeSystem: Bool = true) {
        var all = includeSystem ? (Exclusion.systemPathRules + Exclusion.systemNameRules) : []
        all.append(contentsOf: userRules)
        for raw in all {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            if Exclusion.isPathRule(t) {
                let p = Exclusion.normalizePath(t)
                guard p.hasPrefix("/"), !p.isEmpty else { continue }
                paths.append(PathRule(bytes: Array(p.utf8), display: p))
            } else {
                names.append(Exclusion.normalizeName(t))
            }
        }
        if let gate {
            for p in gate.prefixes where p.hasPrefix("/") && !p.isEmpty {
                if !paths.contains(where: { $0.display == p }) {
                    paths.append(PathRule(bytes: Array(p.utf8), display: p))
                }
            }
            for n in gate.namePatterns {
                let nn = Exclusion.normalizeName(n)
                if !nn.isEmpty, !names.contains(nn) { names.append(nn) }
            }
        }
    }

    /// 路径前缀判定：完全相等，或以 `<规则>/` 开头（避免 /a/b 命中 /a/bc）
    func matchesPath(_ p: UnsafePointer<UInt8>, _ len: Int) -> Bool {
        guard !paths.isEmpty, len > 0 else { return false }
        for r in paths {
            let n = r.bytes.count
            if len < n { continue }
            var i = 0
            var same = true
            r.bytes.withUnsafeBufferPointer { rb in
                let base = rb.baseAddress!
                while i < n {
                    if p[i] != base[i] { same = false; return }
                    i += 1
                }
            }
            if !same { continue }
            if len == n { return true }
            if p[n] == UInt8(ascii: "/") { return true }
        }
        return false
    }

    /// 字符串版路径判定（非热路径用）
    func matchesPathString(_ s: String) -> Bool {
        guard !paths.isEmpty else { return false }
        let b = Array(s.utf8)
        guard !b.isEmpty else { return false }
        return b.withUnsafeBufferPointer { matchesPath($0.baseAddress!, $0.count) }
    }

    /// 名称判定（传入同名的小写字节）：支持 * 与 ? 通配
    func matchesName(_ lower: UnsafePointer<UInt8>, _ len: Int) -> Bool {
        guard !names.isEmpty, len > 0 else { return false }
        for pat in names {
            if Exclusion.glob(pat, lower, len) { return true }
        }
        return false
    }

    /// 极简 glob：* 任意串、? 单字符，其余按字面（两边都已小写）
    static func glob(_ pattern: String, _ s: UnsafePointer<UInt8>, _ len: Int) -> Bool {
        let pb = Array(pattern.utf8)
        var pi = 0, si = 0
        var starP = -1, starS = 0
        while si < len {
            if pi < pb.count, pb[pi] == UInt8(ascii: "?") || pb[pi] == s[si] {
                pi += 1; si += 1
            } else if pi < pb.count, pb[pi] == UInt8(ascii: "*") {
                starP = pi; starS = si; pi += 1
            } else if starP >= 0 {
                pi = starP + 1
                starS += 1
                si = starS
            } else {
                return false
            }
        }
        while pi < pb.count, pb[pi] == UInt8(ascii: "*") { pi += 1 }
        return pi == pb.count
    }

    /// 统计一棵子树里的条目数（用于「排除 M 条」），有截止时间，超时标记为不精确。
    /// gate 命中的目录直接不数：对 TCC 保护目录做二次 fts 同样可能触发系统授权弹窗。
    static func countEntries(in dirs: [String], deadline: TimeInterval,
                             gate: PathGate? = nil) -> (count: Int, exact: Bool) {
        var total = 0
        let end = Date().addingTimeInterval(deadline)
        for dir in dirs {
            if Date() > end { return (total, false) }
            if let gate, gate.blocksEventPath(dir) { continue }
            var cPaths: [UnsafeMutablePointer<CChar>?] = [strdup(dir), nil]
            defer { for p in cPaths where p != nil { free(p) } }
            guard let stream = fts_open(&cPaths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { continue }
            while let ent = fts_read(stream) {
                let info = Int(ent.pointee.fts_info)
                if info == Int(FTS_DNR) || info == Int(FTS_ERR) || info == Int(FTS_NS)
                    || info == Int(FTS_DC) || info == Int(FTS_DOT) { continue }
                if info == Int(FTS_DP) { continue }
                total += 1
                if total % 4096 == 0, Date() > end {
                    fts_close(stream)
                    return (total, false)
                }
            }
            fts_close(stream)
        }
        return (total, true)
    }
}

enum Indexer {

    /// 明确跳过的系统噪音目录
    static let noiseNames: Set<String> = [
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems",
        ".Trashes", ".vol", ".MobileBackups",
    ]

    struct WalkStats {
        var prunedDirs: [String] = []   // 被整棵剪掉的目录（用于统计「排除 M 条」）
        var skippedFiles = 0
        /// 打不开 / 读不了的目录（权限不足、外接盘没挂载），用于给用户明确提示，而不是只给 0 条
        var unreachableDirs: [String] = []
        /// 因 EPERM/EACCES（TCC 拒绝或 Unix 权限）打不开的目录；上层据此持久跳过，避免反复弹窗/重试
        var permissionDeniedDirs: [String] = []

        mutating func noteUnreachable(_ path: String) {
            guard unreachableDirs.count < 20, !unreachableDirs.contains(path) else { return }
            unreachableDirs.append(path)
        }

        mutating func notePermissionDenied(_ path: String) {
            guard permissionDeniedDirs.count < 50, !permissionDeniedDirs.contains(path) else { return }
            permissionDeniedDirs.append(path)
        }
    }

    static func walk(roots: [String], skipBundles: Bool, excludes: [String] = [],
                     gate: PathGate = .empty,
                     progress: @escaping (Int) -> Void,
                     isCancelled: @escaping () -> Bool) -> (store: IndexStore, stats: WalkStats) {
        let store = IndexStore()
        var stats = WalkStats()
        let rules = Exclusion(userRules: excludes, gate: gate)
        var total = 0
        for root in roots {
            if isCancelled() { break }
            total += walkOne(root: root, into: store, skipBundles: skipBundles,
                             rules: rules, stats: &stats,
                             progress: { more in progress(total + more) },
                             stop: { isCancelled() })
        }
        return (store, stats)
    }

    @discardableResult
    static func walkOne(root: String, into store: IndexStore, skipBundles: Bool,
                        rules: Exclusion = .empty, stats: inout WalkStats,
                        progress: ((Int) -> Void)? = nil,
                        stop: (() -> Bool)? = nil) -> Int {
        var cPaths: [UnsafeMutablePointer<CChar>?] = [strdup(root), nil]
        defer { for p in cPaths where p != nil { free(p) } }
        guard let stream = fts_open(&cPaths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            stats.noteUnreachable(root)
            return 0
        }
        defer { fts_close(stream) }

        var dirStack: [Int32] = []
        var added = 0
        var sinceReport = 0
        var scratch = [UInt8](repeating: 0, count: 512)

        while let ent = fts_read(stream) {
            // 被新一代重建顶掉时立刻收工（否则两次全盘扫描并行，会把重建时间翻倍）
            if let stop, stop() { break }
            let e = ent.pointee
            let info = Int(e.fts_info)
            if info == Int(FTS_DNR) || info == Int(FTS_ERR) || info == Int(FTS_NS) {
                // 目录打不开（多半是权限）：记下来，扫描结束后告诉用户，而不是静默给出 0 条
                if let p = e.fts_path {
                    let s = String(cString: p)
                    stats.noteUnreachable(s)
                    // TCC 拒绝 / Unix 权限不足：单独记账，上层持久化跳过，下次扫描不再触发
                    if ProtectedGuard.isPermissionErrno(e.fts_errno) {
                        stats.notePermissionDenied(s)
                    }
                }
                continue
            }
            if info == Int(FTS_DC) || info == Int(FTS_DOT) { continue }

            let level = Int(e.fts_level)
            guard let pathPtr = e.fts_path else { continue }
            let pathLen = Int(strlen(pathPtr))
            let nameLen = Int(e.fts_namelen)
            let namePtr = UnsafeRawPointer(pathPtr + (pathLen - nameLen))
                .assumingMemoryBound(to: UInt8.self)
            let pathBytes = UnsafeRawPointer(pathPtr).assumingMemoryBound(to: UInt8.self)

            let isPreDir = (info == Int(FTS_D))
            let isPostDir = (info == Int(FTS_DP))

            if isPreDir || isPostDir {
                guard isPreDir else { continue }

                // 排除规则命中：整棵子树直接剪枝（不读子项，建索引时间不会增加）
                var nameExcluded = false
                withLower(&scratch, namePtr, nameLen) { lp, ll in
                    if rules.matchesName(lp, ll) { nameExcluded = true }
                }
                let byPath = rules.matchesPath(pathBytes, pathLen)
                let skipBundlesHit = level > 0 && shouldSkipDir(namePtr, nameLen, skipBundles: skipBundles)
                if byPath || nameExcluded || skipBundlesHit {
                    if stats.prunedDirs.count < 4000 {
                        stats.prunedDirs.append(String(decoding: UnsafeBufferPointer(start: pathBytes, count: pathLen),
                                                       as: UTF8.self))
                    }
                    fts_set(stream, ent, FTS_SKIP)
                    sinceReport += 1
                    if sinceReport >= 5000 { sinceReport = 0; progress?(added) }
                    continue
                }

                let dirIndex = store.addDir(pathBytes, pathLen)
                if level < dirStack.count {
                    dirStack[level] = dirIndex
                    dirStack.removeSubrange((level + 1)..<dirStack.count)
                } else {
                    dirStack.append(dirIndex)
                }

                // 根目录自身不入表
                if level > 0, level - 1 < dirStack.count {
                    let parent = dirStack[level - 1]
                    let flag = dirEntryFlag(namePtr, nameLen)
                    var size: Int64 = 0
                    var mtime: Int32 = 0
                    if let sp = e.fts_statp {
                        size = Int64(sp.pointee.st_size)
                        mtime = Int32(sp.pointee.st_mtimespec.tv_sec)
                    }
                    withLower(&scratch, namePtr, nameLen) { lp, ll in
                        store.appendEntry(name: namePtr, nameLen: nameLen,
                                          lower: lp, lowerLen: ll,
                                          dir: parent, flag: flag, size: size, mtime: mtime)
                    }
                    added += 1
                }

                sinceReport += 1
                if sinceReport >= 5000 { sinceReport = 0; progress?(added) }
                continue
            }

            // 文件 / 符号链接
            guard level >= 1, level - 1 < dirStack.count else { continue }
            var size: Int64 = 0
            var mtime: Int32 = 0
            if let sp = e.fts_statp {
                size = Int64(sp.pointee.st_size)
                mtime = Int32(sp.pointee.st_mtimespec.tv_sec)
            }
            let parent = dirStack[level - 1]
            let flag = entryFlag(namePtr, nameLen)
            if rules.matchesPath(pathBytes, pathLen) {
                stats.skippedFiles += 1
                sinceReport += 1
                if sinceReport >= 5000 { sinceReport = 0; progress?(added) }
                continue
            }
            var fileExcluded = false
            withLower(&scratch, namePtr, nameLen) { lp, ll in
                if rules.matchesName(lp, ll) { fileExcluded = true; return }
                store.appendEntry(name: namePtr, nameLen: nameLen,
                                  lower: lp, lowerLen: ll,
                                  dir: parent, flag: flag, size: size, mtime: mtime)
            }
            if fileExcluded {
                stats.skippedFiles += 1
                sinceReport += 1
                if sinceReport >= 5000 { sinceReport = 0; progress?(added) }
                continue
            }
            added += 1
            sinceReport += 1
            if sinceReport >= 5000 { sinceReport = 0; progress?(added) }
        }
        progress?(added)
        return added
    }

    @inline(__always)
    static func entryFlag(_ name: UnsafePointer<UInt8>, _ len: Int) -> UInt8 {
        var f: UInt8 = 0
        if IndexFold.isHiddenName(name, len) { f |= EntryFlag.hidden }
        return f
    }

    static func dirEntryFlag(_ name: UnsafePointer<UInt8>, _ len: Int) -> UInt8 {
        entryFlag(name, len) | EntryFlag.dir
    }

    /// 生成小写名并回调（复用 scratch，避免每条目分配）
    @inline(__always)
    static func withLower(_ scratch: inout [UInt8], _ p: UnsafePointer<UInt8>, _ n: Int,
                          body: (UnsafePointer<UInt8>, Int) -> Void) {
        // 折叠规则与 IndexStore.search 的查询归一化共用 IndexFold，只有一份实现
        IndexFold.foldBytes(p, n, scratch: &scratch, body: body)
    }

    @inline(__always)
    static func shouldSkipDir(_ name: UnsafePointer<UInt8>, _ len: Int, skipBundles: Bool) -> Bool {
        guard len > 0 else { return false }
        if name[0] == UInt8(ascii: ".") {
            let s = String(decoding: UnsafeBufferPointer(start: name, count: len), as: UTF8.self)
            if noiseNames.contains(s) { return true }
        }
        if skipBundles {
            // 照片图库不在此处理：它由 ProtectedGuard 保护闸门统一控制
            // （默认整体剪枝；用户显式开启且 FDA 就绪后允许索引），避免两个开关互相打架。
            let s = String(decoding: UnsafeBufferPointer(start: name, count: len), as: UTF8.self)
            if s.hasSuffix(".app") || s.hasSuffix(".framework")
                || s.hasSuffix(".appex") || s.hasSuffix(".xcarchive") { return true }
        }
        return false
    }
}

// MARK: - 落盘 / 读取（启动秒开）

/// 串行保存队列：所有写盘（后台 saveIndex / 退出 saveIndexNow）都走这里。
/// · 唯一 tmp：每次保存用自己的 `index.dat.tmp.<uuid>`，绝不共用同一个 tmp 文件；
/// · generation：入队时记录代数，执行时比对当前代数，旧代快照不得覆盖更新的索引；
/// · 原子替换：失败时删自己的 tmp，旧 index.dat 原样保留。
enum IndexSaveQueue {
    static let queue = DispatchQueue(label: "miaofind.index-save", qos: .utility)
    private static let lock = NSLock()
    private static var generation: UInt64 = 0

    /// 当前保存代数（主线程 / 后台共用一把锁）
    static var currentGeneration: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return generation
    }

    /// 索引换代：新快照入队前调用，使排队中的旧代保存全部作废
    @discardableResult
    static func advance() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    static func isCurrent(_ gen: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation == gen
    }

    /// 后台异步保存（不阻塞调用方）。completion 回主线程。
    static func enqueue(store: IndexStore, url: URL, gen: UInt64,
                        completion: @escaping (String?) -> Void) {
        queue.async {
            let result = perform(store: store, url: url, gen: gen)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 同步保存（退出时用）：在串行队列上执行，与后台保存互斥、共用同一代检查。
    static func performSync(store: IndexStore, url: URL, gen: UInt64) -> String? {
        if queue === DispatchQueue.currentQueueLabel {
            return perform(store: store, url: url, gen: gen)
        }
        return queue.sync { perform(store: store, url: url, gen: gen) }
    }

    /// 已在串行队列内：先比对代数，再写唯一 tmp + 原子替换
    static func perform(store: IndexStore, url: URL, gen: UInt64) -> String? {
        guard isCurrent(gen) else { return nil }   // 旧代快照：直接丢弃，不回退索引
        return IndexPersistence.save(store, to: url, tmpSuffix: UUID().uuidString)
    }
}

private extension DispatchQueue {
    /// 仅用 label 比较当前队列，避免 Swift 并发模型下 DispatchQueue.sync 的重入死锁
    static var currentQueueLabel: DispatchQueue? {
        let label = String(cString: __dispatch_queue_get_label(nil), encoding: .utf8) ?? ""
        return label == "miaofind.index-save" ? IndexSaveQueue.queue : nil
    }
}

enum IndexPersistence {

    static let magic: [UInt8] = Array("MIAOFND2".utf8)
    static let version: Int32 = 6

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MiaoFind", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static var indexURL: URL { directory.appendingPathComponent("index.dat") }

    /// 写盘：成功返回 nil，失败返回给用户看的原因（磁盘满 / 只读卷），不能只 NSLog
    /// tmpSuffix 由 IndexSaveQueue 提供唯一值；并发保存绝不共用 index.dat.tmp。
    static func save(_ store: IndexStore, to url: URL, tmpSuffix: String? = nil) -> String? {
        let n = store.count
        guard n > 0 else { return L("索引为空，未写入") }
        let dc = store.dirCount
        guard dc > 0 else { return L("索引为空，未写入") }

        let flags = store.flags, sizes = store.sizes, mtimes = store.mtimes
        let dirIdx = store.dirIdx, nameStart = store.nameStart, dirStart = store.dirStart
        let nameBuf = store.nameBuf, lnameBuf = store.lnameBuf, dirBuf = store.dirBuf

        let tmp = url.appendingPathExtension("tmp").appendingPathExtension(tmpSuffix ?? "single")
        let created = FileManager.default.createFile(atPath: tmp.path, contents: nil)
        guard created, let fh = try? FileHandle(forWritingTo: tmp) else {
            NSLog("[MiaoFind] createFile failed at %@ created=%d err=%@", tmp.path, created ? 1 : 0, String(describing: NSError(domain: NSPOSIXErrorDomain, code: Int(errno))))
            return L("无法创建索引文件（磁盘可能已满）")
        }

        var header = Data()
        header.append(contentsOf: magic)
        func put(_ v: Int32) { var x = v; header.append(Data(bytes: &x, count: 4)) }
        put(version); put(Int32(n)); put(Int32(dc))
        put(Int32(nameBuf.count)); put(Int32(lnameBuf.count)); put(Int32(dirBuf.count))
        do {
            try fh.write(contentsOf: header)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return L("写入索引失败（磁盘可能已满）")
        }

        var writeError: Error?
        func write<T>(_ arr: [T]) {
            guard writeError == nil else { return }
            arr.withUnsafeBytes { raw in
                if raw.count > 0 {
                    do { try fh.write(contentsOf: Data(raw)) } catch { writeError = error }
                }
            }
        }
        write(flags); write(sizes); write(mtimes); write(dirIdx)
        write(nameStart); write(dirStart)
        write(nameBuf); write(lnameBuf); write(dirBuf)
        do { try fh.synchronize() } catch { if writeError == nil { writeError = error } }
        do { try fh.close() } catch { if writeError == nil { writeError = error } }

        // 正文没写完：删掉 tmp，保留旧 index.dat（不能先删旧的再 move，否则磁盘满就两头落空）
        if writeError != nil {
            try? FileManager.default.removeItem(at: tmp)
            NSLog("[MiaoFind] write err %@", String(describing: writeError!))
            return L("写入索引失败（磁盘可能已满）")
        }

        // 原子替换：replaceItemAt 失败时系统会把旧文件原样留下
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            return nil
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            NSLog("[MiaoFind] replace err %@", String(describing: error))
            return L("无法保存索引（磁盘可能已满或目录只读）")
        }
    }

    static func load(from url: URL) -> IndexStore? {
        guard let data = try? Data(contentsOf: url) else { return nil }   // 不用 mmap：避免映射页常驻，读完即释放
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> IndexStore? in
            guard raw.count > 32 else { return nil }
            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for i in 0..<8 where base[i] != magic[i] { return nil }
            var off = 8
            func next() -> Int32 {
                var v: Int32 = 0
                memcpy(&v, base + off, 4); off += 4
                return v
            }
            guard next() == version else { return nil }
            let n = Int(next())
            let dc = Int(next())
            let nbc = Int(next())
            let lbc = Int(next())
            let dbc = Int(next())
            guard n > 0, n < 60_000_000, dc > 0, dc < 20_000_000,
                  nbc >= 0, lbc >= 0, dbc >= 0 else { return nil }

            let need = n * 13 + n * 4 + (n + 1) * 4 + (dc + 1) * 4 + nbc + lbc + dbc
            guard raw.count >= off + need else { return nil }

            let store = IndexStore()
            store.flags = Array(UnsafeBufferPointer(start: base + off, count: n)); off += n
            store.sizes = Array(UnsafeBufferPointer(
                start: UnsafeRawPointer(base + off).assumingMemoryBound(to: Int64.self), count: n)); off += n * 8
            store.mtimes = Array(UnsafeBufferPointer(
                start: UnsafeRawPointer(base + off).assumingMemoryBound(to: Int32.self), count: n)); off += n * 4
            store.dirIdx = Array(UnsafeBufferPointer(
                start: UnsafeRawPointer(base + off).assumingMemoryBound(to: Int32.self), count: n)); off += n * 4
            store.nameStart = Array(UnsafeBufferPointer(
                start: UnsafeRawPointer(base + off).assumingMemoryBound(to: Int32.self), count: n + 1)); off += (n + 1) * 4
            store.dirStart = Array(UnsafeBufferPointer(
                start: UnsafeRawPointer(base + off).assumingMemoryBound(to: Int32.self), count: dc + 1)); off += (dc + 1) * 4
            store.nameBuf = Array(UnsafeBufferPointer(start: base + off, count: nbc)); off += nbc
            store.lnameBuf = Array(UnsafeBufferPointer(start: base + off, count: lbc)); off += lbc
            store.dirBuf = Array(UnsafeBufferPointer(start: base + off, count: dbc)); off += dbc
            // 偏移表校验：被改坏的文件不能让 name(at:)/dirPath 切片越界（Swift 越界直接 trap）
            guard store.isOffsetConsistent else { return nil }
            return store
        }
    }
}
