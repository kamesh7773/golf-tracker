// Draws App/Assets.xcassets/AppIcon.appiconset/icon.png. Run: swift icon.swift
import CoreGraphics
import Foundation
import ImageIO
let n = 1024.0
let g = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ r: Double, _ gr: Double, _ b: Double) -> CGColor { CGColor(srgbRed: r, green: gr, blue: b, alpha: 1) }
g.setFillColor(color(0.62, 0.82, 0.94)); g.fill(CGRect(x: 0, y: 0, width: n, height: n))
func hill(_ a: Double, _ b: Double, _ c: CGColor) {
    g.move(to: CGPoint(x: 0, y: a)); g.addCurve(to: CGPoint(x: n, y: b), control1: CGPoint(x: 340, y: a + 90), control2: CGPoint(x: 640, y: b - 90))
    g.addLine(to: CGPoint(x: n, y: 0)); g.addLine(to: .zero); g.closePath(); g.setFillColor(c); g.fillPath()
}
hill(330, 400, color(0.35, 0.56, 0.25)); hill(170, 90, color(0.051, 0.278, 0.2))
g.setLineCap(.round); g.setLineWidth(52); g.setStrokeColor(color(1, 0.84, 0.1))
g.move(to: CGPoint(x: 770, y: 170)); g.addCurve(to: CGPoint(x: 290, y: 400), control1: CGPoint(x: 640, y: 1120), control2: CGPoint(x: 350, y: 940)); g.strokePath()
g.setFillColor(color(1, 1, 1)); g.fillEllipse(in: CGRect(x: 230, y: 340, width: 120, height: 120))
let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset/icon.png") as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(d, g.makeImage()!, nil); CGImageDestinationFinalize(d)
