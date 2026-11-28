#!/usr/bin/env swift
// Generates the macOS AppIcon.icns for open-learning-notes.
//
// Usage:
//   swift scripts/generate-app-icon.swift [output.icns]
//   swift scripts/generate-app-icon.swift --output build/AppIcon.icns [--preview-png /tmp/preview.png]
//
// Design:
//   macOS continuous squircle in deep midnight/indigo slate with specular rim,
//   housing a crisp open notebook glyph anchored beneath a luminous emerald/cyan
//   interconnected prerequisite knowledge-graph constellation.

import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - CLI Argument Parsing

struct CLIOptions {
    var outputPath: String = "build/AppIcon.icns"
    var previewPNGPath: String? = nil
}

func parseArguments(_ args: [String]) -> CLIOptions {
    var options = CLIOptions()
    var positional: [String] = []
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-o", "--output":
            i += 1
            guard i < args.count else {
                fputs("error: missing value for \(arg)\n", stderr)
                exit(2)
            }
            options.outputPath = args[i]
        case "--preview-png":
            i += 1
            guard i < args.count else {
                fputs("error: missing value for --preview-png\n", stderr)
                exit(2)
            }
            options.previewPNGPath = args[i]
        case "-h", "--help":
            print(
                """
                Usage: generate-app-icon.swift [output.icns] [--output <path>] [--preview-png <path>]

                Generates a macOS AppIcon.icns using CoreGraphics + ImageIO + iconutil.
                Default output path: build/AppIcon.icns
                """
            )
            exit(0)
        default:
            if arg.hasPrefix("-") {
                fputs("error: unknown option '\(arg)'\n", stderr)
                exit(2)
            }
            positional.append(arg)
        }
        i += 1
    }
    if let firstPositional = positional.first {
        options.outputPath = firstPositional
    }
    return options
}

// MARK: - Color & Geometry Helpers

let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: sRGBColorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

/// Builds Apple's exact native macOS continuous-corner squircle inside `rect`
/// (`cornerRadius = 22.37%` of tile width, matching macOS Sequoia HIG Dock icons).
func makeSquirclePath(in rect: CGRect, cornerRatio: CGFloat = 0.2237) -> CGPath {
    let radius = min(rect.width, rect.height) * cornerRatio
    return RoundedRectangle(cornerRadius: radius, style: .continuous)
        .path(in: rect)
        .cgPath
}

