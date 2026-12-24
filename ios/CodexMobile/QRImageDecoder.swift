// Adapted from Multigravity's QRImageDecoder. See ../Multigravity-LICENSE.txt.
import CoreImage
import Foundation
import ImageIO
import Vision

// Both camera frames and photos can contain unrelated QR codes. Never use the
// first string in the detector's arbitrary order to choose between computers.
enum PairingCode: Equatable, Sendable {
  case invitation(String)
  case unreadable, missing, unrelated, multiple

  static func select(_ codes: [String]) -> Self {
    var invitation: String?
    for raw in codes where raw.utf8.count < 1200 {
      let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard (try? Host.parse(text)) != nil else { continue }
      if let invitation, invitation != text { return .multiple }
      invitation = text
    }
    if let invitation { return .invitation(invitation) }
    return codes.isEmpty ? .missing : .unrelated
  }
}

enum QRImageDecoder {
  private static let maxEdge = 2400

  static func decode(_ data: Data) -> PairingCode {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxEdge,
    ]
    guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      min(image.width, image.height) >= 8
    else { return .unreadable }
    let upright = CIImage(cgImage: image)
    let extent = upright.extent
    var result = PairingCode.missing

    #if targetEnvironment(simulator)
      // Simulator runtimes can lack the inference context used by Vision.
      let context = CIContext(options: [.useSoftwareRenderer: true])
    #else
      let context = CIContext()
    #endif
    let detector = CIDetector(
      ofType: CIDetectorTypeQRCode, context: context,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])

    func inspect(_ input: CIImage, fallback: Bool = false) -> Bool {
      if Task.isCancelled { return true }
      let codes: [String] = autoreleasepool {
        if fallback {
          return detector?.features(in: input).compactMap {
            ($0 as? CIQRCodeFeature)?.messageString
          } ?? []
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
          try VNImageRequestHandler(ciImage: input).perform([request])
          return request.results?.compactMap(\.payloadStringValue) ?? []
        } catch { return [] }
      }
      switch PairingCode.select(codes) {
      case .invitation(let value):
        if case .invitation(let earlier) = result, earlier != value {
          result = .multiple
        } else {
          result = .invitation(value)
        }
      case .multiple: result = .multiple
      case .unrelated: if result == .missing { result = .unrelated }
      default: break
      }
      return result == .multiple
    }

    // Scan both polarities before accepting a result from a terminal screenshot.
    func both(_ input: CIImage, fallback: Bool = false) -> Bool {
      if inspect(input, fallback: fallback)
        || inspect(input.applyingFilter("CIColorInvert"), fallback: fallback)
      {
        return true
      }
      if case .invitation = result { return true }
      return false
    }
    #if targetEnvironment(simulator)
      if both(upright, fallback: true) { return result }
    #endif
    if both(upright) { return result }
    let contrast = upright.applyingFilter(
      "CIColorControls",
      parameters: [
        kCIInputSaturationKey: 0, kCIInputContrastKey: 2,
      ])
    if both(contrast) { return result }
    #if !targetEnvironment(simulator)
      if both(upright, fallback: true) { return result }
    #endif
    if both(contrast, fallback: true) { return result }

    // A small QR code in a long screenshot can be missed at full frame.
    let tall = extent.height >= extent.width
    let longer = max(extent.width, extent.height)
    guard longer >= 1400 || longer >= 1.45 * min(extent.width, extent.height) else { return result }
    let side = (longer * 0.55).rounded(.up)
    for offset in [CGFloat(0), 0.5, 1] {
      if Task.isCancelled || result == .multiple { break }
      let start = ((longer - side) * offset).rounded(.down)
      let rect =
        tall
        ? CGRect(x: 0, y: start, width: extent.width, height: side)
        : CGRect(x: start, y: 0, width: side, height: extent.height)
      let tile = upright.cropped(to: rect).transformed(
        by: .init(translationX: -rect.minX, y: -rect.minY))
      #if targetEnvironment(simulator)
        _ = both(tile, fallback: true)
      #else
        _ = both(tile)
      #endif
    }
    return result
  }
}
