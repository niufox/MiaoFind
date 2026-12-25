import Foundation

// MARK: - 标志位

enum EntryFlag {
    static let dir: UInt8 = 1 << 0
    static let hidden: UInt8 = 1 << 1
    static let tomb: UInt8 = 1 << 2
}

struct SearchOutcome {
    var hits: [Int32] = []
    var elapsedMS: Double = 0
    var truncated: Bool = false
}

struct Scored {
    var idx: Int32
    var score: UInt8
    var nlen: Int32
}

// MARK: - 字节级匹配

@inline(__always)
func byteContains(_ hay: UnsafePointer<UInt8>, _ hayLen: Int,
                  _ needle: UnsafePointer<UInt8>, _ needleLen: Int) -> Bool {
    if needleLen == 0 { return true }
    if needleLen > hayLen { return false }
    let last = hayLen - needleLen
    let first = Int32(needle[0])
    var offset = 0
    while offset <= last {
        guard let found = memchr(hay + offset, first, last - offset + 1) else { return false }
        let pos = UnsafeRawPointer(found).assumingMemoryBound(to: UInt8.self)
        var k = 1
        while k < needleLen && pos[k] == needle[k] { k += 1 }
        if k == needleLen { return true }
        offset = (pos - hay) + 1
    }
    return false
}

@inline(__always)
func bytePrefixEqual(_ hay: UnsafePointer<UInt8>, _ hayLen: Int,
                     _ needle: UnsafePointer<UInt8>, _ needleLen: Int) -> Bool {
    if needleLen == 0 { return true }
    if needleLen > hayLen { return false }
    return memcmp(hay, needle, needleLen) == 0
}

// MARK: - 索引存储
//
// 结构：
//   dirBuf  —— 唯一目录路径表（每条目录只存一次）
//   每个条目 —— dirIdx + 文件名（原名一份 + 小写一份）+ flags + size + mtime
// 1.9M 条目实测约 140MB，比"每条存完整路径"省一半以上。

final class IndexStore {

    // 目录表
    var dirBuf = [UInt8]()
    var dirStart: [Int32] = [0]

    // 条目
    var nameBuf = [UInt8]()      // 原始大小写（显示用）
    var lnameBuf = [UInt8]()     // 小写（检索用）
    var nameStart: [Int32] = [0]
    var dirIdx = [Int32]()
    var flags = [UInt8]()
    var sizes = [Int64]()
    var mtimes = [Int32]()

    var count: Int { flags.count }
    var dirCount: Int { dirStart.count - 1 }

    /// 偏移表自洽性：单调不减且不超出字节表范围。
    /// 索引文件被截断/改坏时，name(at:)/dirPath 的切片会越界直接 trap，必须在载入后先校验。
    var isOffsetConsistent: Bool {
        func monotonicOK(_ table: [Int32], limit: Int, count expected: Int) -> Bool {
            guard table.count == expected, let first = table.first, first >= 0 else { return false }
            var prev = first
            for v in table.dropFirst() {
                guard v >= prev, Int(v) <= limit else { return false }
                prev = v
            }
            return true
        }
        guard monotonicOK(nameStart, limit: nameBuf.count, count: flags.count + 1) else { return false }
        guard monotonicOK(dirStart, limit: dirBuf.count, count: dirStart.count) else { return false }
        // 检索热路径用 nameStart 同时索引 nameBuf 与 lnameBuf，两者长度必须严格相等，否则检索时越界
        guard lnameBuf.count == nameBuf.count else { return false }
        guard sizes.count == flags.count, mtimes.count == flags.count, dirIdx.count == flags.count else { return false }
        for d in dirIdx where Int(d) >= dirCount || d < 0 { return false }
        return true
    }

    var tombstoneCount: Int {
        var c = 0
        for f in flags where (f & EntryFlag.tomb) != 0 { c += 1 }
        return c
    }

    func reset() {
        dirBuf = []; dirStart = [0]
        nameBuf = []; lnameBuf = []; nameStart = [0]
        dirIdx = []; flags = []; sizes = []; mtimes = []
    }

    // MARK: 写入

    /// 追加一个目录，返回其目录索引
    @discardableResult
    func addDir(_ p: UnsafePointer<UInt8>, _ len: Int) -> Int32 {
        dirBuf.append(contentsOf: UnsafeBufferPointer(start: p, count: len))
        dirStart.append(Int32(dirBuf.count))
        return Int32(dirStart.count - 2)
    }

