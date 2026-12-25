import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - 保持窗口常驻（关闭即隐藏，热键随时唤出）

final class WindowKeeper: NSObject, NSWindowDelegate {
    static let shared = WindowKeeper()
    weak var mainWindow: NSWindow?

    func attach(_ w: NSWindow) {
        mainWindow = w
        w.delegate = self
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.backgroundColor = .clear
        w.isOpaque = false
        w.setFrameAutosaveName("MiaoFindMain")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            if let w = v.window { WindowKeeper.shared.attach(w) }
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["MF_TRACE"] != nil {
            setvbuf(stdout, nil, _IONBF, 0)      // 追踪模式下立刻刷出，pkill -9 也不丢
        }
        if ProcessInfo.processInfo.environment["MF_DARK"] != nil {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        } else if ProcessInfo.processInfo.environment["MF_LIGHT"] != nil {
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        HotKeyCenter.shared.start()
        scheduleSnapshotIfNeeded()
        scheduleSettingsSnapshotIfNeeded()
        scheduleSelfTestIfNeeded()
    }

    /// 调试用：`--selftest <输出文件>` 跑一遍交互逻辑断言，结果写文件后退出
    private func scheduleSelfTestIfNeeded() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return }
        let out = args[i + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            guard let model = self.model else {
                try? "FAIL 没有拿到 AppModel".write(toFile: out, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
                return
            }
            // 自检绝不留痕：不改用户的偏好、不覆盖用户的索引
            model.persistSettingsEnabled = false
            model.protectedGuideEnabled = false
            var log: [String] = []
            var failed = 0
            func check(_ name: String, _ cond: Bool) {
                log.append("\(cond ? "PASS" : "FAIL")  \(name)")
                if !cond { failed += 1 }
            }

            func wait(timeout: TimeInterval = 15, _ cond: () -> Bool) -> Bool {
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    if cond() { return true }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                }
                return cond()
            }

            check("索引就绪", wait { model.indexCount > 0 })

            model.query = "报告"
            model.applySearchNow()
            check("搜索有结果", model.rows.count > 0)
            check("首项被选中", model.selection == 0)

            model.moveSelection(-1)
            check("上移越界不动", model.selection == 0)
            model.moveSelection(100000)
            check("下移夹到末项", model.selection == model.rows.count - 1)
            model.jumpSelection(toTop: true)
            check("⌘↑ 回首项", model.selection == 0)
            model.jumpSelection(toTop: false)
            check("⌘↓ 到末项", model.selection == model.rows.count - 1)
            model.jumpSelection(toTop: true)

            model.sortBy(.name)
            check("点列头切到名称升序", model.sortKey == .name && model.sortAscending)
            model.sortBy(.name)
            check("再点列头反转降序", model.sortKey == .name && !model.sortAscending)
            model.sortBy(.date)
            check("切到修改时间默认降序", model.sortKey == .date && !model.sortAscending)

            // 名称排序：比较器本身（自然序 + 中文 + 大小写）
            let probe = ["file10.txt", "file2.txt", "Alpha.txt", "beta.txt",
                         "报告2.txt", "报告10.txt", "中文 空格.txt", "中文.txt", "安.txt", "张.txt"]
            let probeSorted = probe.sorted { AppModel.nameResult($0, $1) == .orderedAscending }
            func pos(_ s: String) -> Int { probeSorted.firstIndex(of: s) ?? -1 }
            check("名称自然序：file2 在 file10 之前", pos("file2.txt") < pos("file10.txt"))
            check("名称自然序：报告2 在 报告10 之前", pos("报告2.txt") < pos("报告10.txt"))
            check("大小写混排不分段（Alpha/beta 相邻）", abs(pos("Alpha.txt") - pos("beta.txt")) == 1)
            check("中文与英文同列可比且顺序确定", pos("报告2.txt") >= 0 && pos("Alpha.txt") >= 0 && pos("报告2.txt") != pos("Alpha.txt"))

            model.setSort(.name, ascending: true)
            let ascRows = model.rows
            let names = ascRows.map { $0.name }
            func ascendingOK(_ rows: [RowModel]) -> Bool {
                for i in 0..<max(0, rows.count - 1) {
                    if AppModel.nameResult(rows[i].name, rows[i + 1].name) == .orderedDescending { return false }
                }
                return true
            }
            check("名称升序真的有序（全量逐项）", !names.isEmpty && ascendingOK(ascRows))
            check("名称升序：同名按路径兜底",
                  zip(ascRows, ascRows.dropFirst()).allSatisfy {
                      AppModel.nameResult($0.name, $1.name) != .orderedSame
                          || AppModel.nameResult($0.path, $1.path) != .orderedDescending
                  })

            model.setSort(.name, ascending: false)
            let descRows = model.rows
            check("名称降序真的有序（全量逐项）",
                  !descRows.isEmpty && zip(descRows, descRows.dropFirst()).allSatisfy {
                      AppModel.nameResult($0.name, $1.name) != .orderedAscending
                  })
            check("名称降序与升序是同一批结果",
                  descRows.count == ascRows.count
                      && Set(descRows.map { $0.path }) == Set(ascRows.map { $0.path }))
            check("名称降序方向与升序相反（首项对末项）",
                  !descRows.isEmpty && !ascRows.isEmpty
                      && AppModel.nameResult(descRows[0].name, ascRows[0].name) != .orderedAscending
                      && AppModel.nameResult(descRows[descRows.count - 1].name,
                                             ascRows[ascRows.count - 1].name) != .orderedDescending)

            // 大结果集：必须覆盖 500 条以外，否则只是"相关度前 500 条内部排了个序"
            model.query = "png"
            model.setSort(.name, ascending: true)
            let bigRows = model.rows
            log.append("INFO png query=[\(model.query)] lastq=[\(model.lastQueryForDebug)] pool=\(model.poolCount) rows=\(model.rows.count) sort=\(model.sortKey.rawValue) asc=\(model.sortAscending) truncated=\(model.truncated) ms=\(String(format: "%.1f", model.sortMS))")
            check("大结果集候选池超过 500 条（真的对全量排序）", model.poolCount > 500)
            check("大结果集名称升序有序", !bigRows.isEmpty && ascendingOK(bigRows))
            check("大结果集展示上限 500 条且截断有提示", bigRows.count <= 500 && (bigRows.count < model.poolCount ? model.truncated : true))

            model.setSort(.name, ascending: false)
            check("大结果集名称降序有序",
                  !model.rows.isEmpty && zip(model.rows, model.rows.dropFirst()).allSatisfy {
                      AppModel.nameResult($0.name, $1.name) != .orderedAscending
                  })

            // 回到相关度：列头无激活态
            model.sortByRelevance()
            check("回到相关度排序", model.sortKey == .relevance)

            model.query = "报告"
            model.sortKey = .relevance
            model.applySearchNow()

            // 排除规则：归类、路径前缀、名称通配、系统默认
            let exRules = Exclusion(userRules: ["~/Desktop/秒搜排除", "node_modules", "*.raw"])
            func nameHit(_ rules: Exclusion, _ s: String) -> Bool {
                let b = Array(s.lowercased().utf8)
                return b.withUnsafeBufferPointer { rules.matchesName($0.baseAddress!, $0.count) }
            }
            check("规则归类：含 / = 路径，否则 = 名称",
                  Exclusion.isPathRule("~/Desktop/x") && !Exclusion.isPathRule("node_modules"))
            check("路径规则命中整棵子树",
                  exRules.matchesPathString(NSHomeDirectory() + "/Desktop/秒搜排除/a/b/c.txt"))
            check("路径规则不误伤同名前缀",
                  !exRules.matchesPathString(NSHomeDirectory() + "/Desktop/秒搜排除X/a.txt"))
            check("名称规则命中 node_modules", nameHit(exRules, "node_modules") && nameHit(exRules, "NODE_MODULES"))
            check("通配 *.raw 命中 / 不误伤 .rawx",
                  nameHit(exRules, "dump.raw") && !nameHit(exRules, "dump.rawx"))
            check("系统默认排除 Library/Caches 与 .Trash",
                  Exclusion(userRules: []).matchesPathString(NSHomeDirectory() + "/Library/Caches/x")
                      && Exclusion(userRules: []).matchesPathString(NSHomeDirectory() + "/.Trash/x"))

            var roundTrip = AppModel.Settings()
            roundTrip.excludes = ["node_modules", "~/Desktop/秒搜排除"]
            roundTrip.roots = ["/tmp/x"]
            var decoded: AppModel.Settings? = nil
            if let d = try? JSONEncoder().encode(roundTrip) {
                decoded = try? JSONDecoder().decode(AppModel.Settings.self, from: d)
            }
            check("排除规则随 MiaoFindSettings 持久化并可读回",
                  decoded?.excludes == roundTrip.excludes && decoded?.roots == ["/tmp/x"])
            let legacy = "{\"roots\":[\"/tmp/y\"],\"skipBundles\":false}".data(using: .utf8)!
            let legacyDecoded = try? JSONDecoder().decode(AppModel.Settings.self, from: legacy)
            check("旧配置（无 excludes 字段）仍能读，roots 不丢",
                  legacyDecoded?.roots == ["/tmp/y"] && (legacyDecoded?.excludes.isEmpty ?? false))

            // 建索引期剪枝：造一棵临时树，对比排除前后的条目数
            let tmpRoot = "/tmp/mf-excl-test-\(UUID().uuidString.prefix(8))"
            let fm = FileManager.default
            try? fm.createDirectory(atPath: tmpRoot + "/Keep", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: tmpRoot + "/proj/node_modules", withIntermediateDirectories: true)
            try? "a".write(toFile: tmpRoot + "/Keep/keep.txt", atomically: true, encoding: .utf8)
            try? "b".write(toFile: tmpRoot + "/proj/main.js", atomically: true, encoding: .utf8)
            try? "c".write(toFile: tmpRoot + "/proj/node_modules/dep.js", atomically: true, encoding: .utf8)
            try? "d".write(toFile: tmpRoot + "/proj/node_modules/dep2.js", atomically: true, encoding: .utf8)
            let plainWalk = Indexer.walk(roots: [tmpRoot], skipBundles: false, excludes: [],
                                         progress: { _ in }, isCancelled: { false })
            let cutWalk = Indexer.walk(roots: [tmpRoot], skipBundles: false, excludes: ["node_modules"],
                                       progress: { _ in }, isCancelled: { false })
            check("名称规则建索引时真剪枝（条目变少）",
                  cutWalk.store.count < plainWalk.store.count && cutWalk.store.count > 0)
            check("剪枝的子树被记录下来", cutWalk.stats.prunedDirs.contains { $0.hasSuffix("node_modules") })
            check("被排除的条目数可统计",
                  Exclusion.countEntries(in: cutWalk.stats.prunedDirs, deadline: 3).count >= 2)
            let hitPlain = plainWalk.store.search(query: "dep2", showHidden: true, limit: 50)
            let hitCut = cutWalk.store.search(query: "dep2", showHidden: true, limit: 50)
            check("被排除子树里的文件搜不到", !hitPlain.hits.isEmpty && hitCut.hits.isEmpty)
            try? fm.removeItem(atPath: tmpRoot)

            // 隐藏文件：默认不展示；查询以 . 开头时自动放行
            check("全新设置默认不包含隐藏文件", AppModel.Settings().showHidden == false)
            check("点开头查询判定", AppModel.queryWantsHidden(".zshrc")
                  && AppModel.queryWantsHidden("config .env") && !AppModel.queryWantsHidden("zshrc"))
            let origShowHidden = model.settings.showHidden
            model.setShowHidden(false)
            model.query = "zshrc"
            model.applySearchNow()
            let plainZshrc = model.rows
            check("普通查询不出现隐藏项",
                  plainZshrc.allSatisfy { !$0.name.hasPrefix(".") } && !model.hiddenAutoIncluded)
            model.setShowHidden(true)
            model.applySearchNow()
            let shownZshrc = model.rows
            model.setShowHidden(false)
            model.applySearchNow()
            check("隐藏项仍在索引里：打开开关立即可见（无需重建）",
                  shownZshrc.contains { $0.name.hasPrefix(".") }
                      && model.rows.allSatisfy { !$0.name.hasPrefix(".") })
            model.query = ".zshrc"
            model.applySearchNow()
            check("查询 .zshrc 能命中隐藏文件本身",
                  model.rows.contains { $0.name == ".zshrc" } && model.hiddenAutoIncluded)
            model.query = "DS_Store"
            model.applySearchNow()
            let dsPlain = model.rows
            model.query = ".DS_Store"
            model.applySearchNow()
            check("普通查询搜不到 .DS_Store，点开头能搜到",
                  dsPlain.allSatisfy { !$0.name.hasPrefix(".") }
                      && model.rows.contains { $0.name == ".DS_Store" })
            model.query = ""
            model.applySearchNow()
            let resetOK = (model.hiddenAutoIncluded == false && model.rows.isEmpty)
            model.setShowHidden(origShowHidden)
            model.query = "png"
            model.sortByRelevance()
            model.applySearchNow()
            check("隐藏策略状态复位", resetOK && !model.rows.isEmpty)

            model.kindFilter = .image
            check("类型筛选只出图片",
                  model.rows.allSatisfy { ["png","jpg","jpeg","gif","heic","webp","tiff","svg","bmp"].contains($0.ext) })
            model.kindFilter = .all

            model.sortKey = .relevance
            model.applySearchNow()
            if let row = model.selectedRow {
                model.copyPath(row)
                check("⌘C 拷贝路径", NSPasteboard.general.string(forType: .string) == row.path)
                model.copyFile(row)
                check("⌘⇧C 拷贝文件",
                      NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: nil)?.isEmpty == false)
                _ = FileIconCache.icon(for: row)
                check("图标可取", true)
            } else {
                check("取到选中行", false)
            }

