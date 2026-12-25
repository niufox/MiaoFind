import SwiftUI
import AppKit
import QuickLookThumbnailing
import AVFoundation

// MARK: - 预览类型判定

enum PreviewKind {
    case image, video, audio, pdf, text, office, app, folder, other

    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif",
                                        "bmp", "svg", "raw", "cr2", "nef", "arw", "dng", "psd", "ico"]
    static let videoExts: Set<String> = ["mov", "mp4", "mkv", "avi", "webm", "m4v", "flv", "wmv", "ts"]
    static let audioExts: Set<String> = ["mp3", "wav", "flac", "aac", "m4a", "aiff", "ogg", "opus", "wma"]
    static let textExts: Set<String> = ["txt", "md", "markdown", "log", "csv", "tsv", "json", "jsonl",
                                       "yml", "yaml", "toml", "xml", "plist", "ini", "conf", "cfg",
                                       "swift", "py", "js", "ts", "jsx", "tsx", "go", "rs", "c", "cpp",
                                       "cc", "h", "hpp", "java", "kt", "sh", "zsh", "bash", "rb", "php",
                                       "html", "htm", "css", "scss", "less", "sql", "lua", "vue", "pl",
                                       "m", "mm", "ipynb", "r", "tex", "gradle", "properties", "diff", "patch"]
    static let officeExts: Set<String> = ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages",
                                          "numbers", "key", "rtf", "rtfd", "epub", "sketch", "fig"]

    static func of(_ row: RowModel) -> PreviewKind {
        if row.isDir { return .folder }
        if row.ext == "app" { return .app }
        if row.ext == "pdf" { return .pdf }
        if imageExts.contains(row.ext) { return .image }
        if videoExts.contains(row.ext) { return .video }
        if audioExts.contains(row.ext) { return .audio }
        if textExts.contains(row.ext) { return .text }
        if officeExts.contains(row.ext) { return .office }
        return .other
    }
}

// MARK: - 可测试的纯逻辑

/// 加载序号闸门：快速切换时只接受最后一次请求的回调
struct PreviewLoadGate {
    private var value: Int = 0
    mutating func next() -> Int { value += 1; return value }
    func isCurrent(_ token: Int) -> Bool { token == value }
    var latest: Int { value }
}

/// 实时文件属性（选中时现取，索引值仅作兜底）
struct PreviewMeta: Equatable {
    var exists: Bool = true
    var isDir: Bool = false
    var size: Int64 = 0
    var created: Date?
    var modified: Date?

    static func fetch(path: String) -> PreviewMeta {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return PreviewMeta(exists: false)
        }
        return PreviewMeta(
            exists: true,
            isDir: (attrs[.type] as? FileAttributeType) == .typeDirectory,
            size: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
            created: attrs[.creationDate] as? Date,
            modified: attrs[.modificationDate] as? Date)
    }

    /// 缓存键：路径 + 大小 + 修改时间，文件被替换/保存后自动失效
    static func cacheKey(path: String, size: Int64, modified: Date?) -> String {
        let ts = modified.map { Int($0.timeIntervalSince1970) } ?? 0
        return "\(path)|\(size)|\(ts)"
    }
}

enum PreviewFailure: Equatable {
    case missing        // 文件已被删除/移动
    case denied         // 无权限（TCC / Unix 权限）
    case unsupported    // 二进制或无法解析
    case tooLarge       // 超大文本
}

// MARK: - 预览加载器

@MainActor
final class PreviewModel: ObservableObject {
    static let shared = PreviewModel()

    @Published private(set) var image: NSImage?
    @Published private(set) var lines: [String] = []
    @Published private(set) var duration: String?
    @Published private(set) var meta: PreviewMeta?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var failure: PreviewFailure?
    /// 当前已呈现内容对应的类型；切换到异类内容时不显示旧图，避免图文串台
    @Published private(set) var presentedKind: PreviewKind?

    enum Phase { case idle, loading, ready }

    private var gate = PreviewLoadGate()
    private var currentPath: String?
    private var currentKind: PreviewKind = .other
    private var lastRow: RowModel?
    private var watcher: DispatchSourceFileSystemObject?
    private var watchFD: Int32 = -1
    private var reloadWork: DispatchWorkItem?
    private var durationTask: Task<Void, Never>?

    private static let imageCache = NSCache<NSString, NSImage>()
    private nonisolated static let maxTextBytes = 96 * 1024
    private nonisolated static let maxTextLines = 400

    // MARK: 加载入口

