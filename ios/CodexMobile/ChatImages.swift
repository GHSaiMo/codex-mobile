import ImageIO
import PencilKit
import PhotosUI
import SwiftUI
import UIKit
import VisionKit

struct PhotoDraft: Identifiable {
  static let maxPhotos = 6

  let id = UUID()
  let data: Data
  let thumbnail: UIImage

  // Decode a bounded, correctly oriented thumbnail instead of loading the
  // full-size camera image. Re-encoding omits the original GPS and EXIF data.
  nonisolated static func resize(_ data: Data, limit: Int) -> CGImage? {
    guard data.count <= 40 * 1024 * 1024,
      let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: limit,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
  }

  nonisolated static func make(_ data: Data) -> PhotoDraft? {
    guard let image = resize(data, limit: 1600) else { return nil }
    for quality in [0.85, 0.65, 0.45] {
      if let encoded = UIImage(cgImage: image).jpegData(compressionQuality: quality),
        encoded.count <= 1536 * 1024, let small = resize(encoded, limit: 240)
      {
        return PhotoDraft(data: encoded, thumbnail: UIImage(cgImage: small))
      }
    }
    return nil
  }

  nonisolated static func make(from image: UIImage) -> PhotoDraft? {
    guard let raw = image.jpegData(compressionQuality: 0.92) else { return nil }
    return make(raw)
  }
}

struct PhotoStrip: View {
  @ObservedObject var chat: Conversation
  var compactStyle: Bool = false
  @State private var previewIndex: Int?
  @State private var showPreview = false

  private var thumbSize: CGFloat { compactStyle ? 68 : 62 }
  private var cornerRadius: CGFloat { compactStyle ? 13 : 12 }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 10) {
        ForEach(Array(chat.photos.enumerated()), id: \.element.id) { index, photo in
          ZStack(alignment: .topTrailing) {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              previewIndex = index
              showPreview = true
            } label: {
              Image(uiImage: photo.thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: thumbSize, height: thumbSize)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                  RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.7)
                )
                .overlay(alignment: .bottomTrailing) {
                  Image(systemName: "pencil")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .padding(4)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览或编辑图片 \(index + 1)")

            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              chat.photos.removeAll { $0.id == photo.id }
            } label: {
              ZStack {
                Circle()
                  .fill(Color.black.opacity(0.68))
                  .frame(width: 21, height: 21)
                Image(systemName: "xmark")
                  .font(.system(size: 9.5, weight: .bold))
                  .foregroundStyle(.white)
              }
            }
            .buttonStyle(.plain)
            .padding(compactStyle ? 4 : 3)
            .accessibilityLabel("移除图片")
            .disabled(chat.busy)
          }
        }
        if chat.importing {
          ProgressView()
            .frame(width: thumbSize, height: thumbSize)
            .background(
              Color(uiColor: .tertiarySystemFill),
              in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
      }
      .padding(.horizontal, compactStyle ? 12 : 16)
      .padding(.top, compactStyle ? 10 : 4)
      .padding(.bottom, compactStyle ? 4 : 2)
    }
    .fullScreenCover(isPresented: $showPreview) {
      DraftPhotoPreviewSheet(
        chat: chat,
        initialIndex: min(previewIndex ?? 0, max(0, chat.photos.count - 1))
      )
    }
  }
}

// MARK: - Draft Photo Preview + In-Place Quick Image Editor

private struct DraftPhotoPreviewSheet: View {
  @ObservedObject var chat: Conversation
  @State private var currentIndex: Int
  @State private var editingPhoto: PhotoDraft?
  @State private var editingSourceImage: UIImage?
  @Environment(\.dismiss) private var dismiss

  init(chat: Conversation, initialIndex: Int) {
    self.chat = chat
    _currentIndex = State(initialValue: initialIndex)
  }

  private var safeIndex: Int {
    guard !chat.photos.isEmpty else { return 0 }
    return min(max(0, currentIndex), chat.photos.count - 1)
  }

  private var currentPhoto: PhotoDraft? {
    guard !chat.photos.isEmpty else { return nil }
    return chat.photos[safeIndex]
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      if !chat.photos.isEmpty {
        TabView(selection: $currentIndex) {
          ForEach(Array(chat.photos.enumerated()), id: \.element.id) { idx, draft in
            DraftZoomableImageView(photoID: draft.id, data: draft.data, fallback: draft.thumbnail)
              .tag(idx)
          }
        }
        .tabViewStyle(.page(indexDisplayMode: chat.photos.count > 1 ? .automatic : .never))
        .ignoresSafeArea()
      }

      VStack {
        HStack(spacing: 12) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.white)
              .frame(width: 36, height: 36)
              .background(.ultraThinMaterial, in: Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("关闭")

          Spacer()

          if chat.photos.count > 1 {
            Text("\(safeIndex + 1) / \(chat.photos.count)")
              .font(.system(size: 13, weight: .semibold).monospacedDigit())
              .foregroundStyle(.white)
              .padding(.horizontal, 12)
              .padding(.vertical, 6)
              .background(.ultraThinMaterial, in: Capsule())
          }

          Spacer()

          if let photo = currentPhoto {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              editingSourceImage = UIImage(data: photo.data) ?? photo.thumbnail
              editingPhoto = photo
            } label: {
              Label("编辑", systemImage: "pencil.tip.crop.circle")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.indigo, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑图片")
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)

        Spacer()

        if let photo = currentPhoto {
          HStack {
            Spacer()
            Button(role: .destructive) {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              chat.photos.removeAll { $0.id == photo.id }
              if chat.photos.isEmpty {
                dismiss()
              } else {
                currentIndex = min(currentIndex, chat.photos.count - 1)
              }
            } label: {
              Label("移除图片", systemImage: "trash")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.red.opacity(0.82), in: Capsule())
            }
            .buttonStyle(.plain)
          }
          .padding(.horizontal, 20)
          .padding(.bottom, 22)
        }
      }

