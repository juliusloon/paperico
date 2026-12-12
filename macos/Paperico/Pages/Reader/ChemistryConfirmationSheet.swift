import SwiftUI
import PDFKit

struct ChemistryConfirmationSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.dismiss) private var dismiss
    @Environment(AppServices.self) private var services
    @Environment(SettingsStore.self) private var settings
    let source: SourceDocument
    let recommendation: ChemistryRecommendation
    let onSubmit: (ChemistryScope, Data, Bool) async throws -> Void
    @State private var pageText = ""
    @State private var preparedText = ""
    @State private var scope: ChemistryScope?
    @State private var payload: Data?
    @State private var enrich = true
    @State private var error = ""
    @State private var submitting = false
    @State private var thumbnails: [NSImage] = []

    var body: some View {
        VStack(alignment: .leading, spacing: SheetSpec.spacing) {
            Text("确认化学解析范围").font(SheetSpec.titleFont)
            Text(source.originalFileName).font(SheetSpec.bodyFont).foregroundStyle(palette.gray600)
            DisclosureGroup("模型建议与依据") {
                ScrollView {
                    ForEach(recommendation.reasons, id: \.self) { Text($0).font(SheetSpec.bodyFont) }
                }.frame(maxHeight: 90)
            }
            HStack {
                TextField("页码，例如 3,8-9；留空选择全部", text: $pageText)
                    .textFieldStyle(.plain).padding(12).liquidInset(cornerRadius: 14)
                    .accessibilityLabel("化学解析页码范围").onSubmit { prepare() }
                ToolbarButton(title: "更新预览", icon: "arrow.clockwise") { prepare() }
            }
            if let scope {
                Text("将上传 \(scope.originalPages.count) 页 · \(scope.serviceOrigin)")
                    .font(SheetSpec.bodyFont).foregroundStyle(palette.gray700)
                Text("原文页码 \(scope.originalPages.map { String($0 + 1) }.joined(separator: ", "))").lineLimit(2)
                    .font(SheetSpec.captionFont).foregroundStyle(palette.gray500)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { index, image in
                        VStack {
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 125, height: 165)
                            if let scope, scope.originalPages.indices.contains(index) {
                                Text("P\(scope.originalPages[index] + 1)").font(.system(size: 12))
                            }
                        }
                    }
                }
            }.frame(height: 192)
            if preparedText != pageText { Text("范围已更改，更新预览后才能提交。").font(.caption).foregroundStyle(.secondary) }
            else if let scope, scope.originalPages.count > thumbnails.count { Text("仅预览前 \(thumbnails.count) 页，共上传 \(scope.originalPages.count) 页。").font(.caption) }
            Toggle("完成后整理反应与实验", isOn: $enrich)
            Text("实验整理使用当前配置的 \(settings.llmProfile.model) 模型，每份文档最多10批。化学额度按服务实际处理页数计算。")
                .font(SheetSpec.captionFont).foregroundStyle(palette.gray500)
            if !error.isEmpty { Text(error).font(SheetSpec.captionFont).foregroundStyle(palette.danger) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                ToolbarButton(title: "确认并解析 \(scope?.originalPages.count ?? 0) 页", icon: Ic.upload, kind: .primary,
                    busy: submitting, disabled: scope == nil || preparedText != pageText) {
                    guard let scope, let payload else { return }
                    submitting = true
                    Task {
                        defer { submitting = false }
                        do { try await onSubmit(scope, payload, enrich); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
        .padding(SheetSpec.padding)
        .frame(width: SheetSpec.width(preferred: 650, containerWidth: containerWidth))
        .task {
            pageText = recommendation.suggestedPages.map { String($0 + 1) }.joined(separator: ",")
            prepare()
        }
    }

    private func prepare() {
        error = ""
        do {
            let (value, bytes) = try services.chemistry.prepareScope(source: source, pageText: pageText)
            scope = value; payload = bytes; preparedText = pageText
            let pdf = PDFDocument(data: bytes)
            thumbnails = (0..<min(6, pdf?.pageCount ?? 0)).compactMap {
                pdf?.page(at: $0)?.thumbnail(of: CGSize(width: 250, height: 330), for: .mediaBox)
            }
        } catch { self.error = error.localizedDescription; scope = nil; payload = nil; thumbnails = [] }
    }
}