func drawLinearGradient(
    in ctx: CGContext,
    colors: [CGColor],
    locations: [CGFloat],
    start: CGPoint,
    end: CGPoint
) {
    guard let gradient = CGGradient(
        colorsSpace: sRGBColorSpace,
        colors: colors as CFArray,
        locations: locations
    ) else { return }
    ctx.drawLinearGradient(
        gradient,
        start: start,
        end: end,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

func drawRadialGlow(
    in ctx: CGContext,
    center: CGPoint,
    radius: CGFloat,
    innerColor: CGColor,
    midColor: CGColor? = nil,
    outerColor: CGColor
) {
    let colors: [CGColor]
    let locations: [CGFloat]
    if let midColor {
        colors = [innerColor, midColor, outerColor]
        locations = [0.0, 0.42, 1.0]
    } else {
        colors = [innerColor, outerColor]
        locations = [0.0, 1.0]
    }
    guard let gradient = CGGradient(
        colorsSpace: sRGBColorSpace,
        colors: colors as CFArray,
        locations: locations
    ) else { return }
    ctx.drawRadialGradient(
        gradient,
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: radius,
        options: [.drawsAfterEndLocation]
    )
}

// MARK: - Knowledge Graph & Open Notebook Artwork (1024x1024 Design Space)

struct GraphNode {
    let x: CGFloat
    let y: CGFloat
    let radius: CGFloat
    let coreColor: CGColor
    let haloColor: CGColor
    let ringColor: CGColor
    let isHero: Bool
}

struct GraphEdge {
    let from: Int
    let to: Int
    let primary: Bool
}

/// Renders the open-learning-notes macOS icon in standard CoreGraphics bottom-left coordinates
/// normalized onto a 1024x1024 virtual canvas and scaled cleanly to `pixelSize x pixelSize`.
func renderIcon(pixelSize: Int) -> CGImage? {
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Scale virtual 1024x1024 design space into target pixel grid.
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let isTiny = pixelSize <= 32
    let isSmall = pixelSize <= 64
    let strokeBoost: CGFloat = isTiny ? 1.55 : (isSmall ? 1.2 : 1.0)

    // macOS Sequoia HIG squircle bounds: 824x824 centered in 1024x1024 canvas.
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeSquirclePath(in: tileRect)

    // 1. Soft macOS Dock ambient drop shadow behind the squircle
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14 * scale),
        blur: 24 * scale,
        color: rgba(2, 6, 20, 0.44)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(10, 15, 32, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip to squircle for all interior layers
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 2a. Deep midnight-to-indigo slate base gradient (top-left -> bottom-right)
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(10, 17, 36, 1.0),   // Deep midnight navy
            rgba(16, 25, 56, 1.0),   // Rich indigo slate
            rgba(23, 31, 68, 1.0),   // Luminous deep indigo
            rgba(11, 20, 42, 1.0)    // Anchored slate base
        ],
        locations: [0.0, 0.38, 0.74, 1.0],
        start: CGPoint(x: 160, y: 924),
        end: CGPoint(x: 864, y: 100)
    )

    // 2b. Atmospheric aurora glows behind the constellation & notebook spine
    drawRadialGlow(
        in: ctx,
        center: CGPoint(x: 512, y: 650),
        radius: 390,
        innerColor: rgba(16, 185, 129, 0.24), // Emerald nebula
        midColor: rgba(6, 182, 212, 0.13),    // Cyan halo
        outerColor: rgba(6, 182, 212, 0.0)
    )
    drawRadialGlow(
        in: ctx,
        center: CGPoint(x: 690, y: 740),
        radius: 290,
        innerColor: rgba(56, 189, 248, 0.16), // Sky cyan accent
        outerColor: rgba(56, 189, 248, 0.0)
    )
    drawRadialGlow(
        in: ctx,
        center: CGPoint(x: 310, y: 310),
        radius: 340,
        innerColor: rgba(99, 102, 241, 0.20), // Indigo depth accent
        outerColor: rgba(99, 102, 241, 0.0)
    )
    drawRadialGlow(
        in: ctx,
        center: CGPoint(x: 512, y: 390),
        radius: 250,
        innerColor: rgba(34, 211, 238, 0.22), // Spine upwelling glow
        outerColor: rgba(34, 211, 238, 0.0)
    )

    // 2c. Subtle precision coordinate dot matrix (skipped on tiny icons for crispness)
    if !isSmall {
        ctx.saveGState()
        let gridStep: CGFloat = 56
        var gx: CGFloat = 156
        while gx <= 868 {
            var gy: CGFloat = 156
            while gy <= 868 {
                let dx = gx - 512
                let dy = gy - 540
                let dist = sqrt(dx * dx + dy * dy)
                let fade = max(0.0, 1.0 - dist / 430.0)
                if fade > 0.05 {
                    ctx.setFillColor(rgba(148, 163, 184, 0.10 * fade))
                    ctx.fillEllipse(in: CGRect(x: gx - 1.6, y: gy - 1.6, width: 3.2, height: 3.2))
                }
                gy += gridStep
            }
            gx += gridStep
        }
        ctx.restoreGState()
    }

    // 3. Interconnected Knowledge-Graph Constellation (Prerequisite DAG rising from notebook)
    let nodes: [GraphNode] = [
        // 0: Spine root anchor (where notebook meets graph)
        GraphNode(
            x: 512, y: 458, radius: 18,
            coreColor: rgba(34, 211, 238, 1.0),
            haloColor: rgba(34, 211, 238, 0.45),
            ringColor: rgba(207, 250, 254, 0.95),
            isHero: false
        ),
        // 1: Left mid concept (emerald)
        GraphNode(
            x: 344, y: 564, radius: 24,
            coreColor: rgba(16, 185, 129, 1.0),
            haloColor: rgba(16, 185, 129, 0.46),
            ringColor: rgba(167, 243, 208, 0.95),
            isHero: false
        ),
        // 2: Right mid concept (cyan)
        GraphNode(
            x: 682, y: 572, radius: 24,
            coreColor: rgba(34, 211, 238, 1.0),
            haloColor: rgba(34, 211, 238, 0.46),
            ringColor: rgba(207, 250, 254, 0.95),
            isHero: false
        ),
        // 3: Hero apex mastery concept (luminous emerald-mint)
        GraphNode(
            x: 512, y: 742, radius: 34,
            coreColor: rgba(16, 185, 129, 1.0),
            haloColor: rgba(52, 211, 153, 0.60),
            ringColor: rgba(236, 253, 245, 1.0),
            isHero: true
        ),
        // 4: Upper-left constellation satellite (sky cyan)
        GraphNode(
            x: 312, y: 716, radius: 17,
            coreColor: rgba(56, 189, 248, 1.0),
            haloColor: rgba(56, 189, 248, 0.42),
            ringColor: rgba(224, 242, 254, 0.90),
            isHero: false
        ),
        // 5: Upper-right constellation satellite (mint emerald)
        GraphNode(
            x: 714, y: 722, radius: 19,
            coreColor: rgba(52, 211, 153, 1.0),
            haloColor: rgba(52, 211, 153, 0.44),
            ringColor: rgba(209, 250, 229, 0.92),
            isHero: false
        ),
        // 6: Far-left outer node (soft indigo-cyan)
        GraphNode(
            x: 238, y: 604, radius: 13,
            coreColor: rgba(129, 140, 248, 1.0),
            haloColor: rgba(129, 140, 248, 0.36),
            ringColor: rgba(224, 231, 255, 0.85),
            isHero: false
        ),
        // 7: Far-right outer node (sky cyan)
        GraphNode(
            x: 786, y: 616, radius: 13,
            coreColor: rgba(56, 189, 248, 1.0),
            haloColor: rgba(56, 189, 248, 0.36),
            ringColor: rgba(224, 242, 254, 0.85),
            isHero: false
        ),
        // 8: Center bridge concept (emerald-cyan)
        GraphNode(
            x: 512, y: 598, radius: 21,
            coreColor: rgba(20, 184, 166, 1.0),
            haloColor: rgba(45, 212, 191, 0.48),
            ringColor: rgba(204, 251, 241, 0.95),
            isHero: false
        )
    ]

    let edges: [GraphEdge] = [
        // Core DAG paths from open notebook spine -> concepts -> apex mastery
        GraphEdge(from: 0, to: 1, primary: true),
        GraphEdge(from: 0, to: 2, primary: true),
        GraphEdge(from: 0, to: 8, primary: true),
        GraphEdge(from: 1, to: 8, primary: true),
        GraphEdge(from: 2, to: 8, primary: true),
        GraphEdge(from: 1, to: 3, primary: true),
        GraphEdge(from: 2, to: 3, primary: true),
        GraphEdge(from: 8, to: 3, primary: true),
        // Secondary constellation cross-links
        GraphEdge(from: 1, to: 4, primary: false),
        GraphEdge(from: 4, to: 3, primary: false),
        GraphEdge(from: 2, to: 5, primary: false),
        GraphEdge(from: 5, to: 3, primary: false),
        GraphEdge(from: 6, to: 1, primary: false),
        GraphEdge(from: 6, to: 4, primary: false),
        GraphEdge(from: 7, to: 2, primary: false),
        GraphEdge(from: 7, to: 5, primary: false)
    ]

    // 3a. Soft luminous edge halos + crisp vector constellation strokes
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    for edge in edges {
        // On tiny 16px icons, keep primary structural DAG edges clean and omit outer satellites
        if isTiny && !edge.primary { continue }
        let a = nodes[edge.from]
        let b = nodes[edge.to]
        let p1 = CGPoint(x: a.x, y: a.y)
        let p2 = CGPoint(x: b.x, y: b.y)

        // Outer soft glow pass
        ctx.saveGState()
        ctx.setStrokeColor(edge.primary ? rgba(34, 211, 238, 0.24) : rgba(56, 189, 248, 0.14))
        ctx.setLineWidth((edge.primary ? 14.0 : 9.0) * strokeBoost)
        ctx.move(to: p1)
        ctx.addLine(to: p2)
        ctx.strokePath()
        ctx.restoreGState()

        // Crisp luminous core stroke using a linear gradient along the edge
        ctx.saveGState()
        let linePath = CGMutablePath()
        linePath.move(to: p1)
        linePath.addLine(to: p2)
        let stroked = linePath.copy(
            strokingWithWidth: (edge.primary ? 5.2 : 3.2) * strokeBoost,
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )
        ctx.addPath(stroked)
        ctx.clip()
        drawLinearGradient(
            in: ctx,
            colors: edge.primary
                ? [rgba(34, 211, 238, 0.92), rgba(52, 211, 153, 0.96)]
                : [rgba(125, 211, 252, 0.52), rgba(110, 231, 183, 0.58)],
            locations: [0.0, 1.0],
            start: p1,
            end: p2
        )
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // 3b. Constellation Nodes (halo + solid orb + crisp ring + specular catchlight)
    for (idx, node) in nodes.enumerated() {
        if isTiny && (idx == 6 || idx == 7) { continue }
        let center = CGPoint(x: node.x, y: node.y)
        let r = node.radius * (isTiny ? 1.18 : 1.0)

        // Outer halo
        drawRadialGlow(
            in: ctx,
            center: center,
            radius: r * (node.isHero ? 3.2 : 2.5),
            innerColor: node.haloColor,
            outerColor: rgba(16, 185, 129, 0.0)
        )

        // Hero pulsing mastery ring (echoes PRD FR-5.3 mastery/constellation aesthetic)
        if node.isHero && !isTiny {
            ctx.saveGState()
            ctx.setStrokeColor(rgba(110, 231, 183, 0.36))
            ctx.setLineWidth(3.0 * strokeBoost)
            let ringR = r * 1.48
            ctx.strokeEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
            ctx.restoreGState()
        }

        // Core filled orb
        ctx.saveGState()
        let orbRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.addEllipse(in: orbRect)
        ctx.clip()
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: center.x - r * 0.25, y: center.y + r * 0.28),
            radius: r * 1.35,
            innerColor: rgba(240, 253, 250, 0.95),
            midColor: node.coreColor,
            outerColor: rgba(6, 78, 59, 0.95)
        )
        ctx.restoreGState()

        // Crisp luminous rim
        ctx.saveGState()
        ctx.setStrokeColor(node.ringColor)
        ctx.setLineWidth((node.isHero ? 3.4 : 2.4) * strokeBoost)
        ctx.strokeEllipse(in: orbRect)
        ctx.restoreGState()
    }

    // 4. Open Notebook Glyph (Anchored in lower half of the squircle)
    drawOpenNotebook(in: ctx, isTiny: isTiny, isSmall: isSmall, strokeBoost: strokeBoost)

    // 5. Top specular glass sheen + crisp inner squircle rim highlight
    ctx.saveGState()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(255, 255, 255, 0.13),
            rgba(255, 255, 255, 0.03),
            rgba(255, 255, 255, 0.0)
        ],
        locations: [0.0, 0.22, 0.45],
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 460)
    )
    ctx.restoreGState()

    // Inner specular border along squircle perimeter
    ctx.saveGState()
    let borderRect = tileRect.insetBy(dx: 2.5, dy: 2.5)
    let borderPath = makeSquirclePath(in: borderRect)
    let strokedBorder = borderPath.copy(
        strokingWithWidth: 5.0,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 4
    )
    ctx.addPath(strokedBorder)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(186, 230, 253, 0.42),
            rgba(56, 189, 248, 0.18),
            rgba(16, 185, 129, 0.22),
            rgba(15, 23, 42, 0.40)
        ],
        locations: [0.0, 0.35, 0.72, 1.0],
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100)
    )
    ctx.restoreGState()

    // Restore squircle clip
    ctx.restoreGState()

    return ctx.makeImage()
}