      if let target = editingPhoto, let sourceImage = editingSourceImage {
        QuickImageEditorSheet(
          image: sourceImage,
          onCancel: {
            withAnimation(.easeOut(duration: 0.16)) {
              editingPhoto = nil
              editingSourceImage = nil
            }
          },
          onComplete: { edited in
            Task {
              await chat.replacePhoto(id: target.id, with: edited)
              editingPhoto = nil
              editingSourceImage = nil
            }
          }
        )
        .transition(.opacity)
        .zIndex(2)
      }
    }
  }
}

private struct DraftZoomableImageView: View {
  let photoID: UUID
  let data: Data
  let fallback: UIImage
  @State private var scale: CGFloat = 1
  @State private var decodedImage: UIImage?

  var body: some View {
    let img = decodedImage ?? fallback
    ScrollView([.horizontal, .vertical], showsIndicators: false) {
      Image(uiImage: img)
        .resizable()
        .scaledToFit()
        .containerRelativeFrame([.horizontal, .vertical]) { value, _ in value * scale }
        .onTapGesture(count: 2) {
          withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            scale = scale > 1.1 ? 1 : 2.5
          }
        }
    }
    .simultaneousGesture(
      MagnifyGesture().onChanged { value in
        scale = max(1, min(4, value.magnification))
      }
    )
    .task(id: "\(photoID)-\(data.count)") {
      let raw = data
      let decoded = await Task.detached(priority: .userInitiated) {
        UIImage(data: raw)
      }.value
      guard !Task.isCancelled else { return }
      decodedImage = decoded
    }
  }
}

// MARK: - Camera & VisionKit Document Scanner

struct CameraPickerView: UIViewControllerRepresentable {
  let onCapture: (UIImage) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.cameraCaptureMode = .photo
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

  final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
    let parent: CameraPickerView
    init(_ parent: CameraPickerView) { self.parent = parent }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      if let image = info[.originalImage] as? UIImage {
        parent.onCapture(image)
      }
      parent.dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      parent.dismiss()
    }
  }
}

struct DocumentScannerView: UIViewControllerRepresentable {
  let onScan: ([UIImage]) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
    let controller = VNDocumentCameraViewController()
    controller.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

  final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
    let parent: DocumentScannerView
    init(_ parent: DocumentScannerView) { self.parent = parent }

    func documentCameraViewController(
      _ controller: VNDocumentCameraViewController,
      didFinishWith scan: VNDocumentCameraScan
    ) {
      var pages: [UIImage] = []
      pages.reserveCapacity(scan.pageCount)
      for i in 0..<scan.pageCount {
        pages.append(scan.imageOfPage(at: i))
      }
      parent.onScan(pages)
      parent.dismiss()
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
      parent.dismiss()
    }

    func documentCameraViewController(
      _ controller: VNDocumentCameraViewController,
      didFailWithError error: Error
    ) {
      parent.dismiss()
    }
  }
}

// MARK: - Quick Image Editor (PencilKit Markup + 90° Rotate + Free-Form Crop)

struct QuickImageEditorSheet: View {
  let image: UIImage
  var confirmTitle: String = String(localized: "完成")
  let onCancel: () -> Void
  let onComplete: (UIImage) -> Void

  private enum Mode: Equatable {
    case markup
    case crop
  }

  private struct InkColor: Identifiable, Equatable {
    let id: String
    let uiColor: UIColor
    let color: Color
  }

