#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// Generates Apple-HIG-compliant AppIcon assets for macOS (continuous squircle with native Dock shadow)
/// and iOS/iPadOS (full-bleed 1024x1024 Default, Dark, and Tinted variants) from `Resources/IconMaster.png`.

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let masterURL = root.appendingPathComponent("Resources/IconMaster.png")
let iconsetURL = root.appendingPathComponent("Resources/Assets.xcassets/AppIcon.appiconset")

guard let srcNSImage = NSImage(contentsOf: masterURL),
      let masterCG = srcNSImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Error: Could not load \(masterURL.path)\n", stderr)
    exit(1)
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

func makeRGBAContext(width: Int, height: Int, opaque: Bool = false) -> CGContext {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: alpha.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    return ctx
}

func clamp01(_ x: Double) -> UInt8 {
    UInt8(max(0, min(255, Int((x * 255.0).rounded()))))
}

/// Approximates Apple's macOS continuous superellipse squircle (`n ≈ 4.65`) cleanly inside `rect`.
func continuousSquirclePath(in rect: CGRect) -> CGPath {
    let cx = rect.midX
    let cy = rect.midY
    let rx = rect.width * 0.5
    let ry = rect.height * 0.5
    let n: CGFloat = 4.65
    let steps = 256
    let path = CGMutablePath()
    for i in 0...steps {
        let theta = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
        let ct = cos(theta)
        let st = sin(theta)
        let x = cx + (ct >= 0 ? 1 : -1) * pow(abs(ct), 2.0 / n) * rx
        let y = cy + (st >= 0 ? 1 : -1) * pow(abs(st), 2.0 / n) * ry
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

func transformPixels(opaque: Bool = true, _ transform: (Double, Double, Double) -> (Double, Double, Double)) -> CGImage {
    let w = 1024
    let h = 1024
    let ctx = makeRGBAContext(width: w, height: h, opaque: opaque)
    ctx.draw(masterCG, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let data = ctx.data else { fatalError("No bitmap data") }
    let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
    for i in stride(from: 0, to: w * h * 4, by: 4) {
        let r = Double(ptr[i]) / 255.0
        let g = Double(ptr[i + 1]) / 255.0
        let b = Double(ptr[i + 2]) / 255.0
        let (nr, ng, nb) = transform(r, g, b)
        ptr[i] = clamp01(nr)
        ptr[i + 1] = clamp01(ng)
        ptr[i + 2] = clamp01(nb)
        ptr[i + 3] = 255
    }
    return ctx.makeImage()!
}

// 1. iOS Default (full-bleed opaque 1024x1024)
func generateIOSDefault() -> CGImage {
    let ctx = makeRGBAContext(width: 1024, height: 1024, opaque: true)
    ctx.draw(masterCG, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    return ctx.makeImage()!
}

// 2. iOS 18+ Dark appearance (smoothly deepened obsidian ground preserving the warm vermilion-amber trace)
func generateIOSDark() -> CGImage {
    transformPixels { r, g, b in
        let warmth = max(0.0, r - b)
        let tRaw = max(0.0, min(1.0, (warmth - 0.015) / 0.14))
        let t = tRaw * tRaw * (3.0 - 2.0 * tRaw) // smoothstep
        let dr = pow(r, 1.28) * 0.86
        let dg = pow(g, 1.28) * 0.86
        let db = pow(b, 1.26) * 0.88
        let wr = min(1.0, r * 1.04)
        let wg = min(1.0, g * 1.01)
        let wb = b * 0.96
        return (dr + (wr - dr) * t, dg + (wg - dg) * t, db + (wb - db) * t)
    }
}

// 3. iOS 18+ Tinted appearance (high-contrast monochrome luminance so iOS Home Screen tints cleanly)
func generateIOSTinted() -> CGImage {
    transformPixels { r, g, b in
        let warmth = max(0.0, r - b)
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        // Emphasize the active glowing engram trace + etched specular rings on deep neutral charcoal
        let boosted = min(1.0, max(0.0, (luma - 0.11) * 1.35 + warmth * 0.72))
        let shaped = pow(boosted, 0.92)
        return (shaped, shaped, shaped)
    }
}

// 4. macOS 1024x1024 master squircle (824x824 continuous superellipse + subtle Dock drop shadow & top specular rim)
func generateMacOSMaster() -> CGImage {
    let size: CGFloat = 1024
    let inset: CGFloat = 100
    let iconRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let squircle = continuousSquirclePath(in: iconRect)

    let ctx = makeRGBAContext(width: 1024, height: 1024, opaque: false)

    // Authentic soft macOS Dock shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 30,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped full-bleed artwork inside the continuous squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    ctx.draw(masterCG, in: iconRect)

    // Subtle glass-edge specular rim highlight
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(3.0)
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

func resized(_ image: CGImage, to px: Int) -> CGImage {
    let ctx = makeRGBAContext(width: px, height: px, opaque: false)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

do {
    try writePNG(generateIOSDefault(), to: iconsetURL.appendingPathComponent("ios_1024x1024.png"))
    try writePNG(generateIOSDark(), to: iconsetURL.appendingPathComponent("ios_dark_1024x1024.png"))
    try writePNG(generateIOSTinted(), to: iconsetURL.appendingPathComponent("ios_tinted_1024x1024.png"))

    let macMaster = generateMacOSMaster()
    let macSizes: [(String, Int)] = [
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
    for (filename, px) in macSizes {
        try writePNG(resized(macMaster, to: px), to: iconsetURL.appendingPathComponent(filename))
    }
    print("Generated all macOS and iOS AppIcon variants cleanly.")
} catch {
    fputs("Failed generating app icons: \(error)\n", stderr)
    exit(1)
}
