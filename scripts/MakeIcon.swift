// Renders the DualCam Studio app icon at 1024×1024.
// Run: swift MakeIcon.swift <output.png>
//
// The context is fully opaque (no alpha channel): iOS app icons must not carry
// transparency, and anything "erased" has to be repainted with the background
// rather than cleared, or it lands on the home screen as solid black.

import AppKit
import CoreGraphics
import Foundation

let size = 1024
let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
else { fatalError("Could not create bitmap context") }

let full = CGRect(x: 0, y: 0, width: size, height: size)

func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Paints the background gradient over the current clip region.
///
/// Called both to lay down the backdrop and to "cut" shapes back out of the
/// marks drawn on top of it.
func paintBackground(_ ctx: CGContext) {
    let bgColors = [
        CGColor(srgbRed: 0.169, green: 0.133, blue: 0.529, alpha: 1),
        CGColor(srgbRed: 0.435, green: 0.216, blue: 0.804, alpha: 1),
        CGColor(srgbRed: 0.675, green: 0.290, blue: 0.839, alpha: 1),
    ] as CFArray

    guard let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 0.55, 1]) else {
        return
    }
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: size),
        end: CGPoint(x: size, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    let glowColors = [
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.20),
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0),
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: 300, y: 780),
            startRadius: 0,
            endCenter: CGPoint(x: 300, y: 780),
            endRadius: 640,
            options: []
        )
    }
}

/// Repaints the background inside `path`, erasing whatever was drawn there.
func cutOut(_ path: CGPath, in ctx: CGContext) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    paintBackground(ctx)
    ctx.restoreGState()
}

// MARK: Background

ctx.saveGState()
ctx.addRect(full)
ctx.clip()
paintBackground(ctx)
ctx.restoreGState()

// MARK: Marks — two offset frames, the front one solid with a lens aperture.

let cornerRadius: CGFloat = 106
let backFrame = CGRect(x: 168, y: 386, width: 450, height: 450)
let frontFrame = CGRect(x: 406, y: 188, width: 450, height: 450)
let strokeWidth: CGFloat = 44

// Back frame: outline only.
ctx.saveGState()
ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.94))
ctx.setLineWidth(strokeWidth)
ctx.addPath(roundedRect(backFrame, radius: cornerRadius))
ctx.strokePath()
ctx.restoreGState()

// Record dot, sitting inside the back frame's clear area.
ctx.saveGState()
ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.231, blue: 0.188, alpha: 1))
let dotRadius: CGFloat = 54
let dotCenter = CGPoint(x: backFrame.minX + 126, y: backFrame.maxY - 126)
ctx.addEllipse(in: CGRect(
    x: dotCenter.x - dotRadius,
    y: dotCenter.y - dotRadius,
    width: dotRadius * 2,
    height: dotRadius * 2
))
ctx.fillPath()
ctx.restoreGState()

// Separation gap: repaint the background in a slightly grown copy of the front
// frame, so the back outline visibly passes *behind* it.
let gap: CGFloat = 30
cutOut(roundedRect(frontFrame.insetBy(dx: -gap, dy: -gap), radius: cornerRadius + gap), in: ctx)

// Front frame: solid white.
ctx.saveGState()
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
ctx.addPath(roundedRect(frontFrame, radius: cornerRadius))
ctx.fillPath()
ctx.restoreGState()

// Aperture: gradient shows through, with a thin white iris ring inside it.
let lensCenter = CGPoint(x: frontFrame.midX, y: frontFrame.midY)
let lensRadius: CGFloat = 112

func circle(at center: CGPoint, radius: CGFloat) -> CGPath {
    CGPath(
        ellipseIn: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ),
        transform: nil
    )
}

cutOut(circle(at: lensCenter, radius: lensRadius), in: ctx)

ctx.saveGState()
ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
ctx.setLineWidth(16)
ctx.addPath(circle(at: lensCenter, radius: lensRadius - 40))
ctx.strokePath()
ctx.restoreGState()

// MARK: Write PNG

guard let image = ctx.makeImage() else { fatalError("Could not render image") }
let rep = NSBitmapImageRep(cgImage: image)
guard let data = rep.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode PNG")
}
try data.write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(outputPath) (\(data.count) bytes)")