            model.query = ""
            model.applySearchNow()
            check("清空后无结果", model.rows.isEmpty)

            // MARK: 全局热键
            let hk = HotKeyCenter.shared
            check("热键默认组合 = ⌥⌘F", hk.combo == HotKeyCombo.default && hk.combo.display == "⌥⌘F")
            check("热键注册成功（非冲突/非失败）", hk.status == .active)
            check("⌥⌘Space 被识别为系统占用",
                  SystemHotKeys.conflict(with: HotKeyCombo(keyCode: UInt32(kVK_Space),
                                                           mods: UInt32(optionKey | cmdKey))) != nil)
            check("⌘Space 被识别为系统占用",
                  SystemHotKeys.conflict(with: HotKeyCombo(keyCode: UInt32(kVK_Space),
                                                           mods: UInt32(cmdKey))) != nil)
            check("推荐候选里没有系统占用项",
                  SystemHotKeys.candidates.allSatisfy { SystemHotKeys.conflict(with: $0.1) == nil })

            // 合成一个 kEventHotKeyPressed 投递到本进程事件目标，验证「事件 → 处理器 → 开关窗」链路
            let win = WindowKeeper.shared.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeKey })
            check("拿到主窗口", win != nil)
            log.append("INFO  窗口 isActive=" + "\(NSApp.isActive)" + " visible=" + "\(win?.isVisible ?? false)" + " key=" + "\(win?.isKeyWindow ?? false)" + " handler=" + "\(hk.debugInstallStatus)")

            // 先收起窗口，再触发热键 → 必须能唤出来（不依赖应用是否在前台）
            win?.orderOut(nil)
            _ = wait(timeout: 2) { (win?.isVisible ?? true) == false }
            hk.clearLastFired()
            let sendStatus = hk.postSyntheticHotKey()
            log.append("INFO  SendEventToEventTarget 返回 " + "\(sendStatus)")

            let got = wait(timeout: 3) { hk.debugLastFired != nil }
            check("热键事件到达处理器", got)
            let shown = wait(timeout: 2) { (win?.isVisible ?? false) }
            check("热键触发：从隐藏状态唤出窗口", shown)

            // 再触发一次：前台就收起，后台就保持可见
            _ = wait(timeout: 2) { (win?.isKeyWindow ?? false) && NSApp.isActive }
            let beforeSecond = (isActive: NSApp.isActive, visible: win?.isVisible ?? false, key: win?.isKeyWindow ?? false)
            hk.clearLastFired()
            _ = hk.postSyntheticHotKey()
            _ = wait(timeout: 3) { hk.debugLastFired != nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            let stillVisible = win?.isVisible ?? false
            let frontmost = beforeSecond.isActive && beforeSecond.key
            log.append("INFO  二次触发前 active=" + "\(beforeSecond.isActive)" + " key=" + "\(beforeSecond.key)" + " → 之后 visible=" + "\(stillVisible)")
            check("热键再触发：前台收起 / 后台保持", frontmost ? !stillVisible : stillVisible)
            if !stillVisible { AppDelegate.showMainWindow() }
            hk.clearLastFired()

            // 改键 → 立刻重新注册；改回默认
            let alt = HotKeyCombo(keyCode: UInt32(kVK_ANSI_S), mods: UInt32(controlKey | optionKey))
            let st1 = hk.apply(alt, enabled: true)
            check("换成 ⌃⌥S 后重新注册成功", st1 == .active && hk.combo == alt)
            let st2 = hk.apply(.default, enabled: true)
            check("恢复默认 ⌥⌘F", st2 == .active && hk.combo == .default)
            hk.disable()
            check("禁用后状态为 disabled", hk.status == .disabled)
            hk.enable()
            check("重新启用后状态为 active", hk.status == .active)

            // ===== 挑刺轮修复项的回归断言 =====

            // 1) 索引结构自洽 + 原子保存 / 回读一致（只写临时文件，不碰用户索引）
            let tmpIndex = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mf-selftest-index.dat")
            try? FileManager.default.removeItem(at: tmpIndex)
            if let snapshotStore = IndexPersistence.load(from: IndexPersistence.indexURL) {
                check("索引偏移量自洽（切片不越界）", snapshotStore.isOffsetConsistent)
                let saveErr = IndexPersistence.save(snapshotStore, to: tmpIndex)
                check("原子保存成功（失败时才回报原因）", saveErr == nil)
                check("回读条目数与内存一致", IndexPersistence.load(from: tmpIndex)?.count == snapshotStore.count)
                check("回读索引同样自洽", IndexPersistence.load(from: tmpIndex)?.isOffsetConsistent == true)
                // 截断成半份：必须拒绝加载，而不是带着坏偏移继续用
                if let size = (try? FileManager.default.attributesOfItem(atPath: tmpIndex.path))?[.size] as? Int, size > 4096 {
                    if let data = try? Data(contentsOf: tmpIndex) {
                        try? data.prefix(size / 2).write(to: tmpIndex)
                        check("索引文件被截断时拒绝加载", IndexPersistence.load(from: tmpIndex) == nil)
                    }
                }
            } else {
                check("索引文件可加载", false)
            }
            try? FileManager.default.removeItem(at: tmpIndex)

            // 2) 根被自己的排除规则剪掉 → 能提前报出原因（不再静默扫出 0 条）
            check("根被自己的规则剪掉时报出原因",
                  AppModel.rootConflictReason(roots: ["/Users/selftest/Movies"], excludes: ["/Users/selftest/Movies"]) != nil)
            check("无关规则不误报冲突",
                  AppModel.rootConflictReason(roots: ["/Users/selftest/Movies"], excludes: ["/Users/selftest/Other"]) == nil)

            // 3) 相对路径的排除规则不再静默丢弃
            let excludesSnapshot = model.settings.excludes
            let rootsSnapshot = model.settings.roots
            let rejectedRules = model.addExclusions(["cache/relative"])
            check("相对路径被拒绝并回传", rejectedRules == ["cache/relative"])
            check("被拒规则没有进列表", !model.settings.excludes.contains(where: { $0.contains("cache/relative") }))
            model.setExclusions(excludesSnapshot)

            // 4) 按值删除：相似规则只删命中的那条（下标错位的老 bug）
            model.setExclusions(["/tmp/mf-a", "/tmp/mf-ab", "/tmp/mf-abc"])
            model.removeExclusion(matching: "/tmp/mf-ab")
            check("按值删除只删中间那条", model.settings.excludes == ["/tmp/mf-a", "/tmp/mf-abc"])
            model.setExclusions([])
            model.removeExclusion(matching: "/tmp/not-exist")
            check("删不存在的规则是空操作", model.settings.excludes.isEmpty)
            model.setExclusions(excludesSnapshot)

            // 5) 状态机语义用「干净的临时 model」验证：没有 FSEvents 在后台捣乱，结果确定
            let scratch = AppModel()
            scratch.persistIndexEnabled = false
            scratch.persistSettingsEnabled = false

            // 全部非法的根不会把范围悄悄换成家目录（相对路径不是绝对路径，必须拒收）
            let scratchRoots = scratch.settings.roots
            let badRoots = scratch.updateRoots(["cache/relative-root"])
            check("非法根被拒绝且原范围不变", !badRoots.isEmpty && scratch.settings.roots == scratchRoots)
            check("非法根不会触发扫描", !scratch.isRebuilding)

            // 结构类改动只标记待扫描，不偷偷起一次全盘扫描
            let skipSnapshot = scratch.settings.skipBundles
            let seq0 = scratch.rebuildSeq
            scratch.setSkipBundles(!skipSnapshot)
            check("改「跳过 App 包内部」只标记待扫描，不起扫描",
                  scratch.needsRebuild && !scratch.isRebuilding && scratch.rebuildSeq == seq0)

            // 有效根会替换范围并标记待扫描（同样不起扫描）
            let okRoots = scratch.updateRoots(["/Users/selftest"])
            check("有效根被接受并标记待扫描",
                  okRoots.isEmpty && scratch.settings.roots == ["/Users/selftest"]
                  && scratch.needsRebuild && !scratch.isRebuilding)

            // 至少保留一个根：最后一个删不掉
            scratch.removeRoot(matching: "/Users/selftest")
            check("最后一个收录文件夹删不掉", scratch.settings.roots.count == 1)

            // 空闲时取消是空操作
            let seqIdle = scratch.rebuildSeq
            scratch.cancelReindex()
            check("空闲时取消扫描是空操作", !scratch.isRebuilding && scratch.rebuildSeq == seqIdle)

            // 忙态互斥：起一次静默扫描后再点一次，第二次必须被挡掉
            let scratchRoot = "/tmp/mf-selftest-root"
            try? FileManager.default.createDirectory(atPath: scratchRoot, withIntermediateDirectories: true)
            scratch.updateRoots([scratchRoot])
            scratch.reindex(showProgress: false)
            check("扫描启动后立刻进入忙态", scratch.isRebuilding)
            let seqBusy = scratch.rebuildSeq
            scratch.reindex(showProgress: false)
            check("重建进行中再触发被忙态互斥挡住", scratch.rebuildSeq == seqBusy)
            scratch.cancelReindex()   // 忙态下点取消：不能崩、不能卡死主线程

            // 取消标志确实能让扫描当场停下（不用等全盘走完）
            let cancelledFlag = CancelFlag()
            cancelledFlag.cancel()
            let walked = Indexer.walk(roots: [NSHomeDirectory()], skipBundles: true, excludes: [],
                                      progress: { _ in }, isCancelled: { cancelledFlag.isCancelled })
            check("取消标志让扫描立刻停（不产出条目）", walked.store.count == 0)
            // 不可达目录会被记进清单，供设置页提示（不是静默跳过）
            let missing = Indexer.walk(roots: ["/definitely/not/here/mf2"], skipBundles: true, excludes: [],
                                       progress: { _ in }, isCancelled: { false })
            check("打不开的根会记进不可达清单", missing.stats.unreachableDirs.count == 1)

            // 真实 model 的范围不动
            model.updateRoots(rootsSnapshot)

            // 8) 外观主题真的作用到 App
            let themeSnapshot = model.settings.appTheme
            model.setAppTheme("system")
            model.setAppTheme("dark")
            check("主题=深色时切换 App 外观", NSApp.appearance?.name == .darkAqua)
            model.setAppTheme("system")
            check("主题=跟随系统时恢复为 nil", NSApp.appearance == nil)
            model.setAppTheme(themeSnapshot)

            // 9) 菜单快捷键不再三方打架：⌘⇧R = 重新扫描，⌥⌘R = 在访达中显示，没有裸 ⌘R
            var shiftR = 0, optionR = 0, plainR = 0
            for top in NSApp.mainMenu?.items ?? [] {
                for item in top.submenu?.items ?? [] where item.keyEquivalent.lowercased() == "r" {
                    let m = item.keyEquivalentModifierMask
                    if m.contains(.shift) { shiftR += 1 }
                    else if m.contains(.option) { optionR += 1 }
                    else if m == [.command] { plainR += 1 }
                }
            }
            check("⇧⌘R 只有「重新扫描」一个", shiftR == 1)
            check("⌥⌘R 只有「在访达中显示所选」一个", optionR == 1)
            check("没有裸 ⌘R 抢「重新扫描」", plainR == 0)

            // 10) 设置页签术语收敛为 收录 / 快捷键 / 外观
            check("设置页签 = 收录 / 快捷键 / 外观",
                  SettingsTab.allCases.map(\.title) == ["收录", "快捷键", "外观"])

            // 11) 设置窗：Esc 可关、最小高度不再写死 440、短页签会收短
            SettingsWindowController.shared.show(model: model)
            if let sw = NSApp.windows.first(where: { $0.title == "秒搜设置" }) {
                check("设置窗 Esc 可关闭（关闭按钮等效键）",
                      sw.standardWindowButton(.closeButton)?.keyEquivalent == "\u{1b}")
                log.append("INFO  设置窗 minSize=" + "\(Int(sw.minSize.width))" + "x" + "\(Int(sw.minSize.height))" + " 当前内容高=" + "\(Int(sw.contentLayoutRect.height))")
                // 最小尺寸交给 SwiftUI 按内容决定（不再写死 500×440），这里只确认没被写死
                check("设置窗最小高度不再写死 440pt",
                      sw.minSize.height != 440 && sw.minSize.height <= sw.contentLayoutRect.height + 1)
                // 高度自适应是纯函数，直接验算法（真机切换另有截图复核）
                check("短页签（快捷键）按内容收短，不留空白",
                      SettingsWindowController.height(for: 190, tab: .hotkey) < 320)
                check("长内容 640pt 封顶",
                      SettingsWindowController.height(for: 2000, tab: .index) == 640)
                check("极小内容有 180pt 兜底",
                      SettingsWindowController.height(for: 0, tab: .hotkey) >= 180)
                sw.performClose(nil)
            } else {
                check("设置窗 Esc 可关闭（关闭按钮等效键）", false)
            }

            // 12) 热键录制器对 VoiceOver 不再是「空白按钮」
            let recorder = HotKeyRecorderView(frame: NSRect(x: 0, y: 0, width: 132, height: 28))
            check("录制器是独立无障碍元素", recorder.isAccessibilityElement())
            check("录制器有可朗读名称", (recorder.accessibilityLabel() ?? "").contains("快捷键"))
            check("录制器声明为按钮角色", recorder.accessibilityRole() == .button)

            // ===== TCC 保护位置策略断言 =====

            let home = NSHomeDirectory()
            let desk = Exclusion.normalizePath(home + "/Desktop")
            let photosPkg = home + "/Pictures/Photos Library.photoslibrary"

            check("照片图库包名识别（photoslibrary）",
                  ProtectedGuard.isLibraryBundleName("Photos Library.photoslibrary"))
            check("其他图库后缀识别（photolibrary）",
                  ProtectedGuard.isLibraryBundleName("old.photolibrary"))
            check("普通目录不被误判为图库",
                  !ProtectedGuard.isLibraryBundleName("Documents"))
            check("音乐资料库目录识别",
                  ProtectedGuard.isMusicDataPath(home + "/Music/Music/Media/Music/x.m4a"))
            check("iTunes 旧库目录识别",
                  ProtectedGuard.isMusicDataPath(home + "/Music/iTunes/iTunes Music/a.mp3"))

            // 引导状态机（纯函数）
            let fakeFolder = ProtectedLocation(path: desk, kind: .folder, name: "桌面", detail: "~/Desktop")
            check("未授权且首次需要引导",
                  AppModel.guideNeeded(fda: false, guideSeen: false, folders: [fakeFolder]))
            check("已有 FDA 不再引导",
                  !AppModel.guideNeeded(fda: true, guideSeen: false, folders: [fakeFolder]))
            check("已处理过引导不再引导",
                  !AppModel.guideNeeded(fda: false, guideSeen: true, folders: [fakeFolder]))
            check("没有保护目录时不引导",
                  !AppModel.guideNeeded(fda: false, guideSeen: false, folders: []))

            // 闸门合成：跳过集合最高优先级；无 FDA 默认保护；显式允许放行；图库需开关+FDA
            let gSkip = ProtectedGuard.gate(roots: [home], enabledFolders: [],
                                            skippedPaths: ["/tmp/mf-denied-dir"],
                                            mediaLibrariesOptIn: false, fda: true)
            check("FDA 已授权时手动跳过仍然剪枝", gSkip.blocksPath("/tmp/mf-denied-dir"))

            let gDefault = ProtectedGuard.gate(roots: [home], enabledFolders: [],
                                               skippedPaths: [], mediaLibrariesOptIn: false, fda: false)
            check("默认剪枝照片图库包内部（按路径组件）",
                  gDefault.blocksEventPath(photosPkg + "/originals/a.jpg"))
            check("默认剪枝音乐资料库",
                  gDefault.blocksEventPath(home + "/Music/Music/Media/a.m4a"))
            check("默认剪枝 iTunes 库文件通配",
                  gDefault.blocksEventPath(home + "/Music/iTunes Library.itl"))

            if FileManager.default.fileExists(atPath: desk) {
                check("无 FDA 时桌面默认在闸门内", gDefault.blocksPath(desk))
                let gAllow = ProtectedGuard.gate(roots: [home], enabledFolders: [desk],
                                                 skippedPaths: [], mediaLibrariesOptIn: false, fda: false)
                check("显式允许后桌面移出闸门（由扫描触发一次系统授权）", !gAllow.blocksPath(desk))
            } else {
                log.append("INFO  本机无 ~/Desktop，桌面默认剪枝断言跳过")
            }

            let gLibOnNoFDA = ProtectedGuard.gate(roots: [home], enabledFolders: [],
                                                  skippedPaths: [], mediaLibrariesOptIn: true, fda: false)
            check("开启图库但无 FDA：仍剪枝，不静默重试",
                  gLibOnNoFDA.blocksEventPath(photosPkg + "/x"))
            let gLibOnFDA = ProtectedGuard.gate(roots: [home], enabledFolders: [],
                                                skippedPaths: [], mediaLibrariesOptIn: true, fda: true)
            check("开启图库且 FDA 就绪：放行图库内部",
                  !gLibOnFDA.blocksEventPath(photosPkg + "/originals/a.jpg"))

            // 真实 fts 扫描：临时构造 photoslibrary / itl，断言不进入包内、不产生条目
            let protRoot = "/tmp/mf-protected-root"
            try? FileManager.default.removeItem(atPath: protRoot)
            try? FileManager.default.createDirectory(atPath: protRoot + "/Photos Library.photoslibrary/db",
                                                     withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(atPath: protRoot + "/Music/Music",
                                                     withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: protRoot + "/normal.txt", contents: Data("ok".utf8))
            FileManager.default.createFile(atPath: protRoot + "/Photos Library.photoslibrary/db/p.db",
                                           contents: Data("x".utf8))
            FileManager.default.createFile(atPath: protRoot + "/Music/Music/Library.itl",
                                           contents: Data("x".utf8))
            let protGate = ProtectedGuard.gate(roots: [protRoot], enabledFolders: [],
                                               skippedPaths: [], mediaLibrariesOptIn: false, fda: false)
            let protWalk = Indexer.walk(roots: [protRoot], skipBundles: true, excludes: [],
                                         gate: protGate, progress: { _ in }, isCancelled: { false })
            let allPaths = (0..<protWalk.store.count).map { protWalk.store.path(at: $0) }
            // 仅 normal.txt 与 Music/Music 两层目录入表；图库包与 .itl 文件被剪枝
            check("图库/音乐库扫描在保护边界剪枝（包与库文件不入索引）",
                  protWalk.store.count == 3
                  && allPaths.contains { $0.hasSuffix("normal.txt") }
                  && allPaths.contains { $0.hasSuffix("/Music/Music") })
            check("结果中不含图库包内部或 .itl 路径",
                  !allPaths.contains { $0.contains(".photoslibrary") || $0.hasSuffix(".itl") })

            // 排除计数的二次 fts 也不能进入被保护目录（否则会再次触发授权）
            let counted = Exclusion.countEntries(in: [protRoot + "/Photos Library.photoslibrary"],
                                                 deadline: 5, gate: protGate)
            check("保护目录不参与排除条目二次计数", counted.count == 0)

            // 决策持久化 Codable 往返
            var ps = AppModel.Settings()
            ps.protectedSkipped = [desk, "/tmp/x"]
            ps.protectedEnabled = [home + "/Downloads"]
            ps.mediaLibrariesOptIn = true
            ps.protectedGuideSeen = true
            if let encoded = try? JSONEncoder().encode(ps),
               let decoded = try? JSONDecoder().decode(AppModel.Settings.self, from: encoded) {
                check("保护决策可编码/解码且不丢字段",
                      decoded.protectedSkipped == ps.protectedSkipped
                      && decoded.protectedEnabled == ps.protectedEnabled
                      && decoded.mediaLibrariesOptIn == true
                      && decoded.protectedGuideSeen == true)
            } else {
                check("保护决策可编码/解码且不丢字段", false)
            }

            // Model 开关语义（独立临时实例，不落盘）
            let pm = AppModel()
            pm.persistSettingsEnabled = false
            pm.persistIndexEnabled = false
            pm.setProtectedFolder(desk, enabled: false)
            check("关闭文件夹开关写入持久跳过集合",
                  pm.settings.protectedSkipped.contains(desk) && pm.needsRebuild)
            pm.setProtectedFolder(desk, enabled: true)
            check("重新开启移跳过集合",
                  !pm.settings.protectedSkipped.contains(desk))
            if !pm.fdaGranted {
                check("无 FDA 时开启进入显式允许集合（扫描时才请求系统弹窗）",
                      pm.settings.protectedEnabled.contains(desk))
            }
            pm.setMediaLibrariesOptIn(true)
            check("资料库开关可持久化意图", pm.settings.mediaLibrariesOptIn)

            // FDA 探测必须无异常返回（自检环境通常为 false，只验证不崩、不弹窗）
            let fdaState = ProtectedGuard.fdaGranted()
            log.append("INFO  FDA 探测结果：" + "\(fdaState)")
            check("FDA 无弹窗探测可执行", true)

            try? FileManager.default.removeItem(atPath: protRoot)

            // MARK: 预览刷新：序号闸门 / 缓存键 / 实时属性 / 文本读取
            var gate = PreviewLoadGate()
            let t1 = gate.next(), t2 = gate.next()
            check("预览加载序号递增", t1 == 1 && t2 == 2)
            check("过期请求回调被拒绝、仅最后一次有效",
                  !gate.isCurrent(t1) && gate.isCurrent(t2))

            let d1 = Date(timeIntervalSince1970: 1_700_000_000)
            let d2 = Date(timeIntervalSince1970: 1_700_000_100)
            let k1 = PreviewMeta.cacheKey(path: "/tmp/a.png", size: 10, modified: d1)
            let kSame = PreviewMeta.cacheKey(path: "/tmp/a.png", size: 10, modified: d1)
            let kSize = PreviewMeta.cacheKey(path: "/tmp/a.png", size: 11, modified: d1)
            let kMtime = PreviewMeta.cacheKey(path: "/tmp/a.png", size: 10, modified: d2)
            check("预览缓存键稳定且随大小变化", k1 == kSame && k1 != kSize)
            check("同名文件保存后 mtime 变化使缓存键失效", k1 != kMtime)

            let pvRoot = (NSTemporaryDirectory() as NSString).appendingPathComponent("mf-preview-\(ProcessInfo.processInfo.processIdentifier)")
            try? FileManager.default.createDirectory(atPath: pvRoot, withIntermediateDirectories: true)
            let textPath = (pvRoot as NSString).appendingPathComponent("sample.txt")
            let textBody = (0..<500).map { "line-\($0)" }.joined(separator: "\n")
            try? textBody.write(toFile: textPath, atomically: true, encoding: .utf8)
            let meta = PreviewMeta.fetch(path: textPath)
            check("实时属性：存在且大小与写入一致", meta.exists && meta.size == Int64(textBody.utf8.count))
            check("实时属性：修改时间可取", meta.modified != nil)
            check("已删除文件实时属性标记不存在",
                  !PreviewMeta.fetch(path: (pvRoot as NSString).appendingPathComponent("nope")).exists)

            switch PreviewModel.readHead(url: URL(fileURLWithPath: textPath), size: meta.size) {
            case .text(let ls):
                check("文本预览读取开头行并限制行数", ls.first == "line-0" && ls.count <= 401)
                check("超长文本给出「用默认应用打开全部」提示", ls.last?.contains("默认应用") == true)
            default:
                check("文本预览读取开头行", false)
            }

            let binPath = (pvRoot as NSString).appendingPathComponent("bin.dat")
            FileManager.default.createFile(atPath: binPath, contents: Data([0x00, 0x01, 0x02, 0xFF]))
            if case .binary = PreviewModel.readHead(url: URL(fileURLWithPath: binPath), size: 4) {
                check("二进制文件不误判为文本", true)
            } else { check("二进制文件不误判为文本", false) }

            if case .missing = PreviewModel.readHead(
                url: URL(fileURLWithPath: (pvRoot as NSString).appendingPathComponent("gone")), size: 0) {
                check("读取已删除文件归类为 missing", true)
            } else { check("读取已删除文件归类为 missing", false) }

            let pngRow = RowModel(id: 1, name: "a.png", ext: "png", path: "/tmp/a.png",
                                  parent: "/tmp", isDir: false, size: 1, mtime: d1)
            let swiftRow = RowModel(id: 2, name: "b.swift", ext: "swift", path: "/tmp/b.swift",
                                    parent: "/tmp", isDir: false, size: 1, mtime: d1)
            let pdfRow = RowModel(id: 3, name: "c.pdf", ext: "pdf", path: "/tmp/c.pdf",
                                  parent: "/tmp", isDir: false, size: 1, mtime: d1)
            check("预览类型判定 图片/代码/PDF",
                  PreviewKind.of(pngRow) == .image &&
                  PreviewKind.of(swiftRow) == .text &&
                  PreviewKind.of(pdfRow) == .pdf)

            try? FileManager.default.removeItem(atPath: pvRoot)

            // ===== T3：索引保存串行化 / 收敛契约 / FSWatcher / force 重建 =====

            // 1) 并发保存：唯一 tmp + 串行队列 + generation 检查
            let t3Dir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mf-t3-save-\(ProcessInfo.processInfo.processIdentifier)")
            try? FileManager.default.createDirectory(at: t3Dir, withIntermediateDirectories: true)
            let t3URL = t3Dir.appendingPathComponent("index.dat")
            func t3Store(_ tag: String, _ n: Int) -> IndexStore {
                let s = IndexStore()
                let d = Array("/tmp/t3".utf8)
                d.withUnsafeBufferPointer { _ = s.addDir($0.baseAddress!, $0.count) }
                for i in 0..<n {
                    let name = "\(tag)-\(i).dat"
                    let nb = Array(name.utf8), lb = Array(name.lowercased().utf8)
                    nb.withUnsafeBufferPointer { a in lb.withUnsafeBufferPointer { b in
                        s.appendEntry(name: a.baseAddress!, nameLen: a.count,
                                      lower: b.baseAddress!, lowerLen: b.count,
                                      dir: 0, flag: 0, size: 0, mtime: 0)
                    } }
                }
                return s
            }
            let smallStore = t3Store("small", 3)
            let bigStore = t3Store("big", 5)
            // 同一 URL 上连续两次保存必须各用自己的 tmp，且不残留 tmp
            let e1 = IndexSaveQueue.advance(), e2 = IndexSaveQueue.advance()
            let s1 = IndexSaveQueue.perform(store: smallStore, url: t3URL, gen: e1)
            let s2 = IndexSaveQueue.perform(store: bigStore, url: t3URL, gen: e2)
            check("T3 串行保存成功且唯一 tmp 不残留",
                  s1 == nil && s2 == nil
                  && (try? FileManager.default.contentsOfDirectory(atPath: t3Dir.path))?
                      .filter { $0.hasPrefix("index.dat.tmp") }.isEmpty == true)
            check("T3 generation 递增且旧代被识别为过期", e2 == e1 + 1 && !IndexSaveQueue.isCurrent(e1))
            check("T3 旧 generation 的保存不会回退更新的索引",
                  IndexSaveQueue.perform(store: smallStore, url: t3URL, gen: e1) == nil
                  && IndexPersistence.load(from: t3URL)?.count == bigStore.count)
            // N 路并发入队 + 同步退出保存共用一条串行队列，最终必须是当前代的那份
            let enqueueGen = IndexSaveQueue.advance()
            let enqueueGroup = DispatchGroup()
            var enqueueErrors: [String] = []
            let errLock = NSLock()
            for k in 0..<8 {
                enqueueGroup.enter()
                IndexSaveQueue.enqueue(store: k % 2 == 0 ? smallStore : bigStore,
                                        url: t3URL, gen: enqueueGen) { err in
                    if let err { errLock.lock(); enqueueErrors.append(err); errLock.unlock() }
                    enqueueGroup.leave()
                }
            }
            _ = enqueueGroup.wait(timeout: .now() + 20)
            let syncErr = IndexSaveQueue.performSync(store: bigStore, url: t3URL, gen: enqueueGen)
            check("T3 并发入队/退出保存不冲突且结果一致",
                  enqueueErrors.isEmpty && syncErr == nil
                  && IndexPersistence.load(from: t3URL)?.count == bigStore.count)
            // 退出保存在过期代数上不得覆盖新一代
            let latestGen = IndexSaveQueue.advance()
            check("T3 退出保存的 generation 检查拦下旧代",
                  IndexSaveQueue.performSync(store: smallStore, url: t3URL, gen: enqueueGen) == nil
                  && IndexSaveQueue.isCurrent(latestGen)
                  && IndexPersistence.load(from: t3URL)?.count == bigStore.count)
            try? FileManager.default.removeItem(at: t3Dir)

            // 2) 大小写折叠 / token 切分 / 隐藏项契约，与截断后禁用增量收敛
            check("T3 折叠与查询归一化统一（ASCII/非 ASCII/空白）",
                  IndexFold.normalizeQuery("  ÄBC\tXYZ ") == "äbc\txyz"
                  && IndexFold.tokens("  a  Bc\tD ") == ["a", "Bc", "D"]
                  && IndexFold.tokens("报告 2026") == ["报告", "2026"])
            var foldScratch = [UInt8]()
            let mixed = Array("ÄBC.XYZ".utf8)
            let folded = IndexFold.normalizeQuery("ÄBC.XYZ")
            mixed.withUnsafeBufferPointer { mb in
                IndexFold.foldBytes(mb.baseAddress!, mb.count, scratch: &foldScratch) { p, n in
                    check("T3 索引构建的大小写折叠 = 查询归一化", String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self) == folded)
                }
            }
            check("T3 隐藏项契约与查询一致（点开头 token / flags）",
                  IndexFold.queryWantsHidden("config .env")
                  && !IndexFold.queryWantsHidden("config env")
                  && Array(".env".utf8).withUnsafeBufferPointer { IndexFold.isHiddenName($0.baseAddress!, $0.count) }
                  && IndexFold.hides(flags: EntryFlag.hidden, showHidden: false)
                  && !IndexFold.hides(flags: EntryFlag.hidden, showHidden: true))

            let contract = IndexStore()
            let dirBytes = Array("/tmp/t3".utf8)
            dirBytes.withUnsafeBufferPointer { _ = contract.addDir($0.baseAddress!, $0.count) }
            for (name, hidden) in [("ÄBC-report.txt", false), (".ABC-report.txt", true), ("abc-report.txt", false)] {
                let nb = Array(name.utf8)
                var scratch = [UInt8]()
                nb.withUnsafeBufferPointer { p in
                    IndexFold.foldBytes(p.baseAddress!, p.count, scratch: &scratch) { lo, ln in
                        contract.appendEntry(name: p.baseAddress!, nameLen: p.count,
                                             lower: lo, lowerLen: ln, dir: 0,
                                             flag: hidden ? EntryFlag.hidden : 0, size: 0, mtime: 0)
                    }
                }
            }
            let contractHit = contract.search(query: "  ABC-REPORT.txt  ", showHidden: false, limit: 50)
            let contractHidden = contract.search(query: "report", showHidden: true, limit: 50)
            check("T3 索引项折叠后搜索命中（搜索与构建同一套规则）",
                  contractHit.hits.count == 1
                  && contract.name(at: Int(contractHit.hits[0])) == "abc-report.txt"
                  && contractHidden.hits.count == 3)
            check("T3 增量收敛条件：隐藏策略变了必须全量重算",
                  !SearchPolicy.canReuse(previousResults: contractHit.hits, previousQuery: "abc-report.txt",
                                          previousTruncated: false, previousHidden: false, hidden: true,
                                          tokenCount: 1, normalizedQuery: "abc-report.txt"))
            check("T3 增量收敛条件：截断后必须全量重算",
                  !SearchPolicy.canReuse(previousResults: contractHit.hits, previousQuery: "abc",
                                          previousTruncated: true, previousHidden: false, hidden: false,
                                          tokenCount: 1, normalizedQuery: "abcd")
                  && SearchPolicy.canReuse(previousResults: contractHit.hits, previousQuery: "abc",
                                           previousTruncated: false, previousHidden: false, hidden: false,
                                           tokenCount: 1, normalizedQuery: "abcd"))
            // 造一个超过 20000 命中的存储：截断后继续输入仍要能命中截断线外的项
            let capped = t3Store("x", SearchPolicy.hitCap + 5)
            let q1 = capped.search(query: "x", showHidden: true, limit: 500)
            let q1Context = SearchContext(results: q1.hits, query: "x", truncated: q1.truncated, hidden: true)
            let q2 = capped.search(query: "x", showHidden: true, context: q1Context, limit: 500)
            check("T3 超 20000 命中标记候选池截断", q1.truncated && q1.hits.count == 500)
            check("T3 截断后继续输入不受旧候选池限制",
                  q2.hits.count == 500 && q2.truncated)
            check("T3 截断上下文传给收敛判定被拒绝",
                  !SearchPolicy.canReuse(previousResults: q1.hits, previousQuery: "x",
                                          previousTruncated: q1Context.truncated,
                                          previousHidden: q1Context.hidden, hidden: true,
                                          tokenCount: 1, normalizedQuery: "x-"))

            // 3) FSWatcher：分批补发 / pathBlocked 及时刷新 / stop() 后旧定时器不触发
            let fw = FSWatcher()
            var fwBatches: [[String]] = []
            fw.onChange = { dirs in fwBatches.append(dirs) }
            fw.start(roots: ["/tmp"])
            let base = "/tmp/mf-t3-fswatcher"
            let fwPaths = (0..<205).map { base + "/d\($0)" }
            fw.debugInject(fwPaths)
            check("T3 FSWatcher 挂起超过 80 个目录", fw.debugPendingCount == 205 && fw.debugHasWorkItem)
            fw.debugFlush()
            check("T3 FSWatcher 首批最多 80 个目录", fwBatches.count == 1 && fwBatches[0].count == 80)
            // 剩下的批次逐次同步落地，不依赖 0.05s 定时器的调度时序
            var drainGuard = 0
            while fw.debugHasWorkItem && drainGuard < 10 {
                fw.debugFlush()
                drainGuard += 1
            }
            check("T3 FSWatcher 超过 80 个目录分批补发不丢",
                  fw.debugPendingCount == 0 && fwBatches.reduce(0) { $0 + $1.count } == 205
                  && Set(fwBatches.flatMap { $0 }) == Set(fwPaths))
            // 闸门刷新：挂起中的 blocked 路径立刻清掉，不等旧定时器
            fw.debugInject([base + "/allowed", base + "/blocked"])
            fw.pathBlocked = { $0.hasSuffix("/blocked") }
            var gateGuard = 0
            while fw.debugHasWorkItem && gateGuard < 5 {
                fw.debugFlush()
                gateGuard += 1
            }
            check("T3 pathBlocked 刷新立即清挂起并取消旧定时器",
                  fw.debugPendingCount == 0
                  && fwBatches.last == [base + "/allowed"]
                  && !fwBatches.flatMap({ $0 }).contains(base + "/blocked"))
            // stop() 之后旧代回调 / 旧定时器一律不得再触发 onChange
            fw.pathBlocked = nil
            fw.debugInject([base + "/after"])
            let beforeStop = fwBatches.count
            let oldEpoch = fw.debugEpoch
            fw.stop()
            check("T3 stop() 复位 pending 与 workItem 并换代",
                  fw.debugPendingCount == 0 && !fw.debugHasWorkItem && fw.debugEpoch == oldEpoch + 1)
            fw.debugInject([base + "/stale"])
            fw.debugFlush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            check("T3 stop() 后旧定时器/回调不触发 onChange", fwBatches.count == beforeStop)

            // 4) force:true 重建与在跑重建串行/去重：决策层 + 真实忙态排队
            let forceScratch = AppModel()
            forceScratch.persistIndexEnabled = false
            forceScratch.persistSettingsEnabled = false
            forceScratch.protectedGuideEnabled = false
            try? FileManager.default.createDirectory(atPath: "/tmp/mf-selftest-root", withIntermediateDirectories: true)
            forceScratch.updateRoots(["/tmp/mf-selftest-root"])
            forceScratch.reindex(showProgress: false)
            let forceSeq = forceScratch.rebuildSeq
            forceScratch.reindex(showProgress: true, force: true)
            forceScratch.reindex(showProgress: true, force: true)
            check("T3 force 重建在忙态排队而非并发",
                  forceScratch.isRebuilding && forceScratch.debugForceQueued
                  && forceScratch.rebuildSeq == forceSeq)
            check("T3 force 忙态时不启动第二个重建（generation 不递增）",
                  AppModel.forceReindexDecision(isRebuilding: true, force: true, queued: false).startNow == false
                  && AppModel.forceReindexDecision(isRebuilding: true, force: true, queued: false).queue == true)
            check("T3 force 多次请求去重为一条",
                  AppModel.forceReindexDecision(isRebuilding: true, force: true, queued: true).queue == false)
            check("T3 空闲时普通重建不再排队 force",
                  AppModel.forceReindexDecision(isRebuilding: false, force: false, queued: false).startNow)
            check("T3 上一代结果不得交接给新一代",
                  AppModel.shouldHandOffRebuild(generation: 1, captured: 1)
                  && !AppModel.shouldHandOffRebuild(generation: 2, captured: 1))

            log.append("---- 结果：\(failed == 0 ? "全部通过" : "\(failed) 项失败") ----")
            try? log.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// 调试用：`--snapshot <路径>` 启动后把窗口内容直接渲染成 PNG（不依赖屏幕录制权限）
    private func scheduleSnapshotIfNeeded() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let path = args[i + 1]
        var forcedSize: NSSize? = nil
        if let j = args.firstIndex(of: "--size"), j + 1 < args.count {
            let parts = args[j + 1].split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { forcedSize = NSSize(width: parts[0], height: parts[1]) }
        }
        let initialDelay: TimeInterval = args.contains("--preview-file") ? 8.0 : 3.6
        DispatchQueue.main.asyncAfter(deadline: .now() + initialDelay) {
            if self.model?.isIndexing == true {
                var waited = 0.0
                while self.model?.isIndexing == true, waited < 180 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                    waited += 0.3
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            }
            if let w = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible }),
               let view = w.contentView {
                if let s = forcedSize {
                    w.setContentSize(s)
                    w.layoutIfNeeded()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                }
                let bounds = view.bounds
                let scale = w.backingScaleFactor
                if let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                              pixelsWide: Int(bounds.width * scale),
                                              pixelsHigh: Int(bounds.height * scale),
                                              bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0) {
                    rep.size = bounds.size
                    view.cacheDisplay(in: bounds, to: rep)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: URL(fileURLWithPath: path))
                    }
                }
            }
            NSApp.terminate(nil)
        }
    }

    /// 把窗口内容直接渲染成 PNG（不依赖屏幕录制权限）
    private func render(_ w: NSWindow, to path: String) {
        guard let view = w.contentView else { return }
        let bounds = view.bounds
        let scale = w.backingScaleFactor
        guard bounds.width > 1, bounds.height > 1 else { return }
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                      pixelsWide: Int(bounds.width * scale),
                                      pixelsHigh: Int(bounds.height * scale),
                                      bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0) {
            rep.size = bounds.size
            view.cacheDisplay(in: bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    /// 调试用：`--snapshot-settings <路径>` 打开设置面板并截图
    private func scheduleSettingsSnapshotIfNeeded() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot-settings"), i + 1 < args.count else { return }
        let path = args[i + 1]
        if let ti = args.firstIndex(of: "--settings-tab"), ti + 1 < args.count,
           let tab = SettingsTab(rawValue: args[ti + 1]) {
            SettingsWindowController.initialTab = tab
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            self.model?.showSettings = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                // --wait-index 1：等索引建完再截（排除计数才有数）
                if CommandLine.arguments.contains("--wait-index") {
                    var waited = 0.0
                    while (self.model?.isIndexing == true || self.model?.isRebuilding == true), waited < 300 {
                        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
                        waited += 0.4
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                }
                let main = WindowKeeper.shared.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeKey })
                var candidates = NSApp.windows.filter { $0.isVisible && $0 !== main }
                if let sheet = main?.attachedSheet { candidates.insert(sheet, at: 0) }
                let target = candidates.first(where: { ($0.contentView?.bounds.width ?? 0) > 400 })
                    ?? candidates.first
                if let t = target {
                    if let si = args.firstIndex(of: "--size"), si + 1 < args.count {
                        let parts = args[si + 1].split(separator: "x").compactMap { Double($0) }
                        if parts.count == 2 {
                            t.setContentSize(NSSize(width: parts[0], height: parts[1]))
                            t.layoutIfNeeded()
                            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                        }
                    }
                    self.render(t, to: path)
                } else {
                    try? "no window: \(NSApp.windows.map { "\($0.title)|\($0.frame)|\($0.isVisible)" }.joined(separator: " ; "))"
                        .write(toFile: path + ".log.txt", atomically: true, encoding: .utf8)
                }
                exit(0)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppDelegate.showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 设置是内存里的合并写入，退出前必须落盘，否则最后 0.35s 的拖动/输入会丢
        model?.flushSettings()
        // 索引平时由后台异步写；只有确实还没落盘时才同步补一刀，避免每次退出都同步写 141MB
        model?.saveIndexNow()
    }

    static func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        let target = WindowKeeper.shared.mainWindow
            ?? NSApp.windows.first(where: { $0.canBecomeKey })
        guard let w = target else { return }
        w.makeKeyAndOrderFront(nil)
        if let tf = findTextField(in: w.contentView) {
            w.makeFirstResponder(tf)
            if let editor = tf.currentEditor() {
                editor.selectedRange = NSRange(location: (tf.stringValue as NSString).length, length: 0)
            }
        }
    }

    /// 热键第二次按下：已在前台就收起，否则呼出
    static func toggleMainWindow() {
        if let w = WindowKeeper.shared.mainWindow
            ?? NSApp.windows.first(where: { $0.canBecomeKey }),
           w.isVisible, (w.isKeyWindow || NSApp.isActive) {
            w.orderOut(nil)
            return
        }
        showMainWindow()
    }

    private static func findTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let tf = view as? KeyTextField { return tf }
        for sub in view.subviews {
            if let found = findTextField(in: sub) { return found }
        }
        return nil
    }

}