/// Draws the clean, luminous open notebook silhouette in the lower portion of the icon.
func drawOpenNotebook(in ctx: CGContext, isTiny: Bool, isSmall: Bool, strokeBoost: CGFloat) {
    let spineX: CGFloat = 512
    let spineTopY: CGFloat = 418
    let spineBotY: CGFloat = 216

    // 4a. Subtle page-stack base cover underneath the open spread
    let coverPath = CGMutablePath()
    coverPath.move(to: CGPoint(x: 204, y: 244))
    coverPath.addQuadCurve(to: CGPoint(x: spineX, y: 196), control: CGPoint(x: 356, y: 256))
    coverPath.addQuadCurve(to: CGPoint(x: 820, y: 244), control: CGPoint(x: 668, y: 256))
    coverPath.addLine(to: CGPoint(x: 806, y: 220))
    coverPath.addQuadCurve(to: CGPoint(x: spineX, y: 178), control: CGPoint(x: 664, y: 234))
    coverPath.addQuadCurve(to: CGPoint(x: 218, y: 220), control: CGPoint(x: 360, y: 234))
    coverPath.closeSubpath()

    ctx.saveGState()
    ctx.addPath(coverPath)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(14, 116, 144, 0.55),
            rgba(6, 95, 70, 0.65),
            rgba(14, 116, 144, 0.55)
        ],
        locations: [0.0, 0.5, 1.0],
        start: CGPoint(x: 204, y: 220),
        end: CGPoint(x: 820, y: 220)
    )
    ctx.restoreGState()

    // 4b. Left Open Page Path
    let leftPage = CGMutablePath()
    leftPage.move(to: CGPoint(x: spineX, y: spineTopY))
    leftPage.addCurve(
        to: CGPoint(x: 232, y: 452),
        control1: CGPoint(x: 438, y: 468),
        control2: CGPoint(x: 326, y: 472)
    )
    leftPage.addQuadCurve(to: CGPoint(x: 218, y: 436), control: CGPoint(x: 220, y: 450))
    leftPage.addLine(to: CGPoint(x: 218, y: 258))
    leftPage.addQuadCurve(to: CGPoint(x: 234, y: 244), control: CGPoint(x: 218, y: 245))
    leftPage.addCurve(
        to: CGPoint(x: spineX, y: spineBotY),
        control1: CGPoint(x: 334, y: 268),
        control2: CGPoint(x: 444, y: 262)
    )
    leftPage.closeSubpath()

    // 4c. Right Open Page Path (mirrored across x = 512)
    let rightPage = CGMutablePath()
    rightPage.move(to: CGPoint(x: spineX, y: spineTopY))
    rightPage.addCurve(
        to: CGPoint(x: 792, y: 452),
        control1: CGPoint(x: 586, y: 468),
        control2: CGPoint(x: 698, y: 472)
    )
    rightPage.addQuadCurve(to: CGPoint(x: 806, y: 436), control: CGPoint(x: 804, y: 450))
    rightPage.addLine(to: CGPoint(x: 806, y: 258))
    rightPage.addQuadCurve(to: CGPoint(x: 790, y: 244), control: CGPoint(x: 806, y: 245))
    rightPage.addCurve(
        to: CGPoint(x: spineX, y: spineBotY),
        control1: CGPoint(x: 690, y: 268),
        control2: CGPoint(x: 580, y: 262)
    )
    rightPage.closeSubpath()

    // Soft drop shadow behind open notebook pages
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgba(2, 6, 23, 0.55))
    ctx.setFillColor(rgba(15, 23, 42, 0.92))
    ctx.addPath(leftPage)
    ctx.fillPath()
    ctx.addPath(rightPage)
    ctx.fillPath()
    ctx.restoreGState()

    // Fill Left Page with frosted midnight-slate glass + gentle cyan inner sheen
    ctx.saveGState()
    ctx.addPath(leftPage)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(30, 41, 78, 0.96),
            rgba(22, 34, 66, 0.96),
            rgba(15, 27, 54, 0.98)
        ],
        locations: [0.0, 0.55, 1.0],
        start: CGPoint(x: 218, y: 460),
        end: CGPoint(x: spineX, y: 220)
    )
    // Gutter shadow along central spine on left page
    drawLinearGradient(
        in: ctx,
        colors: [rgba(2, 6, 23, 0.0), rgba(2, 6, 23, 0.34)],
        locations: [0.0, 1.0],
        start: CGPoint(x: 450, y: 340),
        end: CGPoint(x: spineX, y: 340)
    )
    ctx.restoreGState()

    // Fill Right Page with slightly brighter luminous slate-teal gradient
    ctx.saveGState()
    ctx.addPath(rightPage)
    ctx.clip()
    drawLinearGradient(
        in: ctx,
        colors: [
            rgba(24, 39, 74, 0.96),
            rgba(32, 50, 88, 0.95),
            rgba(19, 34, 64, 0.98)
        ],
        locations: [0.0, 0.50, 1.0],
        start: CGPoint(x: spineX, y: 220),
        end: CGPoint(x: 806, y: 460)
    )
    // Gutter shadow along central spine on right page
    drawLinearGradient(
        in: ctx,
        colors: [rgba(2, 6, 23, 0.30), rgba(2, 6, 23, 0.0)],
        locations: [0.0, 1.0],
        start: CGPoint(x: spineX, y: 340),
        end: CGPoint(x: 574, y: 340)
    )
    ctx.restoreGState()

    // 4d. Stylized grounded note lines & inline citation pill bars inside pages (omitted at 16-32px)
    if !isSmall {
        ctx.saveGState()
        ctx.setLineCap(.round)

        // Left page curved note lines (subtle slate-cyan)
        let leftLines: [(CGFloat, CGFloat, CGFloat, CGColor)] = [
            (394, 272, 444, rgba(148, 163, 184, 0.42)),
            (352, 272, 424, rgba(56, 189, 248, 0.56)),  // Citation highlight bar
            (310, 272, 452, rgba(148, 163, 184, 0.36))
        ]
        for (yBase, xStart, xEnd, color) in leftLines {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(9.0)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: xStart, y: yBase + 10))
            p.addQuadCurve(
                to: CGPoint(x: xEnd, y: yBase - 6),
                control: CGPoint(x: (xStart + xEnd) * 0.52, y: yBase + 16)
            )
            ctx.addPath(p)
            ctx.strokePath()
        }

        // Right page curved note lines + emerald verified-citation pill
        let rightLines: [(CGFloat, CGFloat, CGFloat, CGColor)] = [
            (394, 580, 750, rgba(52, 211, 153, 0.68)),  // Verified emerald citation line
            (352, 580, 728, rgba(148, 163, 184, 0.40)),
            (310, 580, 750, rgba(148, 163, 184, 0.34))
        ]
        for (yBase, xStart, xEnd, color) in rightLines {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(9.0)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: xStart, y: yBase - 6))
            p.addQuadCurve(
                to: CGPoint(x: xEnd, y: yBase + 10),
                control: CGPoint(x: (xStart + xEnd) * 0.48, y: yBase + 16)
            )
            ctx.addPath(p)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // 4e. Crisp luminous outline around both pages
    let outlineWidth: CGFloat = (isTiny ? 11.0 : 7.5) * (isTiny ? 1.0 : strokeBoost)
    for page in [leftPage, rightPage] {
        ctx.saveGState()
        let stroked = page.copy(
            strokingWithWidth: outlineWidth,
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )
        ctx.addPath(stroked)
        ctx.clip()
        drawLinearGradient(
            in: ctx,
            colors: [
                rgba(224, 242, 254, 0.95), // Bright crisp top rim
                rgba(56, 189, 248, 0.85),  // Luminous cyan side
                rgba(52, 211, 153, 0.88)   // Emerald spine glow
            ],
            locations: [0.0, 0.55, 1.0],
            start: CGPoint(x: 512, y: 472),
            end: CGPoint(x: 512, y: 214)
        )
        ctx.restoreGState()
    }

    // 4f. Glowing emerald-cyan notebook spine & vertical energy stem up to constellation root perimeter
    ctx.saveGState()
    ctx.setLineCap(.round)
    let stemTopY: CGFloat = 440.0 // Terminates cleanly at bottom perimeter of root node (y=458, r=18)
    // Soft glow
    ctx.setStrokeColor(rgba(52, 211, 153, 0.35))
    ctx.setLineWidth(16.0 * strokeBoost)
    ctx.move(to: CGPoint(x: spineX, y: spineBotY + 4))
    ctx.addLine(to: CGPoint(x: spineX, y: stemTopY))
    ctx.strokePath()

    // Crisp luminous spine filament
    ctx.setStrokeColor(rgba(167, 243, 208, 0.96))
    ctx.setLineWidth(5.5 * strokeBoost)
    ctx.move(to: CGPoint(x: spineX, y: spineBotY + 4))
    ctx.addLine(to: CGPoint(x: spineX, y: stemTopY))
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - PNG Writing & iconutil Packaging

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(
            domain: "GenerateAppIcon",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG image destination at \(url.path)"]
        )
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(
            domain: "GenerateAppIcon",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"]
        )
    }
}