  private static let palette: [InkColor] = [
    InkColor(id: "red", uiColor: UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1), color: Color(red: 0.937, green: 0.267, blue: 0.267)),
    InkColor(id: "amber", uiColor: UIColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1), color: Color(red: 0.961, green: 0.620, blue: 0.043)),
    InkColor(id: "indigo", uiColor: UIColor(red: 0.345, green: 0.337, blue: 0.839, alpha: 1), color: .indigo),
    InkColor(id: "blue", uiColor: UIColor(red: 0.231, green: 0.510, blue: 0.965, alpha: 1), color: Color(red: 0.231, green: 0.510, blue: 0.965)),
    InkColor(id: "white", uiColor: .white, color: .white),
  ]
  private static let strokeWidths: [CGFloat] = [3.5, 6.5, 11.0]

  @State private var mode: Mode = .markup
  @State private var selectedColor: InkColor = Self.palette[0]
  @State private var selectedWidth: CGFloat = 6.5
  @State private var rotationQuarterTurns: Int = 0
  @State private var cachedRotatedImage: UIImage? = nil
  @State private var cachedRotationTurns: Int = 0
  @State private var cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
  @State private var drawing = PKDrawing()
  @State private var drawingExternalRevision: Int = 0
  @State private var canvasRef = CanvasHolder()
  @State private var displayedCanvasSize: CGSize = .zero

  private var rotatedImage: UIImage {
    let turns = ((rotationQuarterTurns % 4) + 4) % 4
    guard turns != 0 else { return image }
    if cachedRotationTurns == turns, let cachedRotatedImage {
      return cachedRotatedImage
    }
    return Self.rotate(image, quarterTurns: turns)
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      VStack(spacing: 0) {
        topBar
        Spacer(minLength: 8)
        GeometryReader { geo in
          let img = rotatedImage
          let fitted = Self.fittedSize(imageSize: img.size, in: geo.size)
          ZStack {
            Image(uiImage: img)
              .resizable()
              .frame(width: fitted.width, height: fitted.height)

            MarkupCanvasRepresentable(
              drawing: $drawing,
              externalRevision: drawingExternalRevision,
              inkColor: selectedColor.uiColor,
              strokeWidth: selectedWidth,
              isInteractive: mode == .markup,
              holder: canvasRef
            )
            .frame(width: fitted.width, height: fitted.height)
            .allowsHitTesting(mode == .markup)

            if mode == .crop {
              CropOverlayView(cropRect: $cropRect)
                .frame(width: fitted.width, height: fitted.height)
            }
          }
          .frame(width: fitted.width, height: fitted.height)
          .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
          .position(x: geo.size.width / 2, y: geo.size.height / 2)
          .onAppear { displayedCanvasSize = fitted }
          .onChange(of: fitted) { _, next in displayedCanvasSize = next }
        }
        .padding(.horizontal, 16)
        Spacer(minLength: 10)
        bottomBar
      }
    }
  }

  private var topBar: some View {
    HStack(spacing: 12) {
      Button("取消") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onCancel()
      }
      .font(.system(size: 15.5, weight: .medium))
      .foregroundStyle(.white.opacity(0.9))

      Spacer()

      HStack(spacing: 10) {
        if mode == .markup {
          Button {
            canvasRef.canvas?.undoManager?.undo()
          } label: {
            Image(systemName: "arrow.uturn.backward")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.white.opacity(drawing.strokes.isEmpty ? 0.35 : 0.95))
              .frame(width: 32, height: 32)
          }
          .disabled(drawing.strokes.isEmpty)

          Button {
            drawing = PKDrawing()
            drawingExternalRevision &+= 1
            canvasRef.canvas?.drawing = PKDrawing()
          } label: {
            Image(systemName: "trash")
              .font(.system(size: 13.5, weight: .semibold))
              .foregroundStyle(.white.opacity(drawing.strokes.isEmpty ? 0.35 : 0.95))
              .frame(width: 32, height: 32)
          }
          .disabled(drawing.strokes.isEmpty)
        } else {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let nextTurns = (rotationQuarterTurns + 1) % 4
            rotationQuarterTurns = nextTurns
            cachedRotationTurns = nextTurns
            cachedRotatedImage = nextTurns == 0 ? nil : Self.rotate(image, quarterTurns: nextTurns)
            drawing = PKDrawing()
            drawingExternalRevision &+= 1
            canvasRef.canvas?.drawing = PKDrawing()
            cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
          } label: {
            Image(systemName: "rotate.right")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(.white)
              .frame(width: 32, height: 32)
          }
          .accessibilityLabel("旋转 90 度")

          Button {
            withAnimation(.snappy(duration: 0.2)) {
              cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
          } label: {
            Text("重置")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(.white.opacity(cropRect == CGRect(x: 0, y: 0, width: 1, height: 1) ? 0.35 : 0.95))
              .padding(.horizontal, 6)
          }
          .disabled(cropRect == CGRect(x: 0, y: 0, width: 1, height: 1))
        }
      }
      .padding(.horizontal, 8)
      .background(Color.white.opacity(0.10), in: Capsule())

      Spacer()

      Button {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let rendered = renderFinalImage()
        onComplete(rendered)
      } label: {
        Text(confirmTitle)
          .font(.system(size: 14.5, weight: .semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 14)
          .padding(.vertical, 7)
          .background(Color.indigo, in: Capsule())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 16)
    .padding(.top, 10)
    .padding(.bottom, 6)
  }

  private var bottomBar: some View {
    VStack(spacing: 12) {
      if mode == .markup {
        HStack(spacing: 12) {
          ForEach(Self.palette) { swatch in
            Button {
              selectedColor = swatch
              UISelectionFeedbackGenerator().selectionChanged()
            } label: {
              Circle()
                .fill(swatch.color)
                .frame(width: 24, height: 24)
                .overlay(
                  Circle().stroke(
                    selectedColor == swatch ? Color.white : Color.white.opacity(0.25),
                    lineWidth: selectedColor == swatch ? 2.5 : 1)
                )
            }
            .buttonStyle(.plain)
          }
          Divider()
            .frame(height: 18)
            .overlay(Color.white.opacity(0.2))
          ForEach(Self.strokeWidths, id: \.self) { w in
            Button {
              selectedWidth = w
              UISelectionFeedbackGenerator().selectionChanged()
            } label: {
              Circle()
                .fill(selectedWidth == w ? Color.white : Color.white.opacity(0.45))
                .frame(width: max(6, w), height: max(6, w))
                .frame(width: 26, height: 26)
                .background(
                  selectedWidth == w ? Color.white.opacity(0.18) : Color.clear, in: Circle())
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.10), in: Capsule())
      }

      HStack(spacing: 10) {
        modeTab("涂鸦标注", icon: "pencil.tip", target: .markup)
        modeTab("裁剪与旋转", icon: "crop.rotate", target: .crop)
      }
      .padding(4)
      .background(Color.white.opacity(0.10), in: Capsule())
    }
    .padding(.horizontal, 16)
    .padding(.bottom, 18)
  }

  private func modeTab(_ title: LocalizedStringKey, icon: String, target: Mode) -> some View {
    let active = mode == target
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.snappy(duration: 0.2)) { mode = target }
    } label: {
      Label(title, systemImage: icon)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(active ? .white : .white.opacity(0.68))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(active ? Color.indigo : Color.clear, in: Capsule())
    }
    .buttonStyle(.plain)
  }

  private func renderFinalImage() -> UIImage {
    let base = rotatedImage
    let pixelSize = CGSize(width: base.size.width * base.scale, height: base.size.height * base.scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let composited = UIGraphicsImageRenderer(size: pixelSize, format: format).image { _ in
      base.draw(in: CGRect(origin: .zero, size: pixelSize))
      if !drawing.strokes.isEmpty, displayedCanvasSize.width > 1, displayedCanvasSize.height > 1 {
        let scaleX = pixelSize.width / displayedCanvasSize.width
        let drawingImg = drawing.image(
          from: CGRect(origin: .zero, size: displayedCanvasSize),
          scale: max(1, scaleX)
        )
        drawingImg.draw(in: CGRect(origin: .zero, size: pixelSize))
      }
    }
    let normalized = cropRect.standardized
    let isFull =
      normalized.origin.x <= 0.005 && normalized.origin.y <= 0.005
      && normalized.width >= 0.99 && normalized.height >= 0.99
    guard !isFull, let cg = composited.cgImage else { return composited }
    let cropPx = CGRect(
      x: max(0, normalized.origin.x * CGFloat(cg.width)).rounded(),
      y: max(0, normalized.origin.y * CGFloat(cg.height)).rounded(),
      width: max(32, normalized.width * CGFloat(cg.width)).rounded(),
      height: max(32, normalized.height * CGFloat(cg.height)).rounded()
    ).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    guard let cropped = cg.cropping(to: cropPx) else { return composited }
    return UIImage(cgImage: cropped)
  }

  private static func fittedSize(imageSize: CGSize, in container: CGSize) -> CGSize {
    guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
      return CGSize(width: max(1, container.width), height: max(1, container.height))
    }
    let scale = min(container.width / imageSize.width, container.height / imageSize.height)
    return CGSize(width: floor(imageSize.width * scale), height: floor(imageSize.height * scale))
  }

  private static func rotate(_ image: UIImage, quarterTurns: Int) -> UIImage {
    let radians = CGFloat(quarterTurns) * .pi / 2
    let swap = quarterTurns % 2 == 1
    let size = swap
      ? CGSize(width: image.size.height, height: image.size.width)
      : image.size
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      ctx.cgContext.translateBy(x: size.width / 2, y: size.height / 2)
      ctx.cgContext.rotate(by: radians)
      image.draw(
        in: CGRect(
          x: -image.size.width / 2, y: -image.size.height / 2,
          width: image.size.width, height: image.size.height))
    }
  }
}

