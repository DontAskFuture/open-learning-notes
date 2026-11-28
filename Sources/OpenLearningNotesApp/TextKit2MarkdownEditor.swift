import AppKit
import SwiftUI

/// Native AppKit `NSTextView` backed by **TextKit 2** (`usingTextLayoutManager: true`)
/// with dynamic Light/Dark theme adaptation and incremental Markdown, `[[wikilink]]`,
/// `prereq::`, and `[^cite_...]` syntax highlighting.
struct TextKit2MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var pendingInsertion: String?
    var colorScheme: ColorScheme
    var onTextEdited: (String) -> Void

    private struct EditorColors {
        let background: NSColor
        let bodyInk: NSColor
        let headingInk: NSColor
        let hashInk: NSColor
        let insertionPoint: NSColor
        let blockquoteInk: NSColor
        let blockquoteBg: NSColor
        let codeInk: NSColor
        let codeBg: NSColor
        let shorthandInk: NSColor
        let wikilinkInk: NSColor
        let wikilinkBg: NSColor
        let citationInk: NSColor
        let citationBg: NSColor

        static func forScheme(_ scheme: ColorScheme) -> EditorColors {
            if scheme == .dark {
                return EditorColors(
                    background: NSColor(srgbRed: 0.082, green: 0.088, blue: 0.104, alpha: 1.0), // #15171A
                    bodyInk: NSColor(srgbRed: 0.902, green: 0.914, blue: 0.933, alpha: 1.0),    // #E6E9EE
                    headingInk: NSColor(srgbRed: 0.976, green: 0.980, blue: 0.988, alpha: 1.0), // #F9FAFC
                    hashInk: NSColor(srgbRed: 0.420, green: 0.451, blue: 0.502, alpha: 1.0),    // #6B7280
                    insertionPoint: NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1.0),
                    blockquoteInk: NSColor(srgbRed: 0.612, green: 0.639, blue: 0.686, alpha: 1.0),
                    blockquoteBg: NSColor.white.withAlphaComponent(0.045),
                    codeInk: NSColor(srgbRed: 0.957, green: 0.447, blue: 0.714, alpha: 1.0),    // #F472B6
                    codeBg: NSColor.white.withAlphaComponent(0.075),
                    shorthandInk: NSColor(srgbRed: 0.655, green: 0.545, blue: 0.980, alpha: 1.0),
                    wikilinkInk: NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1.0),
                    wikilinkBg: NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 0.16),
                    citationInk: NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 1.0),
                    citationBg: NSColor(srgbRed: 0.388, green: 0.400, blue: 0.945, alpha: 0.20)
                )
            } else {
                return EditorColors(
                    background: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),       // #FFFFFF
                    bodyInk: NSColor(srgbRed: 0.067, green: 0.094, blue: 0.153, alpha: 1.0),    // #111827
                    headingInk: NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 1.0), // #0F172A
                    hashInk: NSColor(srgbRed: 0.612, green: 0.639, blue: 0.686, alpha: 1.0),    // #9CA3AF
                    insertionPoint: NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 1.0),
                    blockquoteInk: NSColor(srgbRed: 0.294, green: 0.333, blue: 0.388, alpha: 1.0),
                    blockquoteBg: NSColor(srgbRed: 0.976, green: 0.980, blue: 0.984, alpha: 1.0),
                    codeInk: NSColor(srgbRed: 0.745, green: 0.094, blue: 0.365, alpha: 1.0),    // #BE185D
                    codeBg: NSColor(srgbRed: 0.953, green: 0.957, blue: 0.965, alpha: 1.0),
                    shorthandInk: NSColor(srgbRed: 0.427, green: 0.157, blue: 0.851, alpha: 1.0),
                    wikilinkInk: NSColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 1.0),
                    wikilinkBg: NSColor(srgbRed: 0.937, green: 0.965, blue: 1.000, alpha: 1.0),
                    citationInk: NSColor(srgbRed: 0.263, green: 0.220, blue: 0.792, alpha: 1.0),
                    citationBg: NSColor(srgbRed: 0.933, green: 0.949, blue: 1.000, alpha: 1.0)
                )
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TextKit2MarkdownEditor
        weak var textView: NSTextView?
        var lastAppliedScheme: ColorScheme?
        var isApplyingProgrammaticUpdate: Bool = false

        init(parent: TextKit2MarkdownEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticUpdate,
                  let textView = notification.object as? NSTextView else { return }
            let current = textView.string
            applySyntaxHighlighting(to: textView, scheme: parent.colorScheme)
            parent.text = current
            parent.onTextEdited(current)
        }

        func applyThemeSurfaces(scrollView: NSScrollView, textView: NSTextView, scheme: ColorScheme) {
            let colors = EditorColors.forScheme(scheme)
            scrollView.backgroundColor = colors.background
            textView.backgroundColor = colors.background
            textView.insertionPointColor = colors.insertionPoint
            textView.textColor = colors.bodyInk

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = 6.0
            paragraphStyle.paragraphSpacing = 6.0
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: 14.5, weight: .regular),
                .foregroundColor: colors.bodyInk,
                .paragraphStyle: paragraphStyle
            ]
        }

        func applySyntaxHighlighting(to textView: NSTextView, scheme: ColorScheme) {
            guard let storage = textView.textStorage else { return }
            let colors = EditorColors.forScheme(scheme)
            let fullString = textView.string
            let nsText = fullString as NSString
            let fullRange = NSRange(location: 0, length: nsText.length)

            let baseFont = NSFont.systemFont(ofSize: 14.5, weight: .regular)
            let boldFont = NSFont.systemFont(ofSize: 14.5, weight: .semibold)
            let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
            let codeFont = NSFont.monospacedSystemFont(ofSize: 13.0, weight: .regular)
            let h1Font = NSFont.systemFont(ofSize: 22.0, weight: .bold)
            let h2Font = NSFont.systemFont(ofSize: 17.5, weight: .semibold)
            let h3Font = NSFont.systemFont(ofSize: 15.5, weight: .semibold)

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = 6.0
            paragraphStyle.paragraphSpacing = 6.0

            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: colors.bodyInk,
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
                    .foregroundColor: colors.headingInk
                ], range: match.range)
                storage.addAttribute(.foregroundColor, value: colors.hashInk, range: hashesRange)
            }

            // 2. Blockquotes
            highlightMatches(
                pattern: #"(?m)^>\s+.*$"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .foregroundColor: colors.blockquoteInk,
                    .backgroundColor: colors.blockquoteBg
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
                    .foregroundColor: colors.codeInk,
                    .backgroundColor: colors.codeBg
                ], range: match.range)
            }

            // 6. Typed shorthand prefixes (prereq::, contrasts::, part_of::, implements::)
            highlightMatches(
                pattern: #"\b(prereq|contrasts|part_of|implements)::"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold),
                    .foregroundColor: colors.shorthandInk
                ], range: match.range)
            }

            // 7. [[wikilinks]]
            highlightMatches(
                pattern: #"\[\[([^\]\n]+)\]\]"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .foregroundColor: colors.wikilinkInk,
                    .font: NSFont.systemFont(ofSize: 14.5, weight: .medium),
                    .backgroundColor: colors.wikilinkBg
                ], range: match.range)
            }

            // 8. Inline citation keys ([^cite_...])
            highlightMatches(
                pattern: #"\[\^([A-Za-z0-9_\-]+)\]"#,
                in: fullString,
                storage: storage
            ) { match in
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: 12.0, weight: .semibold),
                    .foregroundColor: colors.citationInk,
                    .backgroundColor: colors.citationBg
                ], range: match.range)
            }

            storage.endEditing()
            lastAppliedScheme = scheme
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

        // Explicitly use TextKit 2 (`usingTextLayoutManager: true`)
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
        textView.textContainerInset = NSSize(width: 36, height: 28)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)

        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.applyThemeSurfaces(scrollView: scrollView, textView: textView, scheme: colorScheme)
        context.coordinator.applySyntaxHighlighting(to: textView, scheme: colorScheme)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        let schemeChanged = context.coordinator.lastAppliedScheme != colorScheme
        if schemeChanged {
            context.coordinator.applyThemeSurfaces(scrollView: scrollView, textView: textView, scheme: colorScheme)
        }

        if textView.string != text {
            let savedSelection = textView.selectedRanges
            context.coordinator.isApplyingProgrammaticUpdate = true
            textView.string = text
            context.coordinator.applySyntaxHighlighting(to: textView, scheme: colorScheme)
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
        } else if schemeChanged {
            context.coordinator.isApplyingProgrammaticUpdate = true
            context.coordinator.applySyntaxHighlighting(to: textView, scheme: colorScheme)
            context.coordinator.isApplyingProgrammaticUpdate = false
        }

        if let insertion = pendingInsertion {
            context.coordinator.isApplyingProgrammaticUpdate = true
            let range = textView.selectedRange()
            textView.insertText(insertion, replacementRange: range)
            let updated = textView.string
            context.coordinator.applySyntaxHighlighting(to: textView, scheme: colorScheme)
            context.coordinator.isApplyingProgrammaticUpdate = false

            DispatchQueue.main.async {
                pendingInsertion = nil
                text = updated
                onTextEdited(updated)
            }
        }
    }
}
