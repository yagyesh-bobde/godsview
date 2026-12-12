import AppKit
import ImageIO
import SwiftUI
import GitHubCore

/// Binary files a PR can change, recognized by extension. GitHub sends no patch for them,
/// so the review shows a preview card (images) or a size card (everything else). SVGs are
/// text, but a reviewer wants to see the drawing, so they get the image card too.
enum AssetKind: Equatable, Sendable {
    case image, vector, font, audio, video, document, archive

    static func of(_ path: String) -> AssetKind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico", "icns", "avif": .image
        case "svg": .vector
        case "ttf", "otf", "woff", "woff2": .font
        case "mp3", "wav", "m4a", "aac", "ogg", "caf", "flac", "aif", "aiff": .audio
        case "mp4", "mov", "m4v", "webm": .video
        case "pdf": .document
        case "zip", "jar", "aar", "apk", "ipa", "gz", "tgz", "keystore", "jks", "so", "dylib", "a", "bin", "db", "sqlite", "riv", "lottie":
            .archive
        default: nil
        }
    }

    var symbol: String {
        switch self {
        case .image, .vector: "photo"
        case .font: "textformat"
        case .audio: "waveform"
        case .video: "film"
        case .document: "doc.richtext"
        case .archive: "shippingbox"
        }
    }

    /// Whether the card draws the file, not just its size.
    var showsImage: Bool { self == .image || self == .vector }

    /// Height of the card in the continuous diff: images get room for a thumbnail.
    var rowHeight: CGFloat { showsImage ? 246 : 92 }
}

extension ChangedFile {
    /// A binary asset GitHub sent without a patch, or an SVG, which previews as a drawing
    /// instead of its XML. File mode still shows an SVG's source.
    var asset: AssetKind? {
        let kind = AssetKind.of(filename)
        return kind == .vector || (patch?.isEmpty ?? true) ? kind : nil
    }
}

/// The bytes of a file before and after the change (nil when it did not exist).
struct AssetVersions: Sendable {
    let before: Data?
    let after: Data?
    var cost: Int { (before?.count ?? 0) + (after?.count ?? 0) + 256 }
}

/// One decoded version: its size, and for images its pixel size and a display thumbnail.
final class DecodedAsset: @unchecked Sendable {
    let bytes: Int
    let pixels: CGSize?
    let image: CGImage?
    let data: Data

