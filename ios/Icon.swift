// From ios/, run swift Icon.swift [square-master.png] to export the shared Modex artwork.
// Without a new master, refresh the welcome logo from the checked-in app icon.
import Foundation
import ImageIO
import UniformTypeIdentifiers

let assets = URL(fileURLWithPath: "CodexMobile/Assets.xcassets", isDirectory: true)
let icon = assets.appendingPathComponent("AppIcon.appiconset/AppIcon.png")
let logo = assets.appendingPathComponent("AppLogo.imageset/AppLogo.png")

func export(_ source: URL, to target: URL, pixels: Int) throws {
  guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(input, 0, nil),
    image.width == image.height, image.width >= pixels,
    [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
  else {
    throw CocoaError(.fileReadCorruptFile, userInfo: [
      NSLocalizedDescriptionKey: "Expected a square opaque image at least \(pixels) pixels wide."
    ])
  }
  let options: [CFString: Any] = [
    kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceThumbnailMaxPixelSize: pixels,
  ]
  let data = NSMutableData()
  guard let scaled = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary),
    let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
  else { throw CocoaError(.fileWriteUnknown) }
  CGImageDestinationAddImage(output, scaled, nil)
  guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
  try data.write(to: target, options: .atomic)
}

if let path = CommandLine.arguments.dropFirst().first {
  try export(URL(fileURLWithPath: path), to: icon, pixels: 1024)
}
try export(icon, to: logo, pixels: 68 * 3)
let panelLogo = URL(fileURLWithPath: "../host/cmd/cmgateway/modex.png")
try Data(contentsOf: logo).write(to: panelLogo, options: .atomic)
let androidLogo = URL(fileURLWithPath: "../android/app/src/main/res/drawable-nodpi/modex.png")
if FileManager.default.fileExists(atPath: androidLogo.deletingLastPathComponent().path) {
  try Data(contentsOf: icon).write(to: androidLogo, options: .atomic)
}