func runIconutil(iconsetURL: URL, outputICNSURL: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputICNSURL.path]

    let stderrPipe = Pipe()
    process.standardError = stderrPipe
    try process.run()
    process.waitUntilExit()

    if process.terminationStatus != 0 {
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
        throw NSError(
            domain: "GenerateAppIcon",
            code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "iconutil failed (exit \(process.terminationStatus)): \(stderrText)"]
        )
    }
}

// MARK: - Main Execution

let options = parseArguments(CommandLine.arguments)
let fm = FileManager.default
let outputURL = URL(fileURLWithPath: options.outputPath).standardizedFileURL

// Ensure parent directory exists
try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

// Build isolated temporary .iconset directory
let tempBaseURL = fm.temporaryDirectory.appendingPathComponent("oln-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempBaseURL.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer {
    try? fm.removeItem(at: tempBaseURL)
}

let iconSlots: [(filename: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

// Cache rendered sizes so 32/256/512 shared @1x/@2x slots render only once
var renderedImages: [Int: CGImage] = [:]

for slot in iconSlots {
    let image: CGImage
    if let cached = renderedImages[slot.pixels] {
        image = cached
    } else {
        guard let created = renderIcon(pixelSize: slot.pixels) else {
            fputs("error: failed to render \(slot.pixels)x\(slot.pixels) icon image\n", stderr)
            exit(1)
        }
        renderedImages[slot.pixels] = created
        image = created
    }
    try writePNG(image, to: iconsetURL.appendingPathComponent(slot.filename))
}

if let previewPath = options.previewPNGPath, let heroImage = renderedImages[1024] {
    let previewURL = URL(fileURLWithPath: previewPath).standardizedFileURL
    try fm.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writePNG(heroImage, to: previewURL)
}

try runIconutil(iconsetURL: iconsetURL, outputICNSURL: outputURL)

let attrs = try fm.attributesOfItem(atPath: outputURL.path)
let byteCount = (attrs[.size] as? NSNumber)?.intValue ?? 0
print("Generated \(outputURL.path) (\(byteCount) bytes, 10 iconset representations)")
