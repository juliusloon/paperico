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
    @State private var useVLMFallback = false
    @State private var error = ""
    @State private var submitting = false
    @State private var thumbnails: [NSImage] = []

    var body: some View {
        VStack(alignment: .leading, spacing: SheetSpec.spacing) {
            Text("确认化学解析范围").font(SheetSpec.titleFont).foregroundStyle(palette.gray900)
            Text(source.originalFileName).font(SheetSpec.bodyFont).foregroundStyle(palette.gray600)
            DisclosureGroup("模型建议与依据") {
                ScrollView {
                    ForEach(recommendation.reasons, id: \.self) { Text($0).font(SheetSpec.bodyFont) }
                }.frame(maxHeight: 90)
            }
            HStack {
                FormTextField(text: $pageText, placeholder: "页码，例如 3,8-9；留空选择全部")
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
                        let thumbShape = RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous)
                        VStack(spacing: 6) {
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 125, height: 165)
                                .clipShape(thumbShape)
                                .overlay(thumbShape.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                            if let scope, scope.originalPages.indices.contains(index) {
                                Text("P\(scope.originalPages[index] + 1)").font(SheetSpec.captionFont)
                                    .foregroundStyle(palette.gray600)
                            }
                        }
                    }
                }
            }.frame(height: 192)
            if preparedText != pageText {
                Text("范围已更改，更新预览后才能提交。").font(SheetSpec.captionFont).foregroundStyle(palette.gray500)
            } else if let scope, scope.originalPages.count > thumbnails.count {
                Text("仅预览前 \(thumbnails.count) 页，共上传 \(scope.originalPages.count) 页。")
                    .font(SheetSpec.captionFont).foregroundStyle(palette.gray500)
            }
            Toggle("完成后整理分子身份与反应", isOn: $enrich).font(SheetSpec.bodyFont)
            Toggle("含 0 分子反应页时启用视觉模型补全", isOn: $useVLMFallback).font(SheetSpec.bodyFont)
                .disabled(!enrich)
            Text("分子身份与反应整理使用 \(settings.llmProfile.model) 模型（最多6批；批量自动识别最多4页），额度按实际页数计算。")
                .font(SheetSpec.captionFont).foregroundStyle(palette.gray500)
                .fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty {
                Text(error).font(SheetSpec.captionFont).foregroundStyle(palette.danger).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Spacer()
                ToolbarButton(title: "取消", disabled: submitting) { dismiss() }.keyboardShortcut(.cancelAction)
                ToolbarButton(title: "确认并解析 \(scope?.originalPages.count ?? 0) 页", icon: Ic.upload, kind: .primary,
                    busy: submitting, disabled: scope == nil || preparedText != pageText) {
                    guard let scope, let payload else { return }
                    submitting = true
                    Task {
                        defer { submitting = false }
                        do {
                            if enrich && useVLMFallback {
                                try await services.chemistry.submit(
                                    paperId: source.paperId,
                                    scope: scope,
                                    payload: payload,
                                    enrich: enrich,
                                    useVLMFallback: true
                                )
                            } else {
                                try await onSubmit(scope, payload, enrich)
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
        .frame(width: SheetSpec.width(preferred: 650, containerWidth: containerWidth))
        .environment(\.insideGlassPanel, true)
        .interactiveDismissDisabled(submitting)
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