private final class CanvasHolder {
  weak var canvas: PKCanvasView?
}

private struct MarkupCanvasRepresentable: UIViewRepresentable {
  @Binding var drawing: PKDrawing
  let externalRevision: Int
  let inkColor: UIColor
  let strokeWidth: CGFloat
  let isInteractive: Bool
  let holder: CanvasHolder

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> PKCanvasView {
    let view = PKCanvasView()
    view.backgroundColor = .clear
    view.isOpaque = false
    view.drawingPolicy = .anyInput
    view.tool = PKInkingTool(.pen, color: inkColor, width: strokeWidth)
    view.drawing = drawing
    view.delegate = context.coordinator
    context.coordinator.appliedExternalRevision = externalRevision
    context.coordinator.appliedInkColor = inkColor
    context.coordinator.appliedStrokeWidth = strokeWidth
    holder.canvas = view
    return view
  }

  func updateUIView(_ uiView: PKCanvasView, context: Context) {
    context.coordinator.parent = self
    holder.canvas = uiView
    if uiView.isUserInteractionEnabled != isInteractive {
      uiView.isUserInteractionEnabled = isInteractive
    }
    if context.coordinator.appliedInkColor != inkColor
      || context.coordinator.appliedStrokeWidth != strokeWidth
    {
      context.coordinator.appliedInkColor = inkColor
      context.coordinator.appliedStrokeWidth = strokeWidth
      uiView.tool = PKInkingTool(.pen, color: inkColor, width: strokeWidth)
    }
    if context.coordinator.appliedExternalRevision != externalRevision {
      context.coordinator.appliedExternalRevision = externalRevision
      context.coordinator.isSyncing = true
      uiView.drawing = drawing
      context.coordinator.isSyncing = false
    }
  }

  final class Coordinator: NSObject, PKCanvasViewDelegate {
    var parent: MarkupCanvasRepresentable
    var isSyncing = false
    var appliedExternalRevision: Int = 0
    var appliedInkColor: UIColor?
    var appliedStrokeWidth: CGFloat = 0
    init(_ parent: MarkupCanvasRepresentable) { self.parent = parent }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
      guard !isSyncing else { return }
      parent.drawing = canvasView.drawing
    }
  }
}