    @inline(__always)
    func appendEntry(name: UnsafePointer<UInt8>, nameLen: Int,
                     lower: UnsafePointer<UInt8>, lowerLen: Int,
                     dir: Int32, flag: UInt8, size: Int64, mtime: Int32) {
        nameBuf.append(contentsOf: UnsafeBufferPointer(start: name, count: nameLen))
        nameStart.append(Int32(nameBuf.count))
        lnameBuf.append(contentsOf: UnsafeBufferPointer(start: lower, count: lowerLen))
        dirIdx.append(dir)
        flags.append(flag)
        sizes.append(size)
        mtimes.append(mtime)
    }

    func appendEntry(name: String, lower: String, dir: Int32, flag: UInt8, size: Int64, mtime: Int32) {
        let n = Array(name.utf8), l = Array(lower.utf8)
        n.withUnsafeBufferPointer { nb in
            l.withUnsafeBufferPointer { lb in
                appendEntry(name: nb.baseAddress!, nameLen: nb.count,
                            lower: lb.baseAddress!, lowerLen: lb.count,
                            dir: dir, flag: flag, size: size, mtime: mtime)
            }
        }
    }

    // MARK: 读取

    func dirPath(_ idx: Int32) -> String {
        let i = Int(idx)
        guard i >= 0, i + 1 < dirStart.count else { return "" }
        let a = Int(dirStart[i]), b = Int(dirStart[i + 1])
        guard a >= 0, b >= a, b <= dirBuf.count else { return "" }
        return String(decoding: dirBuf[a..<b], as: UTF8.self)
    }

    func name(at i: Int) -> String {
        guard i >= 0, i + 1 < nameStart.count else { return "" }
        let a = Int(nameStart[i]), b = Int(nameStart[i + 1])
        guard a >= 0, b >= a, b <= nameBuf.count else { return "" }
        return String(decoding: nameBuf[a..<b], as: UTF8.self)
    }

    func path(at i: Int) -> String {
        let d = dirPath(dirIdx[i])
        let n = name(at: i)
        if d == "/" { return "/" + n }
        return d + "/" + n
    }

    func isDir(at i: Int) -> Bool { (flags[i] & EntryFlag.dir) != 0 }
    func isTomb(at i: Int) -> Bool { (flags[i] & EntryFlag.tomb) != 0 }

    // MARK: 墓碑（目录级）

    func tombstoneSubtrees(_ dirs: [String]) {
        guard !dirs.isEmpty, dirCount > 0 else { return }
        var prefixes: [[UInt8]] = dirs.map { Array($0.utf8) }
        prefixes.sort { $0.count < $1.count }
        var kept: [[UInt8]] = []
        outer: for p in prefixes {
            for k in kept where p.count >= k.count && p[0..<k.count].elementsEqual(k) { continue outer }
            kept.append(p)
        }
        let dc = dirCount
        var deadDir = [Bool](repeating: false, count: dc)
        var any = false
        dirBuf.withUnsafeBufferPointer { db in
            dirStart.withUnsafeBufferPointer { ds in
                for d in 0..<dc {
                    let s = Int(ds[d]), e = Int(ds[d + 1])
                    let base = db.baseAddress! + s
                    let len = e - s
                    for p in kept {
                        if p.count > len { continue }
                        if bytePrefixEqual(base, len, p, p.count) &&
                            (p.count == len || base[p.count] == UInt8(ascii: "/")) {
                            deadDir[d] = true
                            any = true
                            break
                        }
                    }
                }
            }
        }
        guard any else { return }
        let n = count
        for i in 0..<n {
            if flags[i] & EntryFlag.tomb != 0 { continue }
            let d = Int(dirIdx[i])
            if d >= 0 && d < dc && deadDir[d] { flags[i] |= EntryFlag.tomb }
        }
    }

    func merge(_ other: IndexStore) {
        guard other.count > 0 else { return }
        guard dirCount > 0, let baseDirStart = dirStart.last, let baseNameStart = nameStart.last else { return }
        let baseDir = Int32(dirCount)
        dirBuf.append(contentsOf: other.dirBuf)
        let odc = other.dirCount
        var j = 1
        while j <= odc {
            dirStart.append(Int32(Int(baseDirStart) + Int(other.dirStart[j] - other.dirStart[j - 1])))
            j += 1
        }
        nameBuf.append(contentsOf: other.nameBuf)
        lnameBuf.append(contentsOf: other.lnameBuf)
        flags.append(contentsOf: other.flags)
        sizes.append(contentsOf: other.sizes)
        mtimes.append(contentsOf: other.mtimes)
        let n = other.count
        let baseName = baseNameStart
        var i = 0
        while i < n {
            nameStart.append(baseName + other.nameStart[i + 1])
            dirIdx.append(baseDir + other.dirIdx[i])
            i += 1
        }
    }

