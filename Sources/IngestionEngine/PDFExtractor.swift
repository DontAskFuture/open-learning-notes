import CoreGraphics
import CoreModels
import Foundation
import PDFKit
import Vision

/// Output of Tier 4 native `PDFKit` + Apple `Vision` OCR extraction (PRD FR-3.1).
public struct PDFExtractionResult: Sendable, Hashable {
    public let title: String
    public let markdown: String
    public let pageCount: Int
    /// 1-based page numbers where low/missing text density triggered Vision OCR fallback.
    public let ocrPageNumbers: [Int]

    public init(
        title: String,
        markdown: String,
        pageCount: Int,
        ocrPageNumbers: [Int]
    ) {
        self.title = title
        self.markdown = markdown
        self.pageCount = pageCount
        self.ocrPageNumbers = ocrPageNumbers
    }
}

/// Tier 4 native `PDFKit` extractor emitting `<!-- page:N -->` markers with automatic
/// Apple `Vision` (`VNRecognizeTextRequest` `.accurate`) OCR fallback for scanned/low-density pages.
public struct PDFExtractor: Sendable {
    /// Minimum non-whitespace character count per page before triggering Vision OCR fallback.
    public let minDirectTextCharsPerPage: Int
    /// Offscreen rasterization DPI for Vision OCR (`200...300` DPI per PRD FR-3.1).
    public let ocrRenderDPI: CGFloat
    /// Languages hinted to Vision OCR.
    public let recognitionLanguages: [String]

    public init(
        minDirectTextCharsPerPage: Int = 40,
        ocrRenderDPI: CGFloat = 200.0,
        recognitionLanguages: [String] = ["en-US"]
    ) {
        self.minDirectTextCharsPerPage = max(1, minDirectTextCharsPerPage)
        self.ocrRenderDPI = min(max(120.0, ocrRenderDPI), 300.0)
        self.recognitionLanguages = recognitionLanguages
    }

    /// Extracts canonical Markdown with `<!-- page:N -->` markers from a local PDF file URL.
    public func extract(
        fromFileURL fileURL: URL,
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor()
    ) throws -> PDFExtractionResult {
        guard let document = PDFDocument(url: fileURL) else {
            throw IngestionError.pdfExtractionFailed(
                path: fileURL.path,
                reason: "Unable to open PDF document at \(fileURL.lastPathComponent)"
            )
        }
        let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent
        return try extract(
            document: document,
            sourceIdentifier: fileURL.path,
            fallbackTitle: fallbackTitle,
            sectionProcessor: sectionProcessor
        )
    }

    /// Extracts canonical Markdown with `<!-- page:N -->` markers from raw PDF bytes.
    public func extract(
        fromData data: Data,
        sourceIdentifier: String,
        fallbackTitle: String? = nil,
        sectionProcessor: MarkdownSectionProcessor = MarkdownSectionProcessor()
    ) throws -> PDFExtractionResult {
        guard let document = PDFDocument(data: data) else {
            throw IngestionError.pdfExtractionFailed(
                path: sourceIdentifier,
                reason: "Invalid or corrupted PDF binary payload"
            )
        }
        return try extract(
            document: document,
            sourceIdentifier: sourceIdentifier,
            fallbackTitle: fallbackTitle,
            sectionProcessor: sectionProcessor
        )
    }

    private func extract(
        document: PDFDocument,
        sourceIdentifier: String,
        fallbackTitle: String?,
        sectionProcessor: MarkdownSectionProcessor
    ) throws -> PDFExtractionResult {
        let pageCount = document.pageCount
        guard pageCount > 0 else {
            throw IngestionError.pdfExtractionFailed(
                path: sourceIdentifier,
                reason: "PDF contains 0 pages"
            )
        }

        let metadataTitle = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var pageBlocks: [String] = []
        var ocrPages: [Int] = []
        var firstExtractedLine: String?

        for pageIndex in 0..<pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let oneBasedPage = pageIndex + 1

            let directText = cleanPDFText(page.string ?? "")
            let pageText: String

            if needsOCRFallback(for: directText) {
                if let ocrText = try performVisionOCR(on: page), !ocrText.isEmpty {
                    pageText = ocrText
                    ocrPages.append(oneBasedPage)
                } else {
                    pageText = directText
                }
            } else {
                pageText = directText
            }

            if firstExtractedLine == nil {
                firstExtractedLine = pageText
                    .components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first(where: { !$0.isEmpty })
            }

            var block = "<!-- page:\(oneBasedPage) -->"
            if !pageText.isEmpty {
                block += "\n\(pageText)"
            }
            pageBlocks.append(block)
        }

        let resolvedTitle: String
        if let metadataTitle, !metadataTitle.isEmpty {
            resolvedTitle = metadataTitle
        } else if let fallbackTitle, !fallbackTitle.isEmpty {
            resolvedTitle = fallbackTitle
        } else if let firstLine = firstExtractedLine, firstLine.count <= 120 {
            resolvedTitle = firstLine
        } else {
            resolvedTitle = "PDF Document"
        }

        let rawMarkdown = "# \(resolvedTitle)\n\n" + pageBlocks.joined(separator: "\n\n")
        let normalizedMarkdown = sectionProcessor.normalize(rawMarkdown, stripVolatileLines: false)

        return PDFExtractionResult(
            title: resolvedTitle,
            markdown: normalizedMarkdown,
            pageCount: pageCount,
            ocrPageNumbers: ocrPages
        )
    }

    private func needsOCRFallback(for directText: String) -> Bool {
        let nonWhitespace = directText.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        if nonWhitespace.count < minDirectTextCharsPerPage {
            return true
        }
        // Check alphanumeric readability ratio to catch garbled/broken font-encoding CID dumps
        let readable = nonWhitespace.filter {
            CharacterSet.alphanumerics.contains($0) || CharacterSet.punctuationCharacters.contains($0)
        }
        let ratio = Double(readable.count) / Double(max(1, nonWhitespace.count))
        return ratio < 0.65
    }

    private func performVisionOCR(on page: PDFPage) throws -> String? {
        guard let cgImage = renderPageToCGImage(page, dpi: ocrRenderDPI) else {
            return nil
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if !recognitionLanguages.isEmpty {
            request.recognitionLanguages = recognitionLanguages
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }

        // Vision normalized coordinates have origin at bottom-left: sort top-to-bottom (descending Y), then left-to-right.
        let sorted = observations.sorted { lhs, rhs in
            let yDiff = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
            if yDiff > 0.015 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        let lines = sorted.compactMap { observation in
            observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }

        return lines.isEmpty ? nil : cleanPDFText(lines.joined(separator: "\n"))
    }

    private func renderPageToCGImage(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        let mediaBox = page.bounds(for: .mediaBox)
        guard mediaBox.width > 0, mediaBox.height > 0 else { return nil }

        let scale = dpi / 72.0
        let pixelWidth = max(1, min(4096, Int((mediaBox.width * scale).rounded())))
        let pixelHeight = max(1, min(4096, Int((mediaBox.height * scale).rounded())))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // White opaque background improves OCR contrast on transparent PDF pages
        context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        context.interpolationQuality = .high
        context.scaleBy(
            x: CGFloat(pixelWidth) / mediaBox.width,
            y: CGFloat(pixelHeight) / mediaBox.height
        )
        context.translateBy(x: -mediaBox.origin.x, y: -mediaBox.origin.y)

        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    private func cleanPDFText(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = unified
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        var cleaned: [String] = []
        var blankRun = 0
        for line in lines {
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 {
                    cleaned.append("")
                }
            } else {
                blankRun = 0
                cleaned.append(line)
            }
        }
        return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