private struct CropOverlayView: View {
  @Binding var cropRect: CGRect
  private let minFraction: CGFloat = 0.16

  var body: some View {
    GeometryReader { geo in
      let w = max(1, geo.size.width)
      let h = max(1, geo.size.height)
      let box = CGRect(
        x: cropRect.minX * w,
        y: cropRect.minY * h,
        width: cropRect.width * w,
        height: cropRect.height * h
      )

      ZStack(alignment: .topLeading) {
        // Dim outside area
        Path { path in
          path.addRect(CGRect(origin: .zero, size: geo.size))
          path.addRect(box)
        }
        .fill(Color.black.opacity(0.52), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)

        // Crop frame + rule-of-thirds grid
        Rectangle()
          .stroke(Color.white, lineWidth: 1.5)
          .frame(width: box.width, height: box.height)
          .position(x: box.midX, y: box.midY)
          .allowsHitTesting(false)

        // 4 corner handles
        cornerHandle(x: box.minX, y: box.minY) { dx, dy in
          let newX = min(max(0, cropRect.minX + dx / w), cropRect.maxX - minFraction)
          let newY = min(max(0, cropRect.minY + dy / h), cropRect.maxY - minFraction)
          cropRect = CGRect(
            x: newX, y: newY,
            width: cropRect.maxX - newX, height: cropRect.maxY - newY)
        }
        cornerHandle(x: box.maxX, y: box.minY) { dx, dy in
          let newMaxX = max(min(1, cropRect.maxX + dx / w), cropRect.minX + minFraction)
          let newY = min(max(0, cropRect.minY + dy / h), cropRect.maxY - minFraction)
          cropRect = CGRect(
            x: cropRect.minX, y: newY,
            width: newMaxX - cropRect.minX, height: cropRect.maxY - newY)
        }
        cornerHandle(x: box.minX, y: box.maxY) { dx, dy in
          let newX = min(max(0, cropRect.minX + dx / w), cropRect.maxX - minFraction)
          let newMaxY = max(min(1, cropRect.maxY + dy / h), cropRect.minY + minFraction)
          cropRect = CGRect(
            x: newX, y: cropRect.minY,
            width: cropRect.maxX - newX, height: newMaxY - cropRect.minY)
        }
        cornerHandle(x: box.maxX, y: box.maxY) { dx, dy in
          let newMaxX = max(min(1, cropRect.maxX + dx / w), cropRect.minX + minFraction)
          let newMaxY = max(min(1, cropRect.maxY + dy / h), cropRect.minY + minFraction)
          cropRect = CGRect(
            x: cropRect.minX, y: cropRect.minY,
            width: newMaxX - cropRect.minX, height: newMaxY - cropRect.minY)
        }
      }
    }
  }

  private func cornerHandle(
    x: CGFloat, y: CGFloat, onDelta: @escaping (CGFloat, CGFloat) -> Void
  ) -> some View {
    CornerDragHandle(onDelta: onDelta)
      .position(x: x, y: y)
  }
}

private struct CornerDragHandle: View {
  let onDelta: (CGFloat, CGFloat) -> Void
  @State private var lastTranslation: CGSize = .zero

  var body: some View {
    Circle()
      .fill(Color.white)
      .frame(width: 22, height: 22)
      .overlay(Circle().stroke(Color.indigo, lineWidth: 2))
      .shadow(color: .black.opacity(0.35), radius: 3)
      .frame(width: 40, height: 40)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            let dx = value.translation.width - lastTranslation.width
            let dy = value.translation.height - lastTranslation.height
            lastTranslation = value.translation
            onDelta(dx, dy)
          }
          .onEnded { _ in lastTranslation = .zero }
      )
  }
}

// MARK: - Remote Chat Images & Strips

private struct ModexImageReloadEpochKey: EnvironmentKey {
  static let defaultValue: Int = 0
}

extension EnvironmentValues {
  /// Increments when a cached conversation comes online or a live turn settles so
  /// missing remote image tiles retry without disturbing already-loaded thumbnails.
  var modexImageReloadEpoch: Int {
    get { self[ModexImageReloadEpochKey.self] }
    set { self[ModexImageReloadEpochKey.self] = newValue }
  }
}

struct ChatImageRef: Codable, Identifiable, Equatable, Hashable {
  let itemId, turnId: String
  let index: Int
  let sourceKey: String?
  var id: String { turnId + "-" + itemId + "-" + String(index) }
}