    // MARK: 搜索

    func search(query raw: String, showHidden: Bool,
                previousResults: [Int32]?, previousQuery: String?,
                limit: Int = 500) -> SearchOutcome {

        let t0 = DispatchTime.now().uptimeNanoseconds
        var out = SearchOutcome()
        let q = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return out }

        let tokenBytes: [[UInt8]] = q.split(separator: " ").map { Array($0.utf8) }
        guard !tokenBytes.isEmpty else { return out }

        // 增量收敛：单 token，且新查询以旧查询开头
        var incremental: [Int32]? = nil
        if tokenBytes.count == 1, let prev = previousResults, let prevQ = previousQuery,
           !prev.isEmpty, !prevQ.isEmpty, q.count > prevQ.count, q.hasPrefix(prevQ) {
            incremental = prev
        }

        let n = count
        guard n > 0 else { return out }

        // 所有令牌汇入一个缓冲池，指针生命周期由 withUnsafeBufferPointer 保证
        var pool = [UInt8]()
        var tokOff = [Int]()
        var tokLen = [Int]()
        for t in tokenBytes {
            tokOff.append(pool.count)
            tokLen.append(t.count)
            pool.append(contentsOf: t)
        }
        let tcount = tokLen.count
        let firstLen = tokLen[0]
        let dirCountLocal = dirCount
        // 只有查询里带 / 时才做"目录路径"匹配（默认按文件名匹配，结果更干净也更快）
        let searchPath = q.contains("/")

        var scored: [Scored] = []
        scored.reserveCapacity(2048)
        var truncated = false
        let cap = 20000

        guard let nbB = lnameBuf.withUnsafeBufferPointer({ $0.baseAddress }),
              let nsB = nameStart.withUnsafeBufferPointer({ $0.baseAddress }),
              let diB = dirIdx.withUnsafeBufferPointer({ $0.baseAddress }),
              let flB = flags.withUnsafeBufferPointer({ $0.baseAddress }),
              let dbB = dirBuf.withUnsafeBufferPointer({ $0.baseAddress }),
              let dsB = dirStart.withUnsafeBufferPointer({ $0.baseAddress }) else { return out }

        pool.withUnsafeBufferPointer { pb in
            let tp = pb.baseAddress!

            @inline(__always) func nameHasAll(_ base: UnsafePointer<UInt8>, _ len: Int) -> Bool {
                var k = 0
                while k < tcount {
                    if tokLen[k] > len || !byteContains(base, len, tp + tokOff[k], tokLen[k]) {
                        return false
                    }
                    k += 1
                }
                return true
            }

            @inline(__always) func matchesDir(_ i: Int) -> Bool {
                let d = Int(diB[i])
                guard d >= 0, d < dirCountLocal else { return false }
                let s = Int(dsB[d]), e = Int(dsB[d + 1])
                let dlen = e - s
                var k = 0
                while k < tcount {
                    if tokLen[k] > dlen || !byteContains(dbB + s, dlen, tp + tokOff[k], tokLen[k]) {
                        return false
                    }
                    k += 1
                }
                return true
            }

            @inline(__always) func consider(_ i: Int) {
                let f = flB[i]
                if f & EntryFlag.tomb != 0 { return }
                if !showHidden && (f & EntryFlag.hidden) != 0 { return }
                let s = Int(nsB[i]), e = Int(nsB[i + 1])
                let nLen = e - s
                let base = nbB + s
                if nLen >= firstLen && nameHasAll(base, nLen) {
                    var score: UInt8 = 2
                    if tcount == 1 && nLen == firstLen {
                        score = 0
                    } else if bytePrefixEqual(base, nLen, tp + tokOff[0], firstLen) {
                        score = 1
                    }
                    scored.append(Scored(idx: Int32(i), score: score, nlen: Int32(nLen)))
                } else if searchPath && matchesDir(i) {
                    scored.append(Scored(idx: Int32(i), score: 3, nlen: Int32(nLen)))
                }
            }

            if let inc = incremental {
                var k = 0
                while k < inc.count {
                    let ii = Int(inc[k])
                    if ii < n { consider(ii) }
                    k += 1
                    if scored.count >= cap { truncated = true; break }
                }
            } else {
                var i = 0
                while i < n {
                    consider(i)
                    i += 1
                    if scored.count >= cap { truncated = true; break }
                }
            }
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score < b.score }
            if a.nlen != b.nlen { return a.nlen < b.nlen }
            return a.idx < b.idx
        }
        let take = min(limit, scored.count)
        out.hits = scored.prefix(take).map { $0.idx }
        out.truncated = truncated
        out.elapsedMS = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        return out
    }
}
