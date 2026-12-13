import AppKit
import SwiftUI

/// TextKit lays out each native glass button as a text attachment, keeping
/// citations at their original location and wrapping them with the paragraph.
struct CitationInlineText: NSViewRepresentable {
    let markdown: String
    let fontSize: CGFloat
    let color: Color
    let validIds: Set<String>
    let onCitation: (String) -> Void
    var baseWeight: NSFont.Weight = .regular
    var mathSplitter = true
    var labels: [String: String] = [:]
    @Environment(\.palette) private var palette

    func makeNSView(context: Context) -> CitationSurface { CitationSurface() }
    func updateNSView(_ view: CitationSurface, context: Context) { view.configure(self) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CitationSurface, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.measure(width: width))
    }

    final class CitationSurface: NSView {
        private let textView = CitationTextView()
        private var signature = ""
        private var buttons: [(NSRange, NSHostingView<AnyView>)] = []
        private var onCitation: ((String) -> Void)?
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override init(frame: NSRect) {
            super.init(frame: frame)
            textView.drawsBackground = false
            textView.isEditable = false; textView.isSelectable = true; textView.isRichText = true
            textView.textContainerInset = .zero
            textView.textContainer?.lineFragmentPadding = 0
            textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false
            textView.textContainer?.widthTracksTextView = true
            addSubview(textView)
        }
        required init?(coder: NSCoder) { nil }

        fileprivate func configure(_ parent: CitationInlineText) {
            onCitation = parent.onCitation
            let key = "\(parent.markdown)|\(parent.fontSize)|\(parent.baseWeight.rawValue)|\(parent.mathSplitter)|\(parent.validIds.sorted())|\(parent.labels.sorted { $0.key < $1.key }.map { $0.key + $0.value })|\(NSColor(parent.color))|\(NSColor(parent.palette.accent))|\(parent.palette.dark)"
            guard signature != key else { return }
            signature = key
            buttons.forEach { $0.1.removeFromSuperview() }; buttons.removeAll()
            textView.citations = [:]
            let source = parent.mathSplitter ? InlineMathSplitter.inlineMathToCode(parent.markdown) : parent.markdown
            let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            let text = parsed.map { NSMutableAttributedString(attributedString: NSAttributedString($0)) } ?? NSMutableAttributedString(string: parent.markdown)
            let font = NSFont.systemFont(ofSize: parent.fontSize, weight: parent.baseWeight)
            let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 4
            text.addAttributes([.font:font,.foregroundColor:NSColor(parent.color),.paragraphStyle:paragraph],
                               range: NSRange(location: 0, length: text.length))
            text.enumerateAttribute(.inlinePresentationIntent, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                let intent = InlinePresentationIntent(rawValue: (value as? NSNumber)?.uintValue ?? 0)
                var traits: NSFontTraitMask = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
                if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
                if !traits.isEmpty { text.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: traits), range: range) }
                if intent.contains(.code) { text.addAttribute(.backgroundColor, value: NSColor(parent.palette.inlineCodeSurface), range: range) }
            }
            let pillShape = RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous)
            let pillFontSize = max(9.5, round(parent.fontSize * 0.78))
            let pillHeight = max(19, ceil(pillFontSize * 1.9))
            let baselineOffset = round((font.capHeight - pillHeight) / 2)
            var hostsByAttachment: [ObjectIdentifier: NSHostingView<AnyView>] = [:]
            for group in ChatCitation.groups(in: text.string, validIds: parent.validIds).reversed() {
                let intent = InlinePresentationIntent(rawValue: (text.attribute(.inlinePresentationIntent, at: group.range.location, effectiveRange: nil) as? NSNumber)?.uintValue ?? 0)
                guard !intent.contains(.code), text.attribute(.link, at: group.range.location, effectiveRange: nil) == nil else { continue }
                let replacement = NSMutableAttributedString()
                for id in group.blockIds {
                    let label = parent.labels[id] ?? ("证据 " + (id.split(separator: "-").last.map(String.init) ?? id))
                    let button = Button { [weak self] in self?.onCitation?(id) } label: {
                        Label(label, systemImage: "arrow.up.right")
                            .font(.system(size: pillFontSize, weight: .medium))
                            .foregroundStyle(parent.palette.accent)
                            .padding(.horizontal, 7)
                            .frame(height: pillHeight)
                            .background(pillShape.fill(parent.palette.accentSoft))
                            .overlay(pillShape.strokeBorder(parent.palette.accent.opacity(0.22), lineWidth: 0.5))
                            .contentShape(pillShape)
                    }.buttonStyle(.plain).accessibilityLabel("跳转到证据 " + id)
                    let host = NSHostingView(rootView: AnyView(
                        button
                            .environment(\.palette, parent.palette)
                            .environment(\.colorScheme, parent.palette.dark ? .dark : .light)
                    ))
                    let pillWidth = ceil(max(host.fittingSize.width, 28))
                    let attachment = NSTextAttachment()
                    attachment.attachmentCell = CitationCell(size: NSSize(width: pillWidth, height: pillHeight), baselineOffset: baselineOffset)
                    let attachmentKey = ObjectIdentifier(attachment)
                    hostsByAttachment[attachmentKey] = host
                    textView.citations[attachmentKey] = id
                    replacement.append(NSAttributedString(attachment: attachment))
                }
                text.replaceCharacters(in: group.range, with: replacement)
            }
            textView.textStorage?.setAttributedString(text)
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let attachment = value as? NSTextAttachment,
                      let host = hostsByAttachment[ObjectIdentifier(attachment)] else { return }
                addSubview(host); buttons.append((range, host))
            }
            needsLayout = true
            invalidateIntrinsicContentSize()
        }
        fileprivate func measure(width: CGFloat) -> CGFloat {
            textView.frame = CGRect(x: 0, y: 0, width: width, height: max(1,bounds.height))
            textView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            guard let manager = textView.layoutManager, let container = textView.textContainer else { return 1 }
            manager.ensureLayout(for: container)
            return ceil(manager.usedRect(for: container).height) + 1
        }
        override func layout() {
            super.layout()
            _ = measure(width: max(1,bounds.width))
            textView.frame = bounds
            guard let manager = textView.layoutManager, let container = textView.textContainer else { return }
            for (range,host) in buttons {
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                host.frame = manager.boundingRect(forGlyphRange: glyphs, in: container)
            }
        }
    }
}