/// Codex Desktop-parity `已查看 N 张图像 ⌄` header + horizontal thumbnail strip.
struct ImageViewStripView: View, Equatable {
  let items: [ChatItem]
  let device: Device
  let threadId: String
  let openGallery: (GalleryPresentation) -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var expanded = true

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.items == rhs.items && lhs.device.id == rhs.device.id && lhs.threadId == rhs.threadId
  }

  private var refs: [(item: ChatItem, ref: ChatImageRef)] {
    items.compactMap { it in
      guard let first = it.images?.first else { return nil }
      return (it, first)
    }
  }

  private var isRunning: Bool {
    items.contains { $0.status == "inProgress" }
  }

  private var headerTitle: String {
    let count = refs.count
    let allGenerated = !items.isEmpty && items.allSatisfy { $0.text == "生成图像" }
    if isRunning {
      return allGenerated ? String(localized: "正在生成图像…") : String(localized: "正在查看图像…")
    }
    return allGenerated
      ? String(localized: "已生成 \(count) 张图像") : String(localized: "已查看 \(count) 张图像")
  }

  private func open(at index: Int) {
    let galleryItems = refs.map { pair in
      GalleryImageItem(title: "", source: .chatImage(pair.ref))
    }
    openGallery(
      GalleryPresentation(
        items: galleryItems, initialIndex: index, device: device, threadId: threadId))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.22, extraBounce: 0)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          if isRunning {
            ProgressView().controlSize(.mini).tint(.indigo)
          } else {
            Image(systemName: "photo")
              .font(.system(size: 11.5, weight: .medium))
              .foregroundStyle(.secondary)
          }
          Text(headerTitle)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Image(systemName: "chevron.down")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(.secondary.opacity(0.7))
            .rotationEffect(.degrees(expanded ? 0 : -90))
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("imageview.header")

      if expanded {
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(spacing: 8) {
            ForEach(Array(refs.enumerated()), id: \.element.ref.id) { index, pair in
              RemoteThumbnailTile(
                source: .chatImage(pair.ref),
                device: device,
                threadId: threadId,
                width: 112,
                height: 80,
                cornerRadius: 10
              ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                open(at: index)
              }
              .accessibilityIdentifier("imageview.thumb.\(index)")
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 2)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
  }
}

/// Crisp inline thumbnail strip for user-uploaded photos in a user message.
/// Single photo uses aspect-fitted `scaledToFit` (max 240×220) + long-press Save/Copy/View menu.
struct UserPhotoStripView: View, Equatable {
  let refs: [ChatImageRef]
  let device: Device
  let threadId: String
  let alignTrailing: Bool
  let openGallery: (GalleryPresentation) -> Void

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.refs == rhs.refs && lhs.device.id == rhs.device.id && lhs.threadId == rhs.threadId
      && lhs.alignTrailing == rhs.alignTrailing
  }

  private func open(at index: Int) {
    let items = refs.map { GalleryImageItem(title: "", source: .chatImage($0)) }
    openGallery(
      GalleryPresentation(items: items, initialIndex: index, device: device, threadId: threadId))
  }

  var body: some View {
    HStack {
      if alignTrailing { Spacer(minLength: 32) }
      if refs.count == 1, let first = refs.first {
        SingleAspectRemotePhotoTile(
          source: .chatImage(first),
          device: device,
          threadId: threadId,
          maxWidth: 240,
          maxHeight: 220,
          cornerRadius: 14
        ) {
          open(at: 0)
        }
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(Array(refs.enumerated()), id: \.element.id) { idx, ref in
              RemoteThumbnailTile(
                source: .chatImage(ref),
                device: device,
                threadId: threadId,
                width: 92,
                height: 92,
                cornerRadius: 12,
                enableContextMenu: true
              ) {
                open(at: idx)
              }
            }
          }
        }
      }
      if !alignTrailing { Spacer(minLength: 28) }
    }
  }
}

private extension GalleryImageSource {
  var isDesktopPhoto: Bool {
    guard case .chatImage(let ref) = self else { return false }
    return ref.sourceKey == "localImage"
  }
}

private struct SingleAspectRemotePhotoTile: View {
  let source: GalleryImageSource
  let device: Device
  let threadId: String
  let maxWidth: CGFloat
  let maxHeight: CGFloat
  let cornerRadius: CGFloat
  let action: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.modexGestureFreeze) private var gestureFreeze
  @Environment(\.modexImageReloadEpoch) private var imageReloadEpoch
  @State private var freezeToken = ModexGestureFreezeToken()
  @State private var image: UIImage?
  @State private var failed = false
  @State private var imageRetry = 0

  init(
    source: GalleryImageSource,
    device: Device,
    threadId: String,
    maxWidth: CGFloat,
    maxHeight: CGFloat,
    cornerRadius: CGFloat,
    action: @escaping () -> Void
  ) {
    self.source = source
    self.device = device
    self.threadId = threadId
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
    self.cornerRadius = cornerRadius
    self.action = action
    _image = State(
      initialValue: ModexImageLoader.cachedBestImage(
        device: device, threadId: threadId, source: source))
  }

  private func fittedSize(for img: UIImage) -> CGSize {
    let w = max(1, img.size.width)
    let h = max(1, img.size.height)
    let scale = min(maxWidth / w, maxHeight / h, 1.0)
    let minW: CGFloat = 108
    let minH: CGFloat = 88
    let fw = max(minW, min(maxWidth, w * scale))
    let fh = max(minH, min(maxHeight, h * scale))
    if w / h > 1.0 {
      let ratio = h / w
      let targetW = min(maxWidth, max(minW, w * min(maxWidth / w, maxHeight / h)))
      return CGSize(width: targetW, height: min(maxHeight, max(72, targetW * ratio)))
    }
    return CGSize(width: fw, height: fh)
  }

  var body: some View {
    let canRetry = image == nil && failed && source.isDesktopPhoto
    Button {
      if canRetry { imageRetry += 1 } else { action() }
    } label: {
      Group {
        if let image {
          let size = fittedSize(for: image)
          Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: size.width, maxHeight: size.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.primary.opacity(scheme == .dark ? 0.16 : 0.10), lineWidth: 0.6)
            )
        } else if canRetry {
          VStack(spacing: 4) {
            Text("图片暂时无法读取")
            Label("重试", systemImage: "arrow.clockwise")
          }
          .font(.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        } else {
          ZStack {
            Color(uiColor: .secondarySystemBackground)
            if failed {
              Image(systemName: "photo")
                .font(.system(size: 18))
                .foregroundStyle(.secondary.opacity(0.55))
            } else {
              ProgressView().controlSize(.mini)
            }
          }
          .frame(width: 176, height: 124)
          .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
              .stroke(Color.primary.opacity(scheme == .dark ? 0.16 : 0.10), lineWidth: 0.6)
          )
        }
      }
    }
    .buttonStyle(.plain)
    .contextMenu {
      if !canRetry {
        Button("查看大图", systemImage: "arrow.up.left.and.arrow.down.right", action: action)
      }
      if let image {
        Button("保存到相册", systemImage: "square.and.arrow.down") {
          Task { await ModexImageActions.saveWithFeedback(data: nil, fallbackImage: image) }
        }
        Button("拷贝图片", systemImage: "doc.on.doc") {
          UIPasteboard.general.image = image
          UINotificationFeedbackGenerator().notificationOccurred(.success)
          CopiedHUD.show(String(localized: "已拷贝图片"))
        }
      }
    }
    .onDisappear { freezeToken.cancel() }
    .task(id: "\(source.cacheIdentifier)#\(imageReloadEpoch)#\(imageRetry)") {
      if image != nil { return }
      failed = false
      do {
        let loaded = try await ModexImageLoader.loadImage(
          device: device, threadId: threadId, source: source, tier: .preview)
        guard !Task.isCancelled else { return }
        freezeToken.waitForIdle(on: gestureFreeze) {
          image = loaded
        }
      } catch {
        guard !Task.isCancelled else { return }
        freezeToken.waitForIdle(on: gestureFreeze) {
          failed = true
        }
      }
    }
  }
}

