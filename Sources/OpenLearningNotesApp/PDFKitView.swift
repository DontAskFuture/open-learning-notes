import AppKit
import PDFKit
import SwiftUI

/// Native AppKit `PDFView` wrapped for SwiftUI with programmatic page jumping and
/// verbatim citation excerpt highlighting (<100 ms verification jump, PRD §3.3 / FR-1.4).
struct PDFKitView: NSViewRepresentable {
    let data: Data
    var targetPageNumber: Int?
    var highlightQuote: String?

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
        pdfView.backgroundColor = .textBackgroundColor
        applyDocumentAndHighlight(to: pdfView, coordinator: context.coordinator)
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        applyDocumentAndHighlight(to: nsView, coordinator: context.coordinator)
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
