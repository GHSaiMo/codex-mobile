import ImageIO
import PhotosUI
import SwiftUI

struct PhotoDraft: Identifiable {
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
        encoded.count <= 1536 * 1024, let small = resize(encoded, limit: 180)
      {
        return PhotoDraft(data: encoded, thumbnail: UIImage(cgImage: small))
      }
    }
    return nil
  }
}
struct PhotoStrip: View {
  @ObservedObject var chat: Conversation
  var body: some View {
    HStack(spacing: 10) {
      ForEach(chat.photos) { photo in
        Image(uiImage: photo.thumbnail).resizable().scaledToFill().frame(width: 58, height: 58)
          .clipShape(RoundedRectangle(cornerRadius: 12))
          .overlay(alignment: .topTrailing) {
            Button {
              chat.photos.removeAll { $0.id == photo.id }
            } label: {
              Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.65))
            }.offset(x: 4, y: -4).accessibilityLabel("移除图片").disabled(chat.busy)
          }
      }
      if chat.importing { ProgressView() }
    }.padding(.horizontal, 16).padding(.top, 3)
  }
}
struct ChatImageRef: Codable, Identifiable, Equatable {
  let itemId, turnId: String
  let index: Int
  let sourceKey: String?
  var id: String { turnId + "-" + itemId + "-" + String(index) }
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
      } catch { self.error = "图片暂时无法读取，请在电脑上查看。" }
    }
  }
}
extension Conversation {
  func addPhotos(_ selection: [PhotosPickerItem]) async {
    guard !importing, !busy, !denied else { return }
    importing = true
    defer { importing = false }
    for item in selection.prefix(3 - photos.count) {
      guard let bytes = try? await item.loadTransferable(type: Data.self),
        let photo = await Task.detached(operation: { PhotoDraft.make(bytes) }).value
      else {
        error = "无法导入这张图片，请选择其他照片。"
        continue
      }
      guard !Task.isCancelled && !denied else { return }
      photos.append(photo)
    }
  }
}