/// Clean rounded thumbnail strip for non-`!` Markdown image links (`[label](/path/to/img.jpg)`).
struct InlineLinkedImagesRow: View {
  let refs: [DocumentReference]
  let images: [String: UIImage]
  let loading: Bool
  let openImage: (DocumentReference) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if refs.count == 1, let ref = refs.first {
      if let img = images[ref.path] {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          openImage(ref)
        } label: {
          VStack(alignment: .leading, spacing: 5) {
            Image(uiImage: img)
              .resizable()
              .scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: 260)
              .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                  .stroke(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), lineWidth: 0.6)
              )
            Text(verbatim: ref.title)
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("document.image")
      } else if loading {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.85))
          .frame(maxWidth: .infinity)
          .frame(height: 140)
          .overlay { ProgressView().controlSize(.small) }
      }
    } else {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(refs) { ref in
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              openImage(ref)
            } label: {
              ZStack {
                if let img = images[ref.path] {
                  Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                } else {
                  Color(uiColor: .tertiarySystemBackground)
                  if loading {
                    ProgressView().controlSize(.mini)
                  } else {
                    Image(systemName: "photo")
                      .font(.system(size: 16))
                      .foregroundStyle(.secondary.opacity(0.6))
                  }
                }
              }
              .frame(width: 112, height: 80)
              .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .stroke(Color.primary.opacity(scheme == .dark ? 0.14 : 0.09), lineWidth: 0.6)
              )
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
  }
}

private struct RemoteThumbnailTile: View {
  let source: GalleryImageSource
  let device: Device
  let threadId: String
  let width: CGFloat
  let height: CGFloat
  let cornerRadius: CGFloat
  var tier: ModexImageLoader.Tier = .thumb
  var enableContextMenu: Bool = false
  let action: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.modexGestureFreeze) private var gestureFreeze
  @Environment(\.modexImageReloadEpoch) private var imageReloadEpoch
  @State private var freezeToken = ModexGestureFreezeToken()
  @State private var image: UIImage?
  @State private var failed = false
  @State private var imageRetry = 0

  init(
    source: GalleryImageSource,
    device: Device,
    threadId: String,
    width: CGFloat,
    height: CGFloat,
    cornerRadius: CGFloat,
    tier: ModexImageLoader.Tier = .thumb,
    enableContextMenu: Bool = false,
    action: @escaping () -> Void
  ) {
    self.source = source
    self.device = device
    self.threadId = threadId
    self.width = width
    self.height = height
    self.cornerRadius = cornerRadius
    self.tier = tier
    self.enableContextMenu = enableContextMenu
    self.action = action
    _image = State(
      initialValue: ModexImageLoader.cachedBestImage(
        device: device, threadId: threadId, source: source))
  }

  var body: some View {
    let canRetry = image == nil && failed && source.isDesktopPhoto
    let tile = Button {
      if canRetry { imageRetry += 1 } else { action() }
    } label: {
      ZStack {
        Color(uiColor: .secondarySystemBackground)
        if let image {
          Image(uiImage: image)
            .resizable()
            .scaledToFill()
        } else if canRetry {
          Label("重试", systemImage: "arrow.clockwise")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .accessibilityLabel("轻点重新加载图片")
        } else if failed {
          Image(systemName: "photo")
            .font(.system(size: 16))
            .foregroundStyle(.secondary.opacity(0.55))
        } else {
          ProgressView().controlSize(.mini)
        }
      }
      .frame(width: width, height: height)
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .stroke(Color.primary.opacity(scheme == .dark ? 0.16 : 0.10), lineWidth: 0.6)
      )
    }
    .buttonStyle(.plain)

    Group {
      if enableContextMenu && !canRetry {
        tile.contextMenu {
          Button("查看大图", systemImage: "arrow.up.left.and.arrow.down.right", action: action)
          if let image {
            Button("保存到相册", systemImage: "square.and.arrow.down") {
              Task { await ModexImageActions.saveWithFeedback(data: nil, fallbackImage: image) }
            }
            Button("拷贝图片", systemImage: "doc.on.doc") {
              UIPasteboard.general.image = image
              UINotificationFeedbackGenerator().notificationOccurred(.success)
              CopiedHUD.show(String(localized: "已拷贝图片"))
            }
          }
        }
      } else {
        tile
      }
    }
    .onDisappear { freezeToken.cancel() }
    .task(id: "\(source.cacheIdentifier)#\(imageReloadEpoch)#\(imageRetry)") {
      if image != nil { return }
      failed = false
      do {
        let loaded = try await ModexImageLoader.loadImage(
          device: device, threadId: threadId, source: source, tier: tier)
        guard !Task.isCancelled else { return }
        freezeToken.waitForIdle(on: gestureFreeze) {
          image = loaded
        }
      } catch {
        guard !Task.isCancelled else { return }
        freezeToken.waitForIdle(on: gestureFreeze) {
          failed = true
        }
      }
    }
  }
}

