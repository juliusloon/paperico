import SwiftUI
import PDFKit

struct ChemistryCropSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.dismiss) private var dismiss
    @Environment(AppServices.self) private var services
    let source: SourceDocument
    var initialPage = 0
    let onSubmit: (ChemistryScope, Data, Bool) async throws -> Void
    var onSubmitBatch: (([(ChemistryScope, Data)], Bool, Bool) async throws -> Void)? = nil
    @State private var pageText = "1"
    @State private var page = 0
    @State private var image: NSImage?
    @State private var selection: CGRect?
    @State private var scope: ChemistryScope?
    @State private var payload: Data?
    @State private var crop: NSImage?
    @State private var queuedCrops: [QueuedCrop] = []
    @State private var enrich = true
    @State private var useVLMFallback = false
    @State private var busy = false
    @State private var error = ""

    private struct QueuedCrop: Identifiable {
        let id = UUID()
        let page: Int
        let scope: ChemistryScope
        let payload: Data
        let preview: NSImage?
        let rect: CGRect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SheetSpec.spacing) {
            Text("框选单个分子").font(SheetSpec.titleFont).foregroundStyle(palette.gray900)
            Text("在原文中拖选一枚完整分子。框选范围会单独上传，用于整页漏检或局部重试。")
                .font(SheetSpec.bodyFont).foregroundStyle(palette.gray600)
            HStack(spacing: 10) {
                FormTextField(text: $pageText, placeholder: "PDF 物理页码")
                    .frame(width: 110)
                    .accessibilityLabel("分子裁图页码").onSubmit { loadPage() }
                ToolbarButton(title: "载入页面", icon: "arrow.clockwise", disabled: busy) { loadPage() }
                Text(source.originalFileName).font(SheetSpec.captionFont).foregroundStyle(palette.gray600)
                    .lineLimit(1).truncationMode(.middle)
            }
            let sheetInner = max(280, SheetSpec.width(preferred: 640, containerWidth: containerWidth) - SheetSpec.padding * 2)
            let maxPageCanvasWidth = max(160, sheetInner - 200 - 20)
            HStack(alignment: .top, spacing: 20) {
                if let image {
                    let aspect = max(0.35, image.size.width / max(1, image.size.height))
                    let canvasHeight = min(380, maxPageCanvasWidth / aspect)
                    let canvasWidth = canvasHeight * aspect
                    GeometryReader { geometry in
                        Image(nsImage: image).resizable().scaledToFit()
                            .overlay(alignment: .topLeading) {
                                ForEach(Array(queuedCrops.enumerated()), id: \.element.id) { idx, item in
                                    if item.page == page {
                                        Rectangle().fill(palette.success.opacity(0.12))
                                            .overlay(Rectangle().strokeBorder(palette.success, lineWidth: 1.5))
                                            .overlay(alignment: .topLeading) {
                                                Text("#\(idx + 1)")
                                                    .font(.system(size: 10, weight: .bold)).monospacedDigit()
                                                    .foregroundStyle(palette.success.contrastingForeground)
                                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                                    .background(palette.success, in: Capsule(style: .continuous))
                                                    .padding(2)
                                            }
                                            .frame(width: item.rect.width, height: item.rect.height)
                                            .offset(x: item.rect.minX, y: item.rect.minY)
                                    }
                                }
                                if let selection {
                                    Rectangle().fill(palette.accent.opacity(0.15))
                                        .overlay(Rectangle().strokeBorder(palette.accent, lineWidth: 2))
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
                    }.frame(width: canvasWidth, height: canvasHeight)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("上传预览").font(SheetSpec.bodyFont.weight(.medium))
                    if let crop {
                        let previewShape = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                        Image(nsImage: crop).resizable().scaledToFit().padding(6)
                            .frame(width: 200, height: 155)
                            .background(previewShape.fill(Color.white.opacity(palette.dark ? 0.94 : 1)))
                            .overlay(previewShape.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                            .clipShape(previewShape)
                        Button("加入待提交队列 (#\(queuedCrops.count + 1))") {
                            enqueueCurrentSelection()
                        }
                        .controlSize(.small).readerAction()
                        .disabled(scope == nil || payload == nil || busy)
                    } else { Text("框选后显示实际上传图片").font(SheetSpec.captionFont).foregroundStyle(palette.gray500) }
                    if let scope {
                        Text("原文 P\(page + 1) · 当前选区\n\(scope.serviceOrigin)")
                            .font(SheetSpec.captionFont).foregroundStyle(palette.gray600)
                    }
                    if !queuedCrops.isEmpty {
                        Text("已排队 \(queuedCrops.count) 处裁切")
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(palette.gray700)
                        ScrollView {
                            FlowChips(spacing: 5) {
                                ForEach(Array(queuedCrops.enumerated()), id: \.element.id) { idx, item in
                                    HStack(spacing: 4) {
                                        Text("P\(item.page + 1) · #\(idx + 1)")
                                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                                        Button {
                                            queuedCrops.removeAll { $0.id == item.id }
                                        } label: {
                                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 7).padding(.vertical, 3.5)
                                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous))
                                }
                            }
                        }
                        .frame(maxHeight: 90)
                    }
                }.frame(width: 200, alignment: .leading)
                Spacer(minLength: 0)
            }
            Toggle("完成后整理分子身份与反应", isOn: $enrich).font(SheetSpec.bodyFont)
            Toggle("无二维结构时启用 VLM 兜底解析", isOn: $useVLMFallback).font(SheetSpec.bodyFont)
            if !error.isEmpty {
                Text(error).font(SheetSpec.captionFont).foregroundStyle(palette.danger).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Spacer()
                ToolbarButton(title: "取消", disabled: busy) { dismiss() }.keyboardShortcut(.cancelAction)
                let totalCount = queuedCrops.count + (scope != nil && payload != nil ? 1 : 0)
                ToolbarButton(title: "确认并识别 \(max(1, totalCount)) 张图片", icon: Ic.upload, kind: .primary, busy: busy,
                              disabled: (queuedCrops.isEmpty && (scope == nil || pageText != String(page + 1)))) {
                    var items = queuedCrops.map { ($0.scope, $0.payload) }
                    if let scope, let payload, pageText == String(page + 1) {
                        items.append((scope, payload))
                    }
                    guard !items.isEmpty else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            if let onSubmitBatch {
                                try await onSubmitBatch(items, enrich, useVLMFallback)
                            } else {
                                for item in items {
                                    try await onSubmit(item.0, item.1, enrich)
                                }
                            }
                            dismiss()
                        }
                        catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(palette.gray800)
        .padding(SheetSpec.padding)
        .frame(width: SheetSpec.width(preferred: 640, containerWidth: containerWidth))
        .environment(\.insideGlassPanel, true)
        .interactiveDismissDisabled(busy)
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

    private func enqueueCurrentSelection() {
        guard let scope, let payload, let selection else { return }
        queuedCrops.append(QueuedCrop(page: page, scope: scope, payload: payload, preview: crop, rect: selection))
        self.selection = nil
        self.scope = nil
        self.payload = nil
        self.crop = nil
    }
}
