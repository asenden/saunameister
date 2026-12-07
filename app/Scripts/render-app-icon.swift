// Renders the app icon (light, dark, tinted). Usage:
//   swift Scripts/render-app-icon.swift Sauna/Assets.xcassets/AppIcon.appiconset

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Sauna app icon: a pile of stones with three rising steam waves.
let size = 1024
let out = CommandLine.arguments[1]

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

enum Variant: String, CaseIterable { case light, dark, tinted }

func steam(_ ctx: CGContext, x: CGFloat, top: CGFloat, bottom: CGFloat, phase: CGFloat) {
    let path = CGMutablePath()
    let steps = 120
    let amp: CGFloat = 34
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let y = bottom - (bottom - top) * t
        let px = x + amp * sin(t * 2 * .pi * 1.15 + phase)
        if i == 0 { path.move(to: CGPoint(x: px, y: y)) } else { path.addLine(to: CGPoint(x: px, y: y)) }
    }
    ctx.addPath(path)
    ctx.setLineWidth(58)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
}

func stone(_ ctx: CGContext, cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat, gap: CGFloat = 0) {
    let r = CGRect(x: cx - w / 2 - gap, y: cy - h / 2 - gap, width: w + 2 * gap, height: h + 2 * gap)
    ctx.addEllipse(in: r)
    ctx.fillPath()
}

func render(_ v: Variant) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // top-left origin
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)

    // background
    let bg: [CGColor]
    switch v {
    case .light: bg = [rgb(0xFFB25E), rgb(0xE8622A), rgb(0x8E2A0E)]
    case .dark: bg = [rgb(0x2B140A), rgb(0x160905)]
    case .tinted: bg = [rgb(0x000000), rgb(0x000000)]
    }
    let locs: [CGFloat] = bg.count == 3 ? [0, 0.5, 1] : [0, 1]
    let grad = CGGradient(colorsSpace: nil, colors: bg as CFArray, locations: locs)!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 0), end: CGPoint(x: 512, y: 1024), options: [])

    // symbol in its own layer so stones can cut gaps into each other
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    let fg: CGColor = v == .dark ? rgb(0xFF9A4D) : rgb(0xFFF6EC)
    ctx.setFillColor(fg)
    ctx.setStrokeColor(fg)

    // steam
    steam(ctx, x: 382, top: 250, bottom: 545, phase: 0.6)
    steam(ctx, x: 512, top: 190, bottom: 545, phase: 0.0)
    steam(ctx, x: 642, top: 250, bottom: 545, phase: 0.6)

    // stones: two at the bottom, one on top, separated by cut gaps
    let gap: CGFloat = 18
    stone(ctx, cx: 392, cy: 812, w: 370, h: 176)
    ctx.setBlendMode(.clear)
    stone(ctx, cx: 640, cy: 818, w: 380, h: 172, gap: gap)
    ctx.setBlendMode(.normal)
    stone(ctx, cx: 640, cy: 818, w: 380, h: 172)
    ctx.setBlendMode(.clear)
    stone(ctx, cx: 516, cy: 700, w: 340, h: 162, gap: gap)
    ctx.setBlendMode(.normal)
    stone(ctx, cx: 516, cy: 700, w: 340, h: 162)
    ctx.endTransparencyLayer()

    return ctx.makeImage()!
}

for v in Variant.allCases {
    let url = URL(fileURLWithPath: "\(out)/icon-\(v.rawValue).png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, render(v), nil)
    CGImageDestinationFinalize(dest)
    print(url.path)
}