struct SavedPhoto: View {
  struct Reply: Decodable { let image: Data }
  let image: ChatImageRef
  let device: Device
  let thread: String
  @Environment(\.dismiss) private var dismiss
  @State private var loaded: UIImage?
  @State private var error: String?
  @State private var scale: CGFloat = 1
  var body: some View {
    ZStack(alignment: .topTrailing) {
      Color.black.ignoresSafeArea()
      Group {
        if let loaded {
          ScrollView([.vertical, .horizontal]) {
            Image(uiImage: loaded).resizable().scaledToFit()
              .containerRelativeFrame([.horizontal, .vertical]) { n, _ in n * scale }
              .onTapGesture(count: 2) { withAnimation { scale = scale == 1 ? 2.5 : 1 } }
          }.simultaneousGesture(
            MagnifyGesture().onChanged { v in scale = max(1, min(4, v.magnification)) })
        } else if let error {
          Text(error).foregroundStyle(.white)
        } else {
          ProgressView().tint(.white)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      Button("关闭", systemImage: "xmark.circle.fill") { dismiss() }.labelStyle(.iconOnly)
        .font(.title).foregroundStyle(.white, .gray).padding()
    }
    .task {
      do {
        let args = [
          "thread": thread, "turn": image.turnId, "item": image.itemId,
          "source": image.sourceKey ?? "", "index": String(image.index),
        ]
        let result = try await API.fetch(Reply.self, device, API.path("image", args))
        guard
          let cg = await Task.detached(operation: { PhotoDraft.resize(result.image, limit: 3200) })
            .value
        else { throw LinkFailure.rejected }
        if !Task.isCancelled { loaded = UIImage(cgImage: cg) }
      } catch { self.error = String(localized: "图片暂时无法读取，请在电脑上查看。") }
    }
  }
}

extension Conversation {
  func addPhotos(_ selection: [PhotosPickerItem]) async {
    guard !importing, !busy, !denied else { return }
    let remaining = max(0, PhotoDraft.maxPhotos - photos.count)
    guard remaining > 0 else {
      error = String(localized: "单条消息最多附加 \(PhotoDraft.maxPhotos) 张图片。")
      return
    }
    importing = true
    defer { importing = false }
    for item in selection.prefix(remaining) {
      guard let bytes = try? await item.loadTransferable(type: Data.self),
        let photo = await Task.detached(operation: { PhotoDraft.make(bytes) }).value
      else {
        error = String(localized: "无法导入这张图片，请选择其他照片。")
        continue
      }
      guard !Task.isCancelled && !denied else { return }
      photos.append(photo)
    }
  }

  func addImages(_ images: [UIImage]) async {
    guard !importing, !busy, !denied, !images.isEmpty else { return }
    let remaining = max(0, PhotoDraft.maxPhotos - photos.count)
    guard remaining > 0 else {
      error = String(localized: "单条消息最多附加 \(PhotoDraft.maxPhotos) 张图片。")
      return
    }
    importing = true
    defer { importing = false }
    for image in images.prefix(remaining) {
      let photo = await Task.detached(operation: { PhotoDraft.make(from: image) }).value
      guard !Task.isCancelled && !denied else { return }
      if let photo {
        photos.append(photo)
      } else {
        error = String(localized: "无法处理这张图片，请重试。")
      }
    }
    if images.count > remaining {
      error = String(localized: "最多附加 \(PhotoDraft.maxPhotos) 张图片，已导入前 \(remaining) 张。")
    }
  }

  func replacePhoto(id: UUID, with image: UIImage) async {
    guard !denied else { return }
    let replacement = await Task.detached(operation: { PhotoDraft.make(from: image) }).value
    guard let replacement, !denied else {
      error = String(localized: "无法保存编辑后的图片。")
      return
    }
    if let idx = photos.firstIndex(where: { $0.id == id }) {
      photos[idx] = replacement
    }
  }
}