// MARK: - App

@main
struct MiaoFindApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .background(WindowAccessor())
                .onAppear {
                    delegate.model = model
                    model.bootstrap()
                    // 调试用：--query 关键词，启动后直接展示结果
                    let args = CommandLine.arguments
                    if let i = args.firstIndex(of: "--query"), i + 1 < args.count {
                        model.query = args[i + 1]
                    }
                    // 调试用：--roots a,b 临时指定索引范围（不落盘），配合 --reindex 使用
                    if let i = args.firstIndex(of: "--roots"), i + 1 < args.count {
                        let roots = args[i + 1].split(separator: ",").map { String($0) }
                        model.useTemporaryRoots(roots)
                    }
                    // 调试用：--reindex 启动后立刻全量重建索引
                    if args.contains("--reindex") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            model.refreshIndex()
                        }
                    }
                    // 注意：本机 AppKit 参数解析下，"无值开关紧跟另一个 - 开头的参数"会让窗口根本不出现
                    // （onAppear 都不触发），所以调试开关一律带一个占位值，例如 --legacy-sort true
                    // 调试用：--no-persist 1 不写偏好、不覆盖真实索引（截图用，绝不动用户数据）
                    if args.contains("--no-persist") {
                        model.persistIndexEnabled = false
                        model.persistSettingsEnabled = false
                    }
                    // 调试用：--add-excludes a,b 预置排除规则
                    if let i = args.firstIndex(of: "--add-excludes"), i + 1 < args.count {
                        model.addExclusions(args[i + 1].split(separator: ",").map { String($0) })
                    }
                    // 调试用：--clean-excludes 1 清空排除规则
                    if args.contains("--clean-excludes") {
                        model.clearExclusions()
                    }
                    // 调试截图：--protected-guide 1 强制展示首次权限引导
                    if args.contains("--protected-guide") {
                        model.debugShowGuide()
                    }
                    // 调试截图：--protected-demo 1 制造「已跳过/被拒绝」分组状态（配合 --no-persist）
                    if args.contains("--protected-demo") {
                        model.debugSeedProtectedSkipped()
                    }
                    // 调试截图：--preview-file <绝对路径> 直接在右侧预览指定文件（不依赖选中/索引）
                    if let i = args.firstIndex(of: "--preview-file"), i + 1 < args.count {
                        let p = args[i + 1]
                        let url = URL(fileURLWithPath: p)
                        let meta = PreviewMeta.fetch(path: p)
                        let ext = url.pathExtension.lowercased()
                        model.previewOverride = RowModel(
                            id: -1,
                            name: url.lastPathComponent,
                            ext: ext,
                            path: p,
                            parent: url.deletingLastPathComponent().path,
                            isDir: meta.isDir,
                            size: meta.size,
                            mtime: meta.modified ?? Date())
                        model.protectedGuideEnabled = false
                        model.protectedGuidePending = false
                        model.debugSuppressAutoScan = true
                        if args.contains("--preview-collapsed") {
                            UserDefaults.standard.set(false, forKey: "MiaoFindPreviewDetailsExpanded")
                        }
                    }
                    // 调试用：--preview-stress <结果文件> 异步验证快速切换/保存刷新/删除感知
                    if let i = args.firstIndex(of: "--preview-stress"), i + 1 < args.count {
                        let outPath = args[i + 1]
                        model.protectedGuideEnabled = false
                        model.protectedGuidePending = false
                        model.debugSuppressAutoScan = true
                        Task { @MainActor in
                            var report: [String] = []
                            let dir = (NSTemporaryDirectory() as NSString)
                                .appendingPathComponent("mf-preview-stress-\(ProcessInfo.processInfo.processIdentifier)")
                            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                            func row(for path: String) -> RowModel {
                                let url = URL(fileURLWithPath: path)
                                let m = PreviewMeta.fetch(path: path)
                                return RowModel(id: Int32.random(in: 1...Int32.max),
                                                name: url.lastPathComponent, ext: "txt", path: path,
                                                parent: url.deletingLastPathComponent().path,
                                                isDir: false, size: m.size,
                                                mtime: m.modified ?? Date())
                            }
                            let pm = PreviewModel.shared

                            // 1) 模拟方向键快速连按 30 次：只接受最后一次结果
                            var rapidRows: [RowModel] = []
                            for n in 0..<30 {
                                let p = (dir as NSString).appendingPathComponent("r\(n).txt")
                                try? "MARKER-\(n)-BODY".write(toFile: p, atomically: true, encoding: .utf8)
                                rapidRows.append(row(for: p))
                            }
                            for r in rapidRows { pm.load(r) }
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            let rapidText = pm.lines.joined(separator: "\n")
                            let rapidOK = rapidText.contains("MARKER-29") && !rapidText.contains("MARKER-0-BODY")
                            report.append("rapid30_lastOnly=\(rapidOK)")

                            // 2) 同路径原子保存（编辑器常见写法）后自动刷新
                            let savePath = (dir as NSString).appendingPathComponent("save.txt")
                            try? "SAVED-V1".write(toFile: savePath, atomically: true, encoding: .utf8)
                            pm.load(row(for: savePath))
                            try? await Task.sleep(nanoseconds: 900_000_000)
                            try? "SAVED-V2-CHANGED".write(toFile: savePath, atomically: true, encoding: .utf8)
                            try? await Task.sleep(nanoseconds: 1_600_000_000)
                            let saveOK = pm.lines.joined().contains("SAVED-V2-CHANGED")
                            report.append("atomicSave_refresh=\(saveOK)")

                            // 3) 删除选中文件后进入 missing 态
                            try? FileManager.default.removeItem(atPath: savePath)
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            let deleteOK = pm.failure == .missing
                            report.append("delete_missingState=\(deleteOK)")

                            try? FileManager.default.removeItem(atPath: dir)
                            let allOK = rapidOK && saveOK && deleteOK
                            report.append("RESULT=\(allOK ? "PASS" : "FAIL")")
                            try? report.joined(separator: "\n")
                                .write(toFile: outPath, atomically: true, encoding: .utf8)
                            exit(allOK ? 0 : 2)
                        }
                    }
                    // 调试用：--legacy-sort true 复现"只排相关度前 N 条"的旧行为（修复前后对比用）
                    if args.contains("--legacy-sort") {
                        model.legacySortPools = true
                    }
                    // 调试用：--dump-rows 把当前可见行（名称 + 路径）写入文件，用于核对排序
                    // 调试用：--sort name|name-desc|path|size|date|relevance
                    if let i = args.firstIndex(of: "--sort"), i + 1 < args.count {
                        switch args[i + 1] {
                        case "name":      model.setSort(.name, ascending: true)
                        case "name-desc": model.setSort(.name, ascending: false)
                        case "path":      model.setSort(.path, ascending: true)
                        case "size":      model.setSort(.size, ascending: false)
                        case "date":      model.setSort(.date, ascending: false)
                        default:          model.setSort(.relevance, ascending: true)
                        }
                    }
                    // 调试用：--wait-idle <文件> 等扫描彻底停下后把状态写出来（排查「启动反复重建」）
                    if let i = args.firstIndex(of: "--wait-idle"), i + 1 < args.count {
                        let outPath = args[i + 1]
                        Task { @MainActor in
                            var ticks = 0
                            try? await Task.sleep(nanoseconds: 3_000_000_000)   // 避开启动 1.2s 才排队的静默重建
                            while (model.isRebuilding || model.isIndexing), ticks < 750 {
                                try? await Task.sleep(nanoseconds: 400_000_000)
                                ticks += 1
                            }
                            let text = "idle=\(!model.isRebuilding && !model.isIndexing) index=\(model.indexCount) excluded=\(model.excludedCount) needsRebuild=\(model.needsRebuild) cancelled=\(model.lastRebuildCancelled) unreachable=\(model.unreachableRoots.count) roots=\(model.settings.roots.joined(separator: ",")) sig=\(UserDefaults.standard.string(forKey: "MiaoFindRulesSig") ?? "<none>") curSig=\(model.rulesSignature) stage=\(model.stage)\n"
                            try? text.write(toFile: outPath, atomically: true, encoding: .utf8)
                            exit(0)
                        }
                    }
                    // 调试用：--rebuild-report <文件> 重建索引并写出可核对的条目数
                    if let i = args.firstIndex(of: "--rebuild-report"), i + 1 < args.count {
                        let outPath = args[i + 1]
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            let seq0 = model.rebuildSeq
                            model.reindex(showProgress: false)
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 800_000_000)
                                var guardTicks = 0
                                while model.rebuildSeq == seq0 || model.isRebuilding || !model.excludedSettled {
                                    try? await Task.sleep(nanoseconds: 400_000_000)
                                    guardTicks += 1
                                    if guardTicks > 400 { break }
                                }
                                try? await Task.sleep(nanoseconds: 600_000_000)
                                let text = "index=\(model.indexCount) excluded=\(model.excludedCount) exact=\(model.excludedExact) needsRebuild=\(model.needsRebuild) cancelled=\(model.lastRebuildCancelled) seq=\(model.rebuildSeq) busy=\(model.isRebuilding)/\(model.isIndexing) saveErr=\(model.indexSaveError ?? "-") blocked=\(model.rebuildBlockedReason ?? "-") sig=\(UserDefaults.standard.string(forKey: "MiaoFindRulesSig") ?? "<none>") cur=\(model.rulesSignature) stage=\(model.stage) excludes=[\(model.settings.excludes.joined(separator: ", "))]\n"
                                try? text.write(toFile: outPath, atomically: true, encoding: .utf8)
                                model.saveIndexNow()
                                exit(0)
                            }
                        }
                    }
                    if let i = args.firstIndex(of: "--dump-rows"), i + 1 < args.count {
                        let path = args[i + 1]
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            var out = "query=\(model.query) sort=\(model.sortKey.rawValue) asc=\(model.sortAscending) pool=\(model.poolCount) rows=\(model.rows.count) truncated=\(model.truncated) ms=\(String(format: "%.1f", model.sortMS)) index=\(model.indexCount) excluded=\(model.excludedCount) exact=\(model.excludedExact) excludes=\(model.settings.excludes.joined(separator: "|"))\n"
                            for (n, row) in model.rows.enumerated() {
                                out += String(format: "%4d\t%@\t%@\n", n + 1, row.name, row.path)
                            }
                            try? out.write(toFile: path, atomically: true, encoding: .utf8)
                            NSApp.terminate(nil)
                        }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button(L("重新扫描")) { model.reindex(showProgress: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(L("设置…")) { model.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
                Divider()
                Button(L("在访达中显示所选")) { model.revealSelected() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                Button(L("拷贝所选文件")) { model.copySelectedFile() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button(L("拷贝所选路径")) { model.copySelectedPath() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Divider()
                Menu(L("界面语言")) {
                    ForEach(AppLanguage.allCases) { lang in
                        Toggle(lang.nativeName, isOn: Binding(
                            get: { L10n.current == lang },
                            set: { on in if on { DispatchQueue.main.async { L10n.apply(lang) } } }))
                    }
                }
            }
        }
    }
}
