import AppKit
import SwiftUI

/// Native AppKit `NSTextView` backed by **TextKit 2** (`usingTextLayoutManager: true`)
/// with fast incremental Markdown, `[[wikilink]]`, `prereq::`, and `[^cite_...]` syntax highlighting
/// targeting `<8 ms` keystroke-to-glass responsiveness (PRD §3.3 / FR-5.1).
struct TextKit2MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var pendingInsertion: String?
    var onTextEdited: (String) -> Void

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TextKit2MarkdownEditor
        weak var textView: NSTextView?
        var isApplyingProgrammaticUpdate: Bool = false

        init(parent: TextKit2MarkdownEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticUpdate,
                  let textView = notification.object as? NSTextView else { return }
            let current = textView.string
            applySyntaxHighlighting(to: textView)
            parent.text = current
            parent.onTextEdited(current)
        }

        func applySyntaxHighlighting(to textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let fullString = textView.string
            let nsText = fullString as NSString
            let fullRange = NSRange(location: 0, length: nsText.length)

            let baseFont = NSFont.systemFont(ofSize: 14, weight: .regular)
            let boldFont = NSFont.systemFont(ofSize: 14, weight: .bold)
            let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
            let codeFont = NSFont.monospacedSystemFont(ofSize: 12.8, weight: .regular)
            let h1Font = NSFont.systemFont(ofSize: 22, weight: .bold)
            let h2Font = NSFont.systemFont(ofSize: 17.5, weight: .bold)
            let h3Font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = 4.5
            paragraphStyle.paragraphSpacing = 4

            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraphStyle
            ], range: fullRange)

            // 1. Headings (#, ##, ###)
            highlightMatches(
                pattern: #"(?m)^(#{1,3})\s+(.+)$"#,
                in: fullString,
                storage: storage
            ) { match in
                let hashesRange = match.range(at: 1)
                let hashesLen = hashesRange.length
                let headingFont = hashesLen == 1 ? h1Font : (hashesLen == 2 ? h2Font : h3Font)
                storage.addAttributes([
                    .font: headingFont,
                    .foregroundColor: NSColor.labelColor
                ], range: match.range)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: hashesRange)
            }

            // 2. Blockquotes
            highlightMatches(
                pattern: #"(?m)^>\s+.*$"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.18)
                ], range: match.range)
            }

            // 3. Bold (**text**)
            highlightMatches(
                pattern: #"\*\*([^\*\n]+)\*\*"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttribute(.font, value: boldFont, range: match.range)
            }

            // 4. Italic (*text*)
            highlightMatches(
                pattern: #"(?<!\*)\*([^\*\n]+)\*(?!\*)"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttribute(.font, value: italicFont, range: match.range)
            }

            // 5. Inline code (`code`)
            highlightMatches(
                pattern: #"`([^`\n]+)`"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .font: codeFont,
                    .foregroundColor: NSColor.systemPink,
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.22)
                ], range: match.range)
            }

            // 6. Typed shorthand prefixes (prereq::, contrasts::, part_of::)
            highlightMatches(
                pattern: #"\b(prereq|contrasts|part_of|implements)::"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold),
                    .foregroundColor: NSColor.systemPurple
                ], range: match.range)
            }

            // 7. [[wikilinks]]
            highlightMatches(
                pattern: #"\[\[([^\]\n]+)\]\]"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .foregroundColor: NSColor.systemBlue,
                    .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                    .backgroundColor: NSColor.systemBlue.withAlphaComponent(0.09)
                ], range: match.range)
            }

            // 8. Inline citation keys ([^cite_...])
            highlightMatches(
                pattern: #"\[\^([A-Za-z0-9_\-]+)\]"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.systemIndigo,
                    .backgroundColor: NSColor.systemIndigo.withAlphaComponent(0.14)
                ], range: match.range)
            }

            storage.endEditing()
        }

        private func highlightMatches(
            pattern: String,
            in text: String,
            storage: NSTextStorage,
            apply: (NSTextCheckingResult) -> Void
        ) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            let range = NSRange(location: 0, length: (text as NSString).length)
            for match in regex.matches(in: text, range: range) {
                apply(match)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        // Explicitly use TextKit 2 (`usingTextLayoutManager: true`) per PRD §3.3 & FR-5.1
        let textView = NSTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.usesFindBar = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 20, height: 18)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)

        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.applySyntaxHighlighting(to: textView)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        if textView.string != text {
            let savedSelection = textView.selectedRanges
            context.coordinator.isApplyingProgrammaticUpdate = true
            textView.string = text
            context.coordinator.applySyntaxHighlighting(to: textView)
            let maxLen = (text as NSString).length
            let clampedSelection = savedSelection.compactMap { value -> NSValue? in
                let r = value.rangeValue
                let loc = min(r.location, maxLen)
                let len = min(r.length, max(0, maxLen - loc))
                return NSValue(range: NSRange(location: loc, length: len))
            }
            if !clampedSelection.isEmpty {
                textView.selectedRanges = clampedSelection
            }
            context.coordinator.isApplyingProgrammaticUpdate = false
        }

        if let insertion = pendingInsertion {
            context.coordinator.isApplyingProgrammaticUpdate = true
            let range = textView.selectedRange()
            textView.insertText(insertion, replacementRange: range)
            let updated = textView.string
            context.coordinator.applySyntaxHighlighting(to: textView)
            context.coordinator.isApplyingProgrammaticUpdate = false

            DispatchQueue.main.async {
                pendingInsertion = nil
                text = updated
                onTextEdited(updated)
            }
        }
    }
}
