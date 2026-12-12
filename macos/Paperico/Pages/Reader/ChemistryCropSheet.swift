import SwiftUI
import PDFKit

struct ChemistryCropSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(AppServices.self) private var services
    let source: SourceDocument
    var initialPage = 0
    let onSubmit: (ChemistryScope, Data, Bool) async throws -> Void
    @State private var pageText = "1"
    @State private var page = 0
    @State private var image: NSImage?
    @State private var selection: CGRect?
    @State private var scope: ChemistryScope?
    @State private var payload: Data?
    @State private var crop: NSImage?
    @State private var enrich = true
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("框选单个分子").font(SheetSpec.titleFont)
            Text("在原文中拖选一枚完整分子。框选范围会单独上传，用于整页漏检或局部重试。")
                .font(SheetSpec.bodyFont).foregroundStyle(palette.gray600)
            HStack {
                TextField("PDF 物理页码", text: $pageText).textFieldStyle(.roundedBorder).frame(width: 100)
                    .accessibilityLabel("分子裁图页码").onSubmit { loadPage() }
                Button("载入页面") { loadPage() }
                Text(source.originalFileName).font(.system(size: 12)).lineLimit(1)
            }
            HStack(alignment: .top, spacing: 20) {
                if let image {
                    GeometryReader { geometry in
                        Image(nsImage: image).resizable().scaledToFit()
                            .overlay(alignment: .topLeading) {
                                if let selection {
                                    Rectangle().fill(palette.accent.opacity(0.15))
                                        .overlay(Rectangle().stroke(palette.accent, lineWidth: 2))
                                        .frame(width: selection.width, height: selection.height)
                                        .offset(x: selection.minX, y: selection.minY)
                                }
                            }
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                                let x1 = min(max(0, value.startLocation.x), geometry.size.width)
                                let y1 = min(max(0, value.startLocation.y), geometry.size.height)
                                let x2 = min(max(0, value.location.x), geometry.size.width)
                                let y2 = min(max(0, value.location.y), geometry.size.height)
                                selection = CGRect(x: min(x1,x2), y: min(y1,y2), width: abs(x2-x1), height: abs(y2-y1))
                                scope = nil; payload = nil
                            }.onEnded { _ in prepare(size: geometry.size) })
                            .accessibilityLabel("拖选分子区域")
                    }.frame(width: 380 * image.size.width / image.size.height, height: 380)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("上传预览").font(.system(size: 13, weight: .medium))
                    if let crop {
                        Image(nsImage: crop).resizable().scaledToFit().frame(width: 200, height: 170)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    } else { Text("框选后显示实际上传图片").font(.system(size: 12)).foregroundStyle(palette.gray500) }
                    if let scope {
                        Text("原文 P\(page + 1) · 1 张图片\n\(scope.serviceOrigin)").font(.system(size: 12))
                    }
                }.frame(width: 200, alignment: .leading)
                Spacer(minLength: 0)
            }
            Toggle("完成后整理反应与实验", isOn: $enrich).font(.system(size: 12))
            if !error.isEmpty { Text(error).font(.system(size: 12)).foregroundStyle(palette.danger) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                ToolbarButton(title: "确认并识别 1 张图片", icon: Ic.upload, kind: .primary, busy: busy,
                              disabled: scope == nil || pageText != String(page + 1)) {
                    guard let scope, let payload else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await onSubmit(scope, payload, enrich); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }.padding(SheetSpec.padding).frame(width: 640)
            .task { pageText = String(initialPage + 1); loadPage() }
    }

    private func loadPage() {
        scope = nil; payload = nil; selection = nil; crop = nil; error = ""
        guard let number = Int(pageText), number > 0,
              let url = services.library.layout.fileURL(forRelativePath: source.relativePath),
              let pdf = PDFDocument(url: url), let value = pdf.page(at: number - 1) else {
            image = nil; error = "请输入有效的 PDF 物理页码。"; return
        }
        page = number - 1
        image = value.thumbnail(of: CGSize(width: 900, height: 1200), for: .mediaBox)
    }

    private func prepare(size: CGSize) {
        guard let selection, selection.width > 8, selection.height > 8 else { return }
        do {
            let bounds = [selection.minX / size.width, selection.minY / size.height,
                          selection.maxX / size.width, selection.maxY / size.height].map { Double($0) }
            let result = try services.chemistry.prepareCrop(source: source, page: page, bounds: bounds)
            scope = result.0; payload = result.1; crop = NSImage(data: result.1); error = ""
        } catch { self.error = error.localizedDescription }
    }
}
