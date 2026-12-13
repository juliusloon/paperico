import SwiftUI
import PDFKit

/// Serialize thumbnails away from the main thread, with one cache shared by
/// the reading desk, library and relation browser.
private actor CoverCache {
    static let shared = CoverCache()
    private let cache = NSCache<NSURL, NSData>()
    init() { cache.countLimit = 100 }

    func cover(_ url: URL) -> Data? {
        if let data = cache.object(forKey: url as NSURL) { return data as Data }
        guard !Task.isCancelled, let page = PDFDocument(url: url)?.page(at: 0),
              let data = page.thumbnail(of: NSSize(width: 300, height: 400), for: .cropBox).tiffRepresentation else { return nil }
        cache.setObject(data as NSData, forKey: url as NSURL)
        return data
    }
}

struct PaperCover: View {
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services
    let id: String
    let width: CGFloat
    @State private var cover: NSImage?
    var body: some View {
        ZStack {
            cover == nil ? palette.gray100 : Color.white
            if let cover {
                Image(nsImage: cover).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.text").foregroundStyle(palette.gray400)
            }
        }
        .frame(width: width, height: width * 1.32)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
        .shadow(color: palette.shadowCard, radius: 4, y: 2)
        .accessibilityHidden(true)
        .task(id: id) {
            cover = nil
            let data = await CoverCache.shared.cover(services.library.layout.pdfURL(id))
            if !Task.isCancelled { cover = data.flatMap { NSImage(data: $0) } }
        }
    }
}

extension PaperListItem {
    var readingProgress: Double {
        let progress = LocalPrefs.readerMode(paperId: id) == "pdf" ?
            LocalPrefs.pdfProgress(paperId: id) : LocalPrefs.textProgress(paperId: id)
        return min(100, max(0, progress))
    }
    var byline: String {
        let authorText: String
        if authors.count > 1, let first = authors.first {
            authorText = "\(first) et al."
        } else {
            authorText = authors.first ?? ""
        }
        return [authorText, venue, year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ReadingSpotlight: View {
    @Environment(\.palette) private var palette
    @Environment(Router.self) private var router
    let paper: PaperListItem
    let compact: Bool

    private var summary: String {
        !paper.tldr.isEmpty ? paper.tldr : (!paper.narrativeSummary.isEmpty ? paper.narrativeSummary : paper.byline)
    }

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 14 : 24) {
            Button { router.go(.reader(paperId: paper.id)) } label: {
                PaperCover(id: paper.id, width: compact ? 74 : 118)
            }.buttonStyle(.plain).accessibilityLabel("继续阅读 \(paper.displayTitle)")
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Label("继续阅读", systemImage: "bookmark.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .fixedSize()
                    ProgressView(value: paper.readingProgress, total: 100)
                        .frame(minWidth: 44, idealWidth: 96, maxWidth: 120)
                    Text("\(Int(paper.readingProgress.rounded()))%")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Spacer(minLength: 0)
                }
                Text(paper.displayTitle).font(.system(size: compact ? 17 : 22, weight: .semibold, design: .serif))
                    .lineLimit(3).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: compact ? 12.5 : 13.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(compact ? 3 : 2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(summary)
                }
                HStack(spacing: 12) {
                    Button("接着读", systemImage: "book") { router.go(.reader(paperId: paper.id)) }
                        .buttonStyle(LiquidActionButtonStyle(prominent: true, tint: palette.accent))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                    Spacer(minLength: 0)
                }.padding(.top, 3)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(compact ? 16 : 20)
        .liquidPanel(cornerRadius: CornerRadius.floating, tint: palette.accentFaint)
        .padding(.bottom, 12)
    }
}

struct ResearchSearch: View {
    @Environment(\.palette) private var palette
    @Binding var text: String
    var prompt: String
    var glass = true
    var height: CGFloat = ControlSpec.height
    var busy: Bool = false
    @FocusState private var focused: Bool
    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 7) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain).foregroundStyle(palette.gray600).help("搜索 ⌘F").keyboardShortcut("f")
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(palette.gray900)
                .focused($focused)
                .onExitCommand { if !text.isEmpty { text = "" } else { focused = false } }
            if busy && text.isEmpty {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .frame(width: 16, height: 16)
                    .accessibilityLabel("正在更新索引")
            }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.gray500) }
                    .buttonStyle(.plain).help("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .contentShape(shape)
        .background {
            if glass {
                GlassSurface(shape: shape, interactive: true)
                    .environment(\.floatingSurface, true)
            } else {
                shape.fill(palette.insetSurface)
                    .overlay { shape.strokeBorder(palette.hairlineBorder, lineWidth: 0.5) }
            }
        }
        .overlay(shape.strokeBorder(focused ? palette.accent : Color.clear, lineWidth: 1.5))
    }
}
