// Renders the GitHub social preview card at 1280×640.
//
// This is the image that appears whenever the repository link is shared —
// in a message, on social, in a link preview. GitHub crops it to roughly
// 2:1, so everything meaningful is kept well inside the edges.
//
// Run: swift scripts/MakeSocialCard.swift docs/images/social-card.png

import AppKit
import CoreGraphics
import Foundation

let width = 1280
let height = 640
let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "social-card.png"

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else { fatalError("Could not create bitmap") }

guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
    fatalError("Could not create graphics context")
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = nsContext
let ctx = nsContext.cgContext

let colorSpace = CGColorSpaceCreateDeviceRGB()

// MARK: - Background

/// Same indigo-to-violet ramp as the app icon, so the card and the icon read
/// as one identity rather than two.
let bgColors = [
    CGColor(srgbRed: 0.129, green: 0.102, blue: 0.408, alpha: 1),
    CGColor(srgbRed: 0.365, green: 0.180, blue: 0.702, alpha: 1),
    CGColor(srgbRed: 0.573, green: 0.243, blue: 0.749, alpha: 1),
] as CFArray

if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 0.55, 1]) {
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: CGFloat(height)),
        end: CGPoint(x: CGFloat(width), y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// A soft highlight behind the mark gives the flat gradient some depth.
let glowColors = [
    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16),
    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 1000, y: 400),
        startRadius: 0,
        endCenter: CGPoint(x: 1000, y: 400),
        endRadius: 460,
        options: []
    )
}

// MARK: - Mark: two offset camera frames, mirroring the app icon

func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func circle(at center: CGPoint, radius: CGFloat) -> CGPath {
    CGPath(
        ellipseIn: CGRect(
            x: center.x - radius, y: center.y - radius,
            width: radius * 2, height: radius * 2
        ),
        transform: nil
    )
}

/// Repaints the background inside a path, so shapes can be "cut" out of the
/// marks without introducing transparency.
func cutOut(_ path: CGPath) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 0.55, 1]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: CGFloat(height)),
            end: CGPoint(x: CGFloat(width), y: 0),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: 1000, y: 400),
            startRadius: 0,
            endCenter: CGPoint(x: 1000, y: 400),
            endRadius: 460,
            options: []
        )
    }
    ctx.restoreGState()
}

let frameSize: CGFloat = 208
let corner: CGFloat = 50
let backFrame = CGRect(x: 902, y: 196, width: frameSize, height: frameSize)
let frontFrame = CGRect(x: 1012, y: 288, width: frameSize, height: frameSize)

ctx.saveGState()
ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
ctx.setLineWidth(20)
ctx.addPath(roundedRect(backFrame, radius: corner))
ctx.strokePath()
ctx.restoreGState()

// Record dot inside the back frame.
ctx.saveGState()
ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.231, blue: 0.188, alpha: 1))
ctx.addPath(circle(at: CGPoint(x: backFrame.minX + 58, y: backFrame.maxY - 58), radius: 25))
ctx.fillPath()
ctx.restoreGState()

// Gap so the back outline passes visibly behind the front frame.
cutOut(roundedRect(frontFrame.insetBy(dx: -14, dy: -14), radius: corner + 14))

ctx.saveGState()
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
ctx.addPath(roundedRect(frontFrame, radius: corner))
ctx.fillPath()
ctx.restoreGState()

// Aperture, with a thin iris ring inside it.
let lensCenter = CGPoint(x: frontFrame.midX, y: frontFrame.midY)
cutOut(circle(at: lensCenter, radius: 52))

ctx.saveGState()
ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
ctx.setLineWidth(7)
ctx.addPath(circle(at: lensCenter, radius: 34))
ctx.strokePath()
ctx.restoreGState()

// MARK: - Text

func draw(
    _ string: String,
    at point: CGPoint,
    size: CGFloat,
    weight: NSFont.Weight,
    alpha: CGFloat,
    tracking: CGFloat = 0
) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(calibratedWhite: 1, alpha: alpha),
        .kern: tracking,
    ]
    NSAttributedString(string: string, attributes: attributes).draw(at: point)
}

// Eyebrow — small, spaced, sets context before the name lands.
draw(
    "OPEN SOURCE · iOS",
    at: CGPoint(x: 96, y: 452),
    size: 21,
    weight: .semibold,
    alpha: 0.62,
    tracking: 3.4
)

draw(
    "DualCam Studio",
    at: CGPoint(x: 92, y: 350),
    size: 78,
    weight: .bold,
    alpha: 1,
    tracking: -1.4
)

draw(
    "Record both iPhone cameras at once,",
    at: CGPoint(x: 96, y: 288),
    size: 33,
    weight: .medium,
    alpha: 0.88
)
draw(
    "into a single video.",
    at: CGPoint(x: 96, y: 242),
    size: 33,
    weight: .medium,
    alpha: 0.88
)

draw(
    "Swift 6  ·  SwiftUI  ·  AVFoundation MultiCam",
    at: CGPoint(x: 96, y: 160),
    size: 23,
    weight: .medium,
    alpha: 0.58
)

// MARK: - Capability pill

let pillText = "4K · 30 fps · both cameras"
let pillFont = NSFont.systemFont(ofSize: 21, weight: .semibold)
let pillWidth = (pillText as NSString)
    .size(withAttributes: [.font: pillFont]).width + 44
let pillRect = CGRect(x: 96, y: 84, width: pillWidth, height: 44)

ctx.saveGState()
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 22, cornerHeight: 22, transform: nil))
ctx.fillPath()
ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22))
ctx.setLineWidth(1)
ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 22, cornerHeight: 22, transform: nil))
ctx.strokePath()
ctx.restoreGState()

NSAttributedString(
    string: pillText,
    attributes: [
        .font: pillFont,
        .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.92),
    ]
).draw(at: CGPoint(x: pillRect.minX + 22, y: pillRect.minY + 11))

// MARK: - Write

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode PNG")
}
try data.write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(outputPath) — \(width)×\(height), \(data.count / 1024) KB")
