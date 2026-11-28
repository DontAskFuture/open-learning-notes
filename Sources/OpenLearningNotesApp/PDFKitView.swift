import AppKit
import PDFKit
import SwiftUI

/// Native AppKit `PDFView` wrapped for SwiftUI with adaptive Light/Dark background,
/// programmatic page jumping, and verbatim citation excerpt highlighting.
struct PDFKitView: NSViewRepresentable {
    let data: Data
    var targetPageNumber: Int?
    var highlightQuote: String?
    var colorScheme: ColorScheme = .light

    final class Coordinator {
        var lastDataHash: Int?
        var lastPageNumber: Int?
        var lastHighlightQuote: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        applyAppearance(to: pdfView)
        applyDocumentAndHighlight(to: pdfView, coordinator: context.coordinator)
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        applyAppearance(to: nsView)
        applyDocumentAndHighlight(to: nsView, coordinator: context.coordinator)
    }

    private func applyAppearance(to pdfView: PDFView) {
        pdfView.backgroundColor = colorScheme == .dark
            ? NSColor(srgbRed: 0.071, green: 0.075, blue: 0.086, alpha: 1.0) // #121316
            : NSColor(srgbRed: 0.976, green: 0.980, blue: 0.984, alpha: 1.0) // #F9FAFB
    }

    private func applyDocumentAndHighlight(to pdfView: PDFView, coordinator: Coordinator) {
        let currentHash = data.hashValue
        if coordinator.lastDataHash != currentHash {
            pdfView.document = PDFDocument(data: data)
            coordinator.lastDataHash = currentHash
            coordinator.lastPageNumber = nil
            coordinator.lastHighlightQuote = nil
        }

        guard let document = pdfView.document else { return }

        if coordinator.lastPageNumber != targetPageNumber {
            coordinator.lastPageNumber = targetPageNumber
            if let pageNum = targetPageNumber, pageNum >= 1, pageNum <= document.pageCount,
               let page = document.page(at: pageNum - 1) {
                pdfView.go(to: page)
            }
        }

        if coordinator.lastHighlightQuote != highlightQuote {
            coordinator.lastHighlightQuote = highlightQuote
            if let quote = highlightQuote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty {
                let probe = String(quote.prefix(80))
                let matches = document.findString(probe, withOptions: [.caseInsensitive])
                if let match = matches.first {
                    match.color = NSColor.systemIndigo.withAlphaComponent(0.32)
                    pdfView.setCurrentSelection(match, animate: true)
                    pdfView.scrollSelectionToVisible(nil)
                }
            }
        }
    }
}
