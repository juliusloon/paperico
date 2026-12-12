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
    @Environment(AppServices.self) private var services
    let id: String
    let width: CGFloat
    @State private var cover: NSImage?
    var body: some View {
        ZStack {
            Color.white
            if let cover {
                Image(nsImage: cover).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.text").foregroundStyle(.gray)
            }
        }
        .frame(width: width, height: width * 1.32)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.black.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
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
        [authors.first ?? "", venue, year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}

struct ReadingSpotlight: View {
    @Environment(\.containerWidth) private var width
    @Environment(\.palette) private var palette
    @Environment(Router.self) private var router
    let paper: PaperListItem
    let compact: Bool
    let index: ReadingIndex
    var body: some View {
        HStack(spacing: compact ? 16 : 26) {
            Button { router.go(.reader(paperId: paper.id)) } label: {
                PaperCover(id: paper.id, width: compact ? 78 : 128)
            }.buttonStyle(.plain).accessibilityLabel("继续阅读 \(paper.displayTitle)")
            VStack(alignment: .leading, spacing: 10) {
                Label("继续阅读", systemImage: "bookmark.fill").font(.subheadline.weight(.semibold)).foregroundStyle(palette.accent)
                Text(paper.displayTitle).font(.system(size: compact ? 17 : 22, weight: .semibold, design: .serif))
                    .lineLimit(3).lineSpacing(2)
                if !compact, !paper.tldr.isEmpty {
                    Text(paper.tldr).lineLimit(2).lineSpacing(3).foregroundStyle(.secondary).help(paper.tldr)
                }
                HStack(spacing: 12) {
                    Button("接着读", systemImage: "book") { router.go(.reader(paperId: paper.id)) }
                        .buttonStyle(.borderedProminent)
                    ProgressView(value: paper.readingProgress, total: 100).frame(maxWidth: 110)
                    Text("\(Int(paper.readingProgress.rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                    if !compact || width >= 680 {
                        if let first = index.molecules.first {
                            Button("\(index.molecules.count) 个分子") { router.openPaper(paper.id, in: .molecules, document: first.document, item: first.id) }.buttonStyle(.link)
                        }
                        if let first = index.experiments.first {
                            Button("\(index.experiments.count) 条实验") { router.openPaper(paper.id, in: .experiments, document: first.document) }.buttonStyle(.link)
                        }
                    }
                }.padding(.top, 3)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(compact ? 16 : 22)
        .background(LinearGradient(colors: [palette.accent.opacity(0.10), palette.accent.opacity(0.025)],
            startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
        .padding(.bottom, 12)
    }
}

struct ResearchSearch: View {
    @Binding var text: String
    var prompt: String
    var glass = false
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 7) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain).help("搜索 ⌘F").keyboardShortcut("f")
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
                .onExitCommand { if !text.isEmpty { text = "" } else { focused = false } }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("清除搜索")
            }
        }.padding(.horizontal, 11).frame(height: 32)
            .background {
                if glass { GlassSurface(shape: Capsule(), interactive: true) }
                else { Capsule().fill(.quaternary.opacity(0.65)) }
            }
            .overlay(Capsule().stroke(focused ? Color.accentColor : Color.clear, lineWidth: 1.5))
    }
}