    func load(_ row: RowModel) {
        let kind = PreviewKind.of(row)
        let m = PreviewMeta.fetch(path: row.path)
        meta = m
        currentKind = kind
        currentPath = row.path
        lastRow = row
        failure = nil
        duration = nil
        cancelWatcher()
        durationTask?.cancel()

        let token = gate.next()

        if !m.exists {
            // 文件已被删除/移动：停止旧内容，给出明确失败态
            image = nil; lines = []; presentedKind = nil
            failure = .missing
            phase = .ready
            startWatcher(path: row.path, token: token)
            return
        }

        // 同类内容刷新时保留上一张（仅显示细进度），不闪空；异类先清空避免串图
        if presentedKind != kind {
            image = nil
            lines = []
            presentedKind = nil
        }
        phase = .loading

        let key = PreviewMeta.cacheKey(path: row.path, size: m.size, modified: m.modified)

        switch kind {
        case .image:
            loadImage(path: row.path, key: key, token: token)
        case .pdf, .video, .office:
            loadThumbnail(path: row.path, key: key, size: CGSize(width: 760, height: 560), token: token)
            if kind == .video { loadDuration(path: row.path, token: token) }
        case .app, .folder:
            let icon = NSWorkspace.shared.icon(forFile: row.path)
            icon.size = NSSize(width: 256, height: 256)
            acceptImage(icon, kind: kind, token: token)
        case .audio:
            loadIcon(path: row.path, kind: kind, token: token)
            loadDuration(path: row.path, token: token, audioOnly: true)
        case .text:
            loadText(path: row.path, size: m.size, token: token)
        case .other:
            // 无扩展名文件先尝试文本，失败再回退图标
            loadText(path: row.path, size: m.size, token: token, fallbackIcon: true)
        }

        startWatcher(path: row.path, token: token)
    }

    /// 文件保存/替换后手动或监听触发的刷新（同一行）
    func refreshCurrent(row: RowModel) {
        load(row)
    }

    // MARK: 图片 / 缩略图

    private func loadImage(path: String, key: String, token: Int) {
        if let hit = Self.imageCache.object(forKey: key as NSString) {
            acceptImage(hit, kind: .image, token: token)
            return
        }
        let url = URL(fileURLWithPath: path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let img = Self.downsampleImage(url: url, maxPixel: 1400)
            DispatchQueue.main.async {
                guard let self, self.gate.isCurrent(token) else { return }
                if let img {
                    Self.imageCache.setObject(img, forKey: key as NSString)
                    self.acceptImage(img, kind: .image, token: token)
                } else {
                    self.loadThumbnail(path: path, key: key,
                                       size: CGSize(width: 760, height: 560), token: token)
                }
            }
        }
    }

