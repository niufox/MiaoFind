import Foundation
import CoreServices

/// 目录级 FSEvents 监听：把变更目录攒起来，防抖后交给上层做局部重扫
final class FSWatcher {

    /// 每次 start 对应一个上下文盒：回调据此识别「自己属于哪一代监听」。
    /// box 由 FSEventStream 持有，watcher 是 weak，不会形成环。
    private final class CallbackBox {
        weak var watcher: FSWatcher?
        let epoch: UInt64
        init(watcher: FSWatcher, epoch: UInt64) {
            self.watcher = watcher
            self.epoch = epoch
        }
    }

    private var stream: FSEventStreamRef?
    private var pending = Set<String>()
    private let lock = NSLock()
    private var workItem: DispatchWorkItem?
    private var timerSeq: UInt64 = 0
    /// 每代监听一个编号：stop() 之后旧流 / 旧定时器的编号一律作废
    private var epoch: UInt64 = 0
    private var blocked: ((String) -> Bool)?
    private let queue = DispatchQueue(label: "miaofind.fsevents", qos: .utility)
    private static let queueKey = DispatchSpecificKey<Void>()

    var onChange: (([String]) -> Void)?

    /// 路径是否应被直接丢弃（系统保护位置 / 图库包）。由上层按当前决策注入，
    /// FSEvents 是根级订阅、无法对子目录取消注册，但回调层丢弃可保证不 stat、不触发重建。
    /// 换新闸门时立即清理挂起事件并取消旧定时器，不等旧定时器带着旧闸门醒来。
    var pathBlocked: ((String) -> Bool)? {
        get {
            lock.lock(); defer { lock.unlock() }
            return blocked
        }
        set {
            lock.lock()
            blocked = newValue
            if let b = blocked { pending = pending.filter { !b($0) } }
            let stale = workItem
            workItem = nil
            // 剩余挂起项立刻按新闸门重新排发，而不是等 2s 前的旧定时器
            if !pending.isEmpty { scheduleLocked(deadline: .now()) }
            lock.unlock()
            stale?.cancel()
        }
    }

    init() { queue.setSpecific(key: Self.queueKey, value: ()) }

    func start(roots: [String]) {
        stop()
        guard !roots.isEmpty else { return }
        lock.lock()
        let e = epoch
        lock.unlock()
        let box = CallbackBox(watcher: self, epoch: e)
        var context = FSEventStreamContext(
            version: 0,
            // info 由 create 一次性 passRetained，CF 不会再 retain/release（回调为 nil）
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<CallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil)

        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer
                           | kFSEventStreamCreateFlagWatchRoot
                           | kFSEventStreamCreateFlagIgnoreSelf)

        guard let s = FSEventStreamCreate(
            kCFAllocatorDefault,
            { (_, info, _, eventPaths, _, _) in
                guard let info else { return }
                let b = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
                guard let watcher = b.watcher else { return }
                let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                guard let paths = cfArray as? [String] else { return }
                watcher.receive(paths, epoch: b.epoch)
            },
            &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            flags
        ) else {
            Unmanaged<CallbackBox>.fromOpaque(context.info!).release()  // 创建失败也要放掉上下文
            return
        }

        lock.lock()
        stream = s
        lock.unlock()
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    func stop() {
        lock.lock()
        epoch &+= 1                 // 旧流回调、旧定时器、旧防抖批次全部作废
        timerSeq &+= 1
        let item = workItem
        workItem = nil
        pending.removeAll()
        let s = stream
        stream = nil
        lock.unlock()
        item?.cancel()
        guard let s else { return }
        // 与回调同队列停机：已在队列中的旧回调先跑完（它们的 epoch 已失效），再 invalidate
        onQueue {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    private func onQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil { body() }
        else { queue.sync(execute: body) }
    }

    /// 调用方持有 lock。每代定时器带唯一序号，避免旧定时器清掉新一代的 workItem。
    private func scheduleLocked(deadline: DispatchTime) {
        guard workItem == nil else { return }
        timerSeq &+= 1
        let e = epoch, t = timerSeq
        let item = DispatchWorkItem { [weak self] in
            self?.flush(epoch: e, timer: t)
        }
        workItem = item
        queue.asyncAfter(deadline: deadline, execute: item)
    }

    private func receive(_ paths: [String], epoch e: UInt64) {
        lock.lock()
        guard e == epoch, stream != nil else { lock.unlock(); return }   // stop() 之后的旧流回调
        for p in paths {
            if p.contains("/MiaoFind/index.dat") || p.hasPrefix("/private/var/folders") { continue }
            if p.contains("/Library/Caches/") || p.contains("/Library/Containers/")
                || p.contains("/Library/Application Support/Caches/")
                || p.contains("/.Trash/") || p.contains("/.doubao/")
                || p.contains("/Library/Logs/") || p.contains("/.cache/") { continue }
            // 已跳过的系统保护位置 / 照片音乐图库包：事件直接丢弃，不进入防抖与重建
            if blocked?(p) == true { continue }
            pending.insert(p)
        }
        // 已有待触发的定时器就不再重置，避免事件洪流把防抖饿死
        guard workItem == nil, !pending.isEmpty else { lock.unlock(); return }
        scheduleLocked(deadline: .now() + 2.0)
        lock.unlock()
    }

    /// 定时器落地：最多发 80 个目录，剩下的分批补发（不能整批丢掉）
    private func flush(epoch e: UInt64, timer t: UInt64) {
        lock.lock()
        guard e == epoch, t == timerSeq, stream != nil else { lock.unlock(); return }
        workItem = nil
        let batch = Array(pending.prefix(80))
        pending.subtract(batch)
        // 闸门可能刚刷新过；投递前再按最新闸门过滤一次
        let allowed = batch.filter { blocked?($0) != true }
        if !pending.isEmpty { scheduleLocked(deadline: .now() + 0.05) }
        lock.unlock()
        guard !allowed.isEmpty else { return }
        onChange?(allowed)
    }

    // MARK: 自检探针（与主逻辑共用同一把锁和队列）

    var debugPendingCount: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    var debugHasWorkItem: Bool { lock.lock(); defer { lock.unlock() }; return workItem != nil }
    var debugEpoch: UInt64 { lock.lock(); defer { lock.unlock() }; return epoch }
    /// 以当前代编号注入事件，验证防抖 / 分批 / stop 语义（不依赖真实 FSEvents）
    func debugInject(_ paths: [String], wait: Bool = true) {
        lock.lock()
        let e = epoch
        lock.unlock()
        let work = { self.receive(paths, epoch: e) }
        if wait { onQueue(work) } else { queue.async(execute: work) }
    }
    /// 让当前挂起的防抖批次立刻落地（自检不需要等 2 秒）；同步执行，不依赖定时器
    func debugFlush() {
        lock.lock()
        guard let item = workItem else { lock.unlock(); return }
        workItem = nil
        let e = epoch, t = timerSeq
        lock.unlock()
        item.cancel()
        onQueue { self.flush(epoch: e, timer: t) }
    }

    deinit { stop() }
}
