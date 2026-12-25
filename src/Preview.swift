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

// MARK: - 预览加载器

final class PreviewModel: ObservableObject {
    static let shared = PreviewModel()

    @Published var thumb: NSImage?
    @Published var snippet: [String] = []
    @Published var note: String?
    @Published var loading = false

    private var token = 0
    private var currentPath: String?
    private static let cache = NSCache<NSString, NSImage>()

    func load(_ row: RowModel) {
        if row.path == currentPath, thumb != nil || !snippet.isEmpty { return }
        currentPath = row.path
        token += 1
        let my = token
        let kind = PreviewKind.of(row)
        thumb = nil
        snippet = []
        note = nil
        loading = false

        switch kind {
        case .image, .pdf, .video, .office, .app, .folder:
            let key = "\(row.path)|\(row.size)|\(row.mtime.timeIntervalSince1970)" as NSString
            if let hit = Self.cache.object(forKey: key) {
                thumb = hit
            } else {
                loading = true
            }
            let url = URL(fileURLWithPath: row.path)
            if kind == .app || kind == .folder {
                let icon = NSWorkspace.shared.icon(forFile: row.path)
                icon.size = NSSize(width: 256, height: 256)
                if my == token {
                    thumb = icon
                    loading = false
                }
                return
            }
            let req = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: 520, height: 340),
                scale: 2,
                representationTypes: .thumbnail
            )
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                let img = rep?.nsImage
                if let img { Self.cache.setObject(img, forKey: key) }
                DispatchQueue.main.async {
                    guard my == self.token else { return }
                    self.thumb = img
                    self.loading = false
                }
            }
            if kind == .video || kind == .audio {
                readDuration(url: url, token: my)
            }

        case .audio:
            readDuration(url: URL(fileURLWithPath: row.path), token: my, audioOnly: true)

        case .text:
            loading = true
            let url = URL(fileURLWithPath: row.path)
            let limit = row.size
            DispatchQueue.global(qos: .userInitiated).async {
                let lines = Self.readHead(url: url, limit: limit)
                DispatchQueue.main.async {
                    guard my == self.token else { return }
                    self.snippet = lines
                    self.loading = false
                }
            }

        case .other:
            // 无扩展名的文本类文件也尽量给出内容
            loading = true
            let url = URL(fileURLWithPath: row.path)
            let limit = row.size
            DispatchQueue.global(qos: .userInitiated).async {
                let lines = Self.readHead(url: url, limit: limit)
                DispatchQueue.main.async {
                    guard my == self.token else { return }
                    if lines.isEmpty {
                        let icon = NSWorkspace.shared.icon(forFile: row.path)
                        icon.size = NSSize(width: 256, height: 256)
                        self.thumb = icon
                    } else {
                        self.snippet = lines
                    }
                    self.loading = false
                }
            }
        }
    }

    private func readDuration(url: URL, token my: Int, audioOnly: Bool = false) {
        let asset = AVURLAsset(url: url)
        Task {
            let d = try? await asset.load(.duration)
            guard let d else { return }
            let secs = CMTimeGetSeconds(d)
            guard secs.isFinite, secs > 0 else { return }
            let total = Int(secs.rounded())
            let text = String(format: "%d:%02d", total / 60, total % 60)
            await MainActor.run {
                guard my == self.token else { return }
                self.note = (audioOnly ? "时长 " : "时长 ") + text
            }
        }
        if !audioOnly {
            // 视频同时取缩略图已在上面处理
        }
    }

    private static func readHead(url: URL, limit: Int64) -> [String] {
        guard limit > 0, limit < 12 * 1024 * 1024 else { return [] }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: 24000)) ?? Data()
        guard !data.isEmpty else { return ["（空文件）"] }
        if data.prefix(2048).contains(0) { return [] }
        var text = String(data: data, encoding: .utf8)
        if text == nil { text = String(data: data, encoding: .isoLatin1) }
        guard let t = text else { return [] }
        var out: [String] = []
        for raw in t.split(separator: "\n", omittingEmptySubsequences: false).prefix(12) {
            var line = raw.replacingOccurrences(of: "\t", with: "    ")
            if line.count > 140 { line = String(line.prefix(140)) + "…" }
            out.append(line)
        }
        return out
    }
}

// MARK: - 预览内容块

struct FilePreviewBlock: View {
    let row: RowModel
    @ObservedObject private var loader = PreviewModel.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: UI.rControl, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.07 : 0.04))

            if let img = loader.thumb {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomTrailing) {
                        if let note = loader.note {
                            Text(note)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                                .padding(8)
                        }
                    }

            } else if !loader.snippet.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(loader.snippet.prefix(8).enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(UI.secondary)
                            .lineLimit(1)
                            .frame(height: 15, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            } else if loader.loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: row.symbol)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(UI.quaternary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: UI.rControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: UI.rControl, style: .continuous)
                .strokeBorder(UI.grid, lineWidth: 1)
        )
        .frame(height: blockHeight)
        .clipped()
        .onAppear { loader.load(row) }
        .onChange(of: row.id) { _ in loader.load(row) }
    }

    private var blockHeight: CGFloat {
        switch PreviewKind.of(row) {
        case .text: return 144
        default: return 158
        }
    }
}