    private func loadThumbnail(path: String, key: String, size: CGSize, token: Int) {
        if let hit = Self.imageCache.object(forKey: key as NSString) {
            acceptImage(hit, kind: currentKind, token: token)
            return
        }
        let url = URL(fileURLWithPath: path)
        let req = QLThumbnailGenerator.Request(
            fileAt: url, size: size, scale: 2,
            representationTypes: [.thumbnail, .lowQualityThumbnail])
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, err in
            let img = rep?.nsImage
            let denied = err.map { Self.isPermissionError($0) } ?? false
            DispatchQueue.main.async {
                guard let self, self.gate.isCurrent(token) else { return }
                if let img {
                    Self.imageCache.setObject(img, forKey: key as NSString)
                    self.acceptImage(img, kind: self.currentKind, token: token)
                } else {
                    self.loadIcon(path: path, kind: self.currentKind, token: token)
                    if denied { self.failure = .denied }
                }
            }
        }
    }

    private func loadIcon(path: String, kind: PreviewKind, token: Int) {
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 256, height: 256)
        acceptImage(icon, kind: kind, token: token)
    }

    private func acceptImage(_ img: NSImage, kind: PreviewKind, token: Int) {
        guard gate.isCurrent(token) else { return }
        image = img
        presentedKind = kind
        if failure == nil { failure = nil }
        phase = .ready
    }

    /// 大图降采样，避免直接解码全尺寸位图造成卡顿/内存峰值
    nonisolated static func downsampleImage(url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // MARK: 文本

    private func loadText(path: String, size: Int64, token: Int, fallbackIcon: Bool = false) {
        let url = URL(fileURLWithPath: path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.readHead(url: url, size: size,
                                       maxBytes: PreviewModel.maxTextBytes,
                                       maxLines: PreviewModel.maxTextLines)
            DispatchQueue.main.async {
                guard let self, self.gate.isCurrent(token) else { return }
                switch result {
                case .text(let ls):
                    self.lines = ls
                    self.presentedKind = .text
                    self.failure = nil
                    self.phase = .ready
                case .binary:
                    if fallbackIcon {
                        self.loadIcon(path: path, kind: .other, token: token)
                        self.failure = .unsupported
                    } else {
                        self.failure = .unsupported
                        self.phase = .ready
                    }
                case .denied:
                    self.failure = .denied
                    self.phase = .ready
                case .tooLarge:
                    self.failure = .tooLarge
                    self.phase = .ready
                case .missing:
                    self.failure = .missing
                    self.phase = .ready
                }
            }
        }
    }

    enum TextReadResult {
        case text([String]), binary, denied, tooLarge, missing
    }

    /// 只读文件头部并按行截断；二进制（含 NUL）明确归类，不把乱码当文本预览
    nonisolated static func readHead(url: URL, size: Int64,
                                     maxBytes: Int = 96 * 1024,
                                     maxLines: Int = 400) -> TextReadResult {
        if !FileManager.default.fileExists(atPath: url.path) { return .missing }
        if size > 12 * 1024 * 1024 { return .tooLarge }
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            // 能取到属性但打不开：多为权限问题；属性也取不到：文件已不存在
            if (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil {
                return .denied
            }
            return .missing
        }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: maxBytes)) ?? Data()
        if data.isEmpty { return .text([L("（空文件）")]) }
        if data.prefix(2048).contains(0) { return .binary }
        var text = String(data: data, encoding: .utf8)
        if text == nil { text = String(data: data, encoding: .isoLatin1) }
        guard let t = text else { return .binary }
        var out: [String] = []
        out.reserveCapacity(min(maxLines, 512))
        for raw in t.split(separator: "\n", omittingEmptySubsequences: false).prefix(maxLines) {
            var line = raw.replacingOccurrences(of: "\t", with: "    ")
            if line.count > 240 { line = String(line.prefix(240)) + "…" }
            out.append(line)
        }
        if out.count >= maxLines {
            out.append(L("…（仅预览前 ") + "\(maxLines)" + L(" 行，用默认应用打开查看全部）"))
        }
        return .text(out)
    }

    // MARK: 音视频时长

    private func loadDuration(path: String, token: Int, audioOnly: Bool = false) {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        durationTask = Task { [weak self] in
            let d = try? await asset.load(.duration)
            guard let self, self.gate.isCurrent(token), let d else { return }
            let secs = CMTimeGetSeconds(d)
            guard secs.isFinite, secs > 0 else { return }
            let total = Int(secs.rounded())
            await MainActor.run {
                guard self.gate.isCurrent(token) else { return }
                self.duration = String(format: "%d:%02d", total / 60, total % 60)
            }
        }
    }

    // MARK: 单点文件监听（保存/替换/删除后自动刷新，切换即释放）

    private func startWatcher(path: String, token: Int) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchFD = fd
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: .main)
        src.setEventHandler { [weak self] in
            guard let self, self.gate.isCurrent(token) else { return }
            let flags = src.data
            self.reloadWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.gate.isCurrent(token) else { return }
                if flags.contains(.delete) || flags.contains(.rename) {
                    // 原子保存（写临时文件再 rename 覆盖）会让旧 inode 收到 rename/delete，
                    // 延迟复查路径：仍存在说明是替换保存，按新文件重载并重建监听；真没了才是删除。
                    if FileManager.default.fileExists(atPath: path),
                       let row = self.makeRowForWatchedPath(path) {
                        self.load(row)
                    } else {
                        self.meta = PreviewMeta.fetch(path: path)
                        self.failure = .missing
                        self.image = nil; self.lines = []; self.presentedKind = nil
                        self.phase = .ready
                        self.cancelWatcher()
                    }
                    return
                }
                // 写入/扩展：防抖 0.4s 后按新属性重载（缓存键含 mtime/size，自动取新内容）
                if let row = self.makeRowForWatchedPath(path) { self.load(row) }
            }
            self.reloadWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    /// 监听回调只持有路径；用最近一次加载的行信息重建 RowModel（ext/目录标记不变）
    private func makeRowForWatchedPath(_ path: String) -> RowModel? {
        guard let r = lastRow, r.path == path else { return nil }
        let m = PreviewMeta.fetch(path: path)
        return RowModel(id: r.id, name: r.name, ext: r.ext, path: path, parent: r.parent,
                        isDir: m.isDir, size: m.size, mtime: m.modified ?? r.mtime)
    }

    private func cancelWatcher() {
        reloadWork?.cancel()
        reloadWork = nil
        watcher?.cancel()
        watcher = nil
        if watchFD >= 0 { watchFD = -1 }   // fd 由 cancelHandler close
    }

    private nonisolated static func isPermissionError(_ err: Error) -> Bool {
        let ns = err as NSError
        return ns.domain == NSCocoaErrorDomain &&
            (ns.code == NSFileReadNoPermissionError || ns.code == 257)
    }
}

