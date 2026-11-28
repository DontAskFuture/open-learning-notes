import AppKit
import Foundation

/// In-process Retina `NSWindow` screenshot utility for automated visual verification (`--screenshot-out`).
/// Renders the live window view hierarchy (including SwiftUI `Canvas`, AppKit TextKit 2 `NSTextView`,
/// `PDFView`, and window titlebar chrome) without requiring macOS Screen Recording TCC permissions.
@MainActor
enum WindowSnapshotter {
    static func captureMainWindow(to outputURL: URL) throws {
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible })
                ?? NSApp.windows.first(where: { $0.canBecomeMain })
                ?? NSApp.keyWindow
                ?? NSApp.windows.first
        else {
            throw NSError(
                domain: "OpenLearningNotes.WindowSnapshotter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No active NSWindow found to snapshot."]
            )
        }

        // Ensure layout and display passes are fully flushed before rasterization
        window.displayIfNeeded()
        let rootView = window.contentView?.superview ?? window.contentView
        guard let targetView = rootView else {
            throw NSError(
                domain: "OpenLearningNotes.WindowSnapshotter",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "NSWindow has no contentView to snapshot."]
            )
        }
        targetView.layoutSubtreeIfNeeded()
        targetView.displayIfNeeded()

        let bounds = targetView.bounds
        guard bounds.width > 1, bounds.height > 1 else {
            throw NSError(
                domain: "OpenLearningNotes.WindowSnapshotter",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Window bounds are empty (\(bounds))."]
            )
        }

        guard let rep = targetView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(
                domain: "OpenLearningNotes.WindowSnapshotter",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Failed to allocate NSBitmapImageRep for window capture."]
            )
        }

        // Rasterize live AppKit + SwiftUI view hierarchy into the bitmap rep
        targetView.cacheDisplay(in: bounds, to: rep)

        // If an attached sheet (e.g. Settings or Command Palette) is active, composite it centered on top
        if let sheet = window.attachedSheet,
           let sheetView = sheet.contentView?.superview ?? sheet.contentView {
            sheetView.layoutSubtreeIfNeeded()
            sheetView.displayIfNeeded()
            let sheetBounds = sheetView.bounds
            if sheetBounds.width > 1, sheetBounds.height > 1,
               let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sheetBounds) {
                sheetView.cacheDisplay(in: sheetBounds, to: sheetRep)
                if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    // Subtle modal dim scrim
                    NSColor.black.withAlphaComponent(0.22).setFill()
                    bounds.fill()
                    let originX = (bounds.width - sheetBounds.width) / 2.0
                    let originY = (bounds.height - sheetBounds.height) / 2.0
                    let destRect = NSRect(x: originX, y: originY, width: sheetBounds.width, height: sheetBounds.height)
                    sheetRep.draw(in: destRect)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "OpenLearningNotes.WindowSnapshotter",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG data from captured bitmap."]
            )
        }

        let parentDir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try pngData.write(to: outputURL, options: .atomic)
    }
}
