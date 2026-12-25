import Foundation
import CoreServices

/// 目录级 FSEvents 监听：把变更目录攒起来，防抖后交给上层做局部重扫
final class FSWatcher {

    private var stream: FSEventStreamRef?
    private var pending = Set<String>()
    private let lock = NSLock()
    private var workItem: DispatchWorkItem?
    private let queue = DispatchQueue(label: "miaofind.fsevents", qos: .utility)

    var onChange: (([String]) -> Void)?
    /// 路径是否应被直接丢弃（系统保护位置 / 图库包）。由上层按当前决策注入，
    /// FSEvents 是根级订阅、无法对子目录取消注册，但回调层丢弃可保证不 stat、不触发重建。
    var pathBlocked: ((String) -> Bool)?

    func start(roots: [String]) {
        stop()
        guard !roots.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer
                           | kFSEventStreamCreateFlagWatchRoot
                           | kFSEventStreamCreateFlagIgnoreSelf)

        guard let s = FSEventStreamCreate(
            kCFAllocatorDefault,
            { (_, info, _, eventPaths, _, _) in
                guard let info else { return }
                let watcher = Unmanaged<FSWatcher>.fromOpaque(info).takeUnretainedValue()
                let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                guard let paths = cfArray as? [String] else { return }
                watcher.receive(paths)
            },
            &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            flags
        ) else { return }

        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    func stop() {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        stream = nil
    }

    private func receive(_ paths: [String]) {
        lock.lock()
        for p in paths {
            if p.contains("/MiaoFind/index.dat") || p.hasPrefix("/private/var/folders") { continue }
            if p.contains("/Library/Caches/") || p.contains("/Library/Containers/")
                || p.contains("/Library/Application Support/Caches/")
                || p.contains("/.Trash/") || p.contains("/.doubao/")
                || p.contains("/Library/Logs/") || p.contains("/.cache/") { continue }
            // 已跳过的系统保护位置 / 照片音乐图库包：事件直接丢弃，不进入防抖与重建
            if pathBlocked?(p) == true { continue }
            pending.insert(p)
        }
        // 已有待触发的定时器就不再重置，避免事件洪流把防抖饿死
        if workItem != nil {
            lock.unlock()
            return
        }
        guard !pending.isEmpty else { lock.unlock(); return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let batch = Array(self.pending.prefix(80))
            self.pending.removeAll()
            self.workItem = nil
            self.lock.unlock()
            guard !batch.isEmpty else { return }
            self.onChange?(batch)
        }
        workItem = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    deinit { stop() }
}