// MARK: - 大预览画布

struct PreviewCanvas: View {
    let row: RowModel
    @ObservedObject private var loader = PreviewModel.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.05))

            content
                .padding(10)

            if loader.phase == .loading, loader.presentedKind != nil {
                // 同类刷新时在右上角给细进度，旧内容保持可见、不闪空
                VStack {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.mini).padding(8)
                    }
                    Spacer()
                }
            }

            if loader.presentedKind == .text {
                // 文本只预览开头若干行，始终给「默认应用打开全部」入口
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: row.path))
                        } label: {
                            Label(L("用默认应用打开全部"), systemImage: "arrow.up.forward.app")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.small)
                        .padding(6)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .onAppear { loader.load(row) }
        .onChange(of: row.id) { _ in loader.load(row) }
        // 同路径但 mtime/size 变化（保存文本、同名图片覆盖）也要刷新
        .onChange(of: row.size) { _ in loader.load(row) }
        .onChange(of: row.mtime) { _ in loader.load(row) }
    }

    @ViewBuilder
    private var content: some View {
        if loader.failure != nil, loader.presentedKind == nil {
            failureView(loader.failure!)
        } else if loader.presentedKind == .text, !loader.lines.isEmpty {
            textCanvas
        } else if let img = loader.image {
            imageCanvas(img)
        } else if loader.phase == .loading {
            ProgressView().controlSize(.small)
        } else if let f = loader.failure {
            failureView(f)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func imageCanvas(_ img: NSImage) -> some View {
        GeometryReader { geo in
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .frame(width: geo.size.width, height: geo.size.height)
                .overlay(alignment: .bottomTrailing) {
                    if let d = loader.duration {
                        Text(d)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .padding(8)
                    }
                }
        }
    }

    private var textCanvas: some View {
        ScrollView(.vertical, showsIndicators: true) {
            Text(loader.lines.joined(separator: "\n"))
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(Color.primary.opacity(0.82))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .textSelection(.enabled)
                .padding(.trailing, 4)
                .padding(.bottom, 30)
        }
    }

    private func failureView(_ f: PreviewFailure) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon(for: f))
                .font(.system(size: 26, weight: .ultraLight))
                .foregroundStyle(.secondary)
            Text(title(for: f))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary.opacity(0.8))
            Text(subtitle(for: f))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if f == .missing {
                Button(L("在访达中显示所在文件夹")) {
                    let parent = URL(fileURLWithPath: row.parent, isDirectory: true)
                    NSWorkspace.shared.open(parent)
                }
                .controlSize(.small)
            } else if f == .denied {
                Button(L("打开完全磁盘访问设置")) {
                    ProtectedGuard.openPrivacySettings(filesAndFolders: false)
                }
                .controlSize(.small)
            } else if f == .tooLarge {
                Button(L("用默认应用打开")) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: row.path))
                }
                .controlSize(.small)
            }
        }
        .padding(16)
    }

    private func icon(for f: PreviewFailure) -> String {
        switch f {
        case .missing: return "questionmark.folder"
        case .denied: return "lock.slash"
        case .tooLarge: return "doc.text.magnifyingglass"
        case .unsupported: return row.isDir ? "folder" : "doc"
        }
    }

    private func title(for f: PreviewFailure) -> String {
        switch f {
        case .missing: return L("文件已被删除或移动")
        case .denied: return L("没有访问权限")
        case .tooLarge: return L("文件较大，未生成文本预览")
        case .unsupported: return L("不支持预览此类型")
        }
    }

    private func subtitle(for f: PreviewFailure) -> String {
        switch f {
        case .missing: return row.path
        case .denied: return L("可在 系统设置 › 隐私与安全性 › 完全磁盘访问 中授权后重试。")
        case .tooLarge: return L("为避免卡顿，仅对 12 MB 以内的文本读取开头部分。")
        case .unsupported: return L("可使用默认应用打开，或在访达中查看。")
        }
    }
}

