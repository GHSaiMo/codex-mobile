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
      return allGenerated ? "正在生成图像…" : "正在查看图像…"
    }
    return allGenerated ? "已生成 \(count) 张图像" : "已查看 \(count) 张图像"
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
        RemoteThumbnailTile(
          source: .chatImage(first),
          device: device,
          threadId: threadId,
          width: 176,
          height: 124,
          cornerRadius: 14,
          tier: .preview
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
                cornerRadius: 12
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
  let action: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.modexGestureFreeze) private var gestureFreeze
  @State private var freezeToken = ModexGestureFreezeToken()
  @State private var image: UIImage?
  @State private var failed = false

  init(
    source: GalleryImageSource,
    device: Device,
    threadId: String,
    width: CGFloat,
    height: CGFloat,
    cornerRadius: CGFloat,
    tier: ModexImageLoader.Tier = .thumb,
    action: @escaping () -> Void
  ) {
    self.source = source
    self.device = device
    self.threadId = threadId
    self.width = width
    self.height = height
    self.cornerRadius = cornerRadius
    self.tier = tier
    self.action = action
    _image = State(
      initialValue: ModexImageLoader.cachedBestImage(
        device: device, threadId: threadId, source: source))
  }

  var body: some View {
    Button(action: action) {
      ZStack {
        Color(uiColor: .secondarySystemBackground)
        if let image {
          Image(uiImage: image)
            .resizable()
            .scaledToFill()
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
    .onDisappear { freezeToken.cancel() }
    .task(id: source.cacheIdentifier) {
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