private final class CitationCell: NSTextAttachmentCell {
    let size: NSSize
    let baselineOffset: CGFloat
    init(size: NSSize, baselineOffset: CGFloat) {
        self.size = size
        self.baselineOffset = baselineOffset
        super.init(textCell: "")
    }
    required init(coder: NSCoder) {
        size = coder.decodeSize(forKey: "citationSize")
        baselineOffset = coder.containsValue(forKey: "citationBaseline") ? CGFloat(coder.decodeDouble(forKey: "citationBaseline")) : -5
        super.init(coder: coder)
    }
    override func encode(with coder: NSCoder) {
        super.encode(with: coder)
        coder.encode(size, forKey: "citationSize")
        coder.encode(Double(baselineOffset), forKey: "citationBaseline")
    }
    override func cellSize() -> NSSize { size }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: baselineOffset) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
}

private final class CitationTextView: NSTextView {
    var citations: [ObjectIdentifier: String] = [:]
    override var mouseDownCanMoveWindow: Bool { false }
    override func copy(_ sender: Any?) {
        guard let storage = textStorage, selectedRange().length > 0 else { return }
        let selection = storage.attributedSubstring(from: selectedRange())
        var replacements: [(NSRange,String)] = []
        selection.enumerateAttribute(.attachment, in: NSRange(location: 0, length: selection.length)) { value, range, _ in
            if let attachment = value as? NSTextAttachment, let id = citations[ObjectIdentifier(attachment)] { replacements.append((range,"[" + id + "]")) }
        }
        let copy = NSMutableString(string: selection.string)
        for (range,id) in replacements.reversed() { copy.replaceCharacters(in: range, with: id) }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(copy as String, forType: .string)
    }
}