// MARK: - 右侧预览面板（大画布 + 可折叠详情）

struct FilePreviewPane: View {
    let row: RowModel?
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var preview = PreviewModel.shared
    @AppStorage("MiaoFindPreviewDetailsExpanded") private var detailsExpanded = true

    private static let createdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        if let row {
            detail(row)
        } else {
            placeholder
        }
    }

    private func detail(_ row: RowModel) -> some View {
        let meta = preview.meta
        return VStack(alignment: .leading, spacing: 10) {
            header(row)

            PreviewCanvas(row: row)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            detailsDisclosure(row, meta: meta)

            actionButtons(row)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(UI.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(UI.separator, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func header(_ row: RowModel) -> some View {
        HStack(spacing: 9) {
            FileIconView(row: row, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(UI.label)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(row.kindName)
                    .font(.system(size: 11))
                    .foregroundStyle(UI.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func detailsDisclosure(_ row: RowModel, meta: PreviewMeta?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { detailsExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(detailsExpanded ? 90 : 0))
                    Text(L("详细信息"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if !detailsExpanded {
                        Text(compactMeta(row, meta: meta))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(UI.tertiary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if detailsExpanded {
                VStack(spacing: 0) {
                    metaGrid(row, meta: meta)
                    pathBox(row)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func compactMeta(_ row: RowModel, meta: PreviewMeta?) -> String {
        if let m = meta, !m.exists { return L("文件已不存在") }
        let size = meta.map { $0.isDir ? L("文件夹") : AppModel.readableSize($0.size) }
            ?? (row.isDir ? L("文件夹") : AppModel.readableSize(row.size))
        let date = meta?.modified.map { ResultRow.dateString($0) } ?? ResultRow.dateString(row.mtime)
        return "\(size) · \(date)"
    }

    private func metaGrid(_ row: RowModel, meta: PreviewMeta?) -> some View {
        let exists = meta?.exists ?? true
        let sizeValue: String = {
            guard exists else { return "—" }
            if let m = meta { return m.isDir ? L("文件夹") : AppModel.readableSize(m.size) }
            return row.isDir ? L("文件夹") : AppModel.readableSize(row.size)
        }()
        // 实时属性取不到（文件已删）时不拿索引/当前时间伪造；meta 为 nil 才回退索引值
        let modified: Date? = exists ? (meta?.modified ?? row.mtime) : nil
        let created: Date? = exists ? meta?.created : nil
        return VStack(spacing: 0) {
            metaRow(L("类型"), row.kindName)
            metaRow(L("大小"), sizeValue)
            metaRow(L("创建"), created.map { Self.createdFormatter.string(from: $0) } ?? "—")
            metaRow(L("修改"), modified.map { ResultRow.dateString($0) } ?? "—")
        }
    }

    /// 键名列宽：中文最短，英/俄更长，按当前语言的实际字宽取，行与行之间仍对齐
    private var metaLabelWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11)
        let labels = [L("类型"), L("大小"), L("创建"), L("修改")]
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(34, ceil(widest) + 2)
    }

    private func metaRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(k)
                .font(.system(size: 11))
                .foregroundStyle(UI.tertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: metaLabelWidth, alignment: .leading)
            Text(v)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(UI.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    private func pathBox(_ row: RowModel) -> some View {
        HStack(spacing: 6) {
            Text(row.path)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(UI.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.path, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(.borderless)
            .help(L("拷贝完整路径"))
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func actionButtons(_ row: RowModel) -> some View {
        HStack(spacing: 8) {
            Button {
                model.activate(row)
            } label: {
                Label(L("打开"), systemImage: "arrow.up.forward.app")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
            }
            .buttonStyle(.borderedProminent)

            Button {
                model.reveal(row)
            } label: {
                Label(L("访达"), systemImage: "folder")
                    .font(.system(size: 11))
                    .frame(width: 76, height: 28)
            }
            .buttonStyle(.bordered)
            .help(L("在访达中显示（⌥⌘R）"))

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.path, forType: .string)
            } label: {
                Image(systemName: "link")
                    .frame(width: 30, height: 28)
            }
            .buttonStyle(.bordered)
            .help(L("拷贝路径"))
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "square.dashed")
                .font(.system(size: 22, weight: .ultraLight))
                .foregroundStyle(UI.quaternary)
            Text(L("选中一项查看预览"))
                .font(.system(size: 11.5))
                .foregroundStyle(UI.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(UI.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(UI.separator, lineWidth: 1)
        )
    }
}