    init(_ data: Data, kind: AssetKind) {
        self.data = data
        bytes = data.count
        if kind == .vector {
            // AppKit draws SVG natively. Render at up to 1024 px so small icons stay sharp
            // when the preview enlarges them.
            let drawing = NSImage(data: data)
            let size = drawing?.size ?? .zero
            pixels = size.width > 0 && size.height > 0 ? size : nil
            let longest = max(size.width, size.height, 1)
            var rect = CGRect(x: 0, y: 0, width: size.width * 512 / longest, height: size.height * 512 / longest)
            image = pixels == nil ? nil : drawing?.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            return
        }
        guard kind == .image, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            pixels = nil
            image = nil
            return
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int, height = properties?[kCGImagePropertyPixelHeight] as? Int
        pixels = width.flatMap { w in height.map { CGSize(width: w, height: $0) } }
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    /// "+1.2 KB (+12%)", or nil when the size did not change.
    static func change(from before: Int, to after: Int) -> String? {
        guard before != after else { return nil }
        let delta = after - before
        let sign = delta > 0 ? "+" : "−"
        var text = sign + size(abs(delta))
        if before > 0 { text += " (\(sign)\(Int((Double(abs(delta)) / Double(before) * 100).rounded()))%)" }
        return text
    }
}

/// Before and after previews of a changed asset, with the file size of each version.
struct AssetPreview: View {
    let file: ChangedFile
    let kind: AssetKind
    let item: InboxItem
    let review: ReviewSession
    let client: GitHubClient
    /// Compact cards sit inside the continuous diff; the full view fills the file viewer.
    var compact = true
    @State private var versions: (before: DecodedAsset?, after: DecodedAsset?)?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let versions {
                loaded(versions.before, versions.after)
            } else if let failure {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.amber)
                    Text(failure).lineLimit(2).foregroundStyle(Ink.dim).help(failure)
                    Button("Retry") { attempt += 1 }.buttonStyle(ActionButtonStyle(kind: .secondary, height: ControlSize.small))
                }.font(.system(size: 12))
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading \(kind.showsImage ? "preview" : "file")…").font(.system(size: 12)).foregroundStyle(Ink.dim)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: compact ? .infinity : nil, alignment: .topLeading)
        .task(id: "\(file.sha)/\(review.commit ?? "all")/\(attempt)") { await load() }
    }

    private func load() async {
        failure = nil
        do {
            let raw = try await review.cache.asset(file, item: item, commit: review.commit, client: client)
            let kind = kind
            let decoded = await Task.detached(priority: .userInitiated) {
                (raw.before.map { DecodedAsset($0, kind: kind) }, raw.after.map { DecodedAsset($0, kind: kind) })
            }.value
            if !Task.isCancelled { versions = decoded }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    @ViewBuilder private func loaded(_ before: DecodedAsset?, _ after: DecodedAsset?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 14) {
                if let before { pane(before, title: after == nil ? "Removed" : "Before") }
                if let after { pane(after, title: before == nil ? "Added" : "After") }
            }
            HStack(spacing: 10) {
                if let before, let after {
                    if let change = DecodedAsset.change(from: before.bytes, to: after.bytes) {
                        Text("Size " + change).foregroundStyle(after.bytes > before.bytes ? Ink.amber : Ink.green)
                    } else {
                        Text("Same size").foregroundStyle(Ink.faint)
                    }
                }
                Spacer(minLength: 0)
                if let latest = after ?? before {
                    Button { open(latest) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                        .buttonStyle(ActionButtonStyle(kind: .ghost, height: ControlSize.small))
                        .help("Open this version in its default app")
                }
            }.font(.system(size: 11.5, weight: .medium))
        }
    }

    private func pane(_ asset: DecodedAsset, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.dim)
            if kind.showsImage {
                let box = compact ? 150.0 : 420.0
                ZStack {
                    Checkerboard()
                    if let image = asset.image {
                        let natural = asset.pixels ?? CGSize(width: image.width, height: image.height)
                        // Tiny icons are enlarged with crisp pixels; large images shrink to fit.
                        let scale = min(box / max(natural.width, 1), box / max(natural.height, 1), max(1, 64 / max(natural.width, natural.height, 1)))
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .interpolation(scale > 1 && kind == .image ? .none : .high)
                            .frame(width: natural.width * scale, height: natural.height * scale)
                    } else {
                        Text("No preview").font(.system(size: 11)).foregroundStyle(Ink.faint)
                    }
                }
                .frame(width: box, height: box)
                .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
            }
            HStack(spacing: 5) {
                if !kind.showsImage { Image(systemName: kind.symbol).foregroundStyle(Ink.faint) }
                if let pixels = asset.pixels { Text("\(Int(pixels.width)) × \(Int(pixels.height)) px").foregroundStyle(Ink.prose) }
                if asset.pixels != nil { Text("·").foregroundStyle(Ink.faint) }
                Text(DecodedAsset.size(asset.bytes)).foregroundStyle(Ink.prose)
            }
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .accessibilityElement(children: .combine)
        }
    }

    /// Writes the version to a temporary file and opens it in its default app.
    private func open(_ asset: DecodedAsset) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GodsView-Assets/" + UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent((file.filename as NSString).lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try asset.data.write(to: url)
            NSWorkspace.shared.open(url)
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// The transparency grid behind image previews.
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 8
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.09)))
            for row in 0..<Int(ceil(size.height / cell)) {
                for column in 0..<Int(ceil(size.width / cell)) where (row + column) % 2 == 0 {
                    context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)),
                                 with: .color(Color(white: 0.13)))
                }
            }
        }
    }
}
