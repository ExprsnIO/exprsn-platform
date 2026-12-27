#!/usr/bin/env swift
// Renders the placeholder app icon into each app's asset catalog.
//
//     swift scripts/make-icons.swift        (run from apple/)
//
// The icon is the same code-drawn mark as `BrandMark` in ExprsnDesign. When the
// real logo exists, replace the PNGs this writes and delete this script.

import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

func iconSet(_ platform: String) -> URL {
    URL(fileURLWithPath: "Apps/\(platform)/Assets.xcassets/AppIcon.appiconset")
}

func color(_ hex: UInt32) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1
    )
}

/// `inset` > 0 draws the macOS shape: a rounded square floating on transparency.
/// `inset` == 0 draws full-bleed, for iOS and watchOS, which mask the icon themselves.
func render(size: Int, inset: CGFloat) -> CGImage {
    let side = CGFloat(size)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let rect = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * inset, dy: side * inset)
    if inset > 0 {
        let radius = rect.width * 0.2237
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
    }

    let gradient = CGGradient(
        colorsSpace: space,
        colors: [color(0x0066FF), color(0x7C3AED)] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: []
    )

    let base = NSFont.systemFont(ofSize: rect.width * 0.64, weight: .bold)
    let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
    let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: "e",
        attributes: [.font: font, .foregroundColor: NSColor.white]
    ))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.textPosition = CGPoint(
        x: rect.midX - bounds.midX,
        y: rect.midY - bounds.midY
    )
    CTLineDraw(line, context)

    return context.makeImage()!
}

func write(_ image: CGImage, to name: String, in platform: String) {
    let directory = iconSet(platform)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("Could not write \(url.path)")
    }
    print("wrote \(url.path)")
}

let fullBleed = render(size: 1024, inset: 0)
write(fullBleed, to: "icon-1024.png", in: "iOS")
write(fullBleed, to: "icon-1024.png", in: "watchOS")
for size in [16, 32, 64, 128, 256, 512, 1024] {
    write(render(size: size, inset: 0.0977), to: "mac-\(size).png", in: "macOS")
}
