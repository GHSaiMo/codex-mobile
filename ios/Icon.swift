// Run with swift Icon.swift from ios/ to regenerate the icon.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
  data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colors =
  [
    CGColor(red: 0.39, green: 0.43, blue: 1, alpha: 1),
    CGColor(red: 0.15, green: 0.16, blue: 0.66, alpha: 1),
  ] as CFArray
let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1])!
context.drawLinearGradient(
  gradient, start: CGPoint(x: 112, y: 1010), end: CGPoint(x: 864, y: 60),
  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
context.setLineCap(.round)
context.setLineJoin(.round)
context.setStrokeColor(CGColor(gray: 1, alpha: 1))
context.setLineWidth(82)
context.move(to: CGPoint(x: 246, y: 714))
context.addLine(to: CGPoint(x: 453, y: 512))
context.addLine(to: CGPoint(x: 246, y: 310))
context.strokePath()
context.setStrokeColor(CGColor(red: 0.58, green: 0.98, blue: 0.91, alpha: 1))
context.move(to: CGPoint(x: 535, y: 310))
context.addLine(to: CGPoint(x: 777, y: 310))
context.strokePath()
context.setLineWidth(40)
for radius in [CGFloat(121), 216] {
  context.addArc(
    center: CGPoint(x: 582, y: 512), radius: radius, startAngle: 0.04, endAngle: 1.53,
    clockwise: false)
  context.strokePath()
}
context.setFillColor(CGColor(red: 0.58, green: 0.98, blue: 0.91, alpha: 1))
context.fillEllipse(in: CGRect(x: 559, y: 486, width: 58, height: 58))
let url = URL(fileURLWithPath: "CodexMobile/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let output = CGImageDestinationCreateWithURL(
  url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(output, context.makeImage()!, nil)
precondition(CGImageDestinationFinalize(output))
