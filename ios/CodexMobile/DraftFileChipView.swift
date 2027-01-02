// Adapted from Multigravity's DraftFileChipView & WeChatChatArchiveSheet. See ../Multigravity-LICENSE.txt.
import QuickLook
import SwiftUI
import UIKit

/// Square file type badge (zero magenta/purple):
/// - WeChat chat archive (`聊天记录*.zip`) uses WeChat signature green `#07C160` with twin chat bubbles
/// - PDF, Office docs, archives, code, audio, video, images use crisp SF Symbols & restrained palette.
struct FileTypeBadge: View {
  let fileName: String
  var size: CGFloat = 36

  private var ext: String {
    (fileName as NSString).pathExtension.lowercased()
  }

  private var isWeChat: Bool {
    AttachmentRules.isWeChatChatArchive(fileName)
  }

  private var visual: (symbol: String, color: Color) {
    switch ext {
    case "pdf":
      return ("doc.richtext.fill", Color(red: 0.86, green: 0.24, blue: 0.24))
    case "zip", "tar", "gz", "tgz", "7z", "rar":
      return ("doc.zipper", Color(red: 0.85, green: 0.55, blue: 0.12))
    case "doc", "docx", "rtf", "pages", "odt":
      return ("doc.text.fill", Color(red: 0.20, green: 0.48, blue: 0.92))
    case "xls", "xlsx", "xlsm", "csv", "tsv", "numbers":
      return ("tablecells.fill", Color(red: 0.13, green: 0.65, blue: 0.36))
    case "ppt", "pptx", "key", "odp":
      return ("play.rectangle.fill", Color(red: 0.90, green: 0.44, blue: 0.15))
    case "mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "amr":
      return ("waveform", Color(red: 0.08, green: 0.68, blue: 0.62))
    case "mp4", "mov", "m4v", "webm", "mkv", "avi":
      return ("film.fill", Color(red: 0.23, green: 0.51, blue: 0.96))
    case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp":
      return ("photo.fill", Color(red: 0.06, green: 0.65, blue: 0.72))
    case "md", "markdown", "txt", "log":
      return ("doc.plaintext.fill", Color(red: 0.39, green: 0.45, blue: 0.55))
    case "swift", "go", "py", "ts", "tsx", "js", "jsx", "kt", "java", "rs", "c", "cpp", "h",
      "json", "yaml", "yml", "toml", "sh", "sql", "html", "css":
      return ("chevron.left.forwardslash.chevron.right", Color.indigo)
    default:
      return ("doc.fill", Color.indigo)
    }
  }

  var body: some View {
    let cornerRadius = max(8, size * 0.24)
    if isWeChat {
      ZStack {
        Color(red: 0x07 / 255.0, green: 0xC1 / 255.0, blue: 0x60 / 255.0)
        Image(systemName: "bubble.left.and.bubble.right.fill")
          .font(.system(size: size * 0.44, weight: .semibold))
          .foregroundStyle(.white)
      }
      .frame(width: size, height: size)
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    } else {
      let info = visual
      ZStack {
        info.color.opacity(0.14)
        VStack(spacing: 1) {
          Image(systemName: info.symbol)
            .font(.system(size: size * 0.40, weight: .semibold))
            .foregroundStyle(info.color)
          if size >= 44 && !ext.isEmpty {
            Text(ext.uppercased().prefix(4))
              .font(.system(size: max(8, size * 0.16), weight: .bold))
              .foregroundStyle(info.color.opacity(0.9))
              .lineLimit(1)
          }
        }
      }
      .frame(width: size, height: size)
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .strokeBorder(info.color.opacity(0.28), lineWidth: 0.6)
      )
    }
  }
}

/// Chip for a non-image file attached to the composer draft.
struct DraftFileChipView: View {
  let file: DraftFile
  let onRemove: () -> Void
  let onRetry: () -> Void

  private var isBusy: Bool { file.state == .pending || file.state == .uploading }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Button {
        if file.state == .failed { onRetry() }
      } label: {
        HStack(spacing: 8) {
          ZStack {
            FileTypeBadge(fileName: file.name, size: 36)
            if isBusy {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.48))
                .frame(width: 36, height: 36)
              UploadProgressRing(
                progress: file.state == .uploading && file.progress > 0 ? file.progress : nil,
                size: 22,
                lineWidth: 2.5
              )
            } else if file.state == .failed {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.50))
                .frame(width: 36, height: 36)
              Image(systemName: "arrow.clockwise")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            }
          }
          VStack(alignment: .leading, spacing: 1.5) {
            Text(file.name)
              .font(.system(size: 13, weight: .medium))
              .lineLimit(1)
              .truncationMode(.middle)
              .foregroundStyle(.primary)
            Text(subtitle)
              .font(.system(size: 11))
              .monospacedDigit()
              .foregroundStyle(file.state == .failed ? Color.red : Color.secondary)
              .lineLimit(1)
          }
          .padding(.trailing, 10)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
        .frame(maxWidth: 240, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .stroke(
              file.state == .failed ? Color.red : Color.secondary.opacity(0.24),
              lineWidth: 0.9
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
      }
      .buttonStyle(.plain)
      .allowsHitTesting(file.state == .failed)

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onRemove()
      } label: {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 16))
          .foregroundStyle(.white)
          .background(Circle().fill(Color.black.opacity(0.65)))
      }
      .buttonStyle(.plain)
      .offset(x: 4, y: -4)
      .accessibilityLabel("移除附件")
    }
    .padding(.top, 4)
    .padding(.trailing, 4)
  }

  private var subtitle: String {
    let sizeText = AttachmentRules.formatFileSize(file.size)
    let prefix = AttachmentRules.isWeChatChatArchive(file.name)
      ? String(localized: "微信聊天记录 · \(sizeText)")
      : sizeText
    switch file.state {
    case .failed:
      return String(localized: "上传失败，点按重试")
    case .done:
      return prefix
    case .uploading where file.progress > 0:
      let pct = max(1, min(99, Int((file.progress * 100).rounded())))
      return "\(prefix) · \(pct)%"
    default:
      return String(localized: "\(prefix) · 上传中")
    }
  }
}

private struct UploadProgressRing: View {
  let progress: Double?
  var size: CGFloat = 22
  var lineWidth: CGFloat = 2.5

  var body: some View {
    if let progress, progress > 0 {
      let clamped = min(max(progress, 0.04), 1.0)
      ZStack {
        Circle().stroke(Color.white.opacity(0.28), lineWidth: lineWidth)
        Circle()
          .trim(from: 0, to: clamped)
          .stroke(Color.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
          .rotationEffect(.degrees(-90))
          .animation(.linear(duration: 0.1), value: clamped)
      }
      .frame(width: size, height: size)
    } else {
      ProgressView()
        .controlSize(.mini)
        .tint(.white)
    }
  }
}

/// File attachment card rendered inside sent or optimistic user message bubbles.
struct MessageFileCardView: View {
  let file: AttachmentRules.ParsedFile
  let onTap: (() -> Void)?

  private var typeLabel: String {
    AttachmentRules.isWeChatChatArchive(file.name)
      ? String(localized: "微信聊天记录")
      : (file.ext.isEmpty ? "FILE" : file.ext.uppercased())
  }

  var body: some View {
    Button {
      onTap?()
    } label: {
      HStack(spacing: 10) {
        FileTypeBadge(fileName: file.name, size: 36)
        VStack(alignment: .leading, spacing: 1.5) {
          Text(file.name)
            .font(.system(size: 13.5, weight: .medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.primary)
          Text("\(typeLabel) · \(file.sizeLabel)")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if onTap != nil {
          Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .frame(maxWidth: 280, alignment: .leading)
      .background(Color(uiColor: .secondarySystemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.secondary.opacity(0.22), lineWidth: 0.6)
      )
    }
    .buttonStyle(.plain)
    .disabled(onTap == nil)
  }
}

// MARK: - Attachment & WeChat Archive Preview Sheets

struct AttachmentPreviewTarget: Identifiable, Hashable {
  var id: String { "\(attachmentId)|\(name)" }
  let attachmentId: String
  let name: String
  let isZip: Bool
}

private struct PreviewTempFile: Identifiable {
  let id = UUID()
  let url: URL
  func remove() { AttachmentPreviewTempStore.removePreviewFile(url) }
}

struct AttachmentPreviewSheet: View {
  let device: Device
  let target: AttachmentPreviewTarget

  @Environment(\.dismiss) private var dismiss
  @State private var archive: WeChatChatArchive?
  @State private var downloadedFile: PreviewTempFile?
  @State private var loading = true
  @State private var errorMessage: String?
  @State private var previewingEntry: PreviewTempFile?
  @State private var loadingEntryPath: String?

  private static let avatarPalette: [Color] = [
    .indigo, .blue, .teal, .green, .orange,
    Color(red: 0.25, green: 0.52, blue: 0.82),
    Color(red: 0.14, green: 0.62, blue: 0.56),
    Color(red: 0.78, green: 0.45, blue: 0.14),
  ]

  var body: some View {
    NavigationStack {
      Group {
        if loading {
          VStack(spacing: 12) {
            ProgressView()
            Text("正在加载附件…")
              .font(.system(size: 13.5))
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
          ContentUnavailableView {
            Label("无法预览附件", systemImage: "exclamationmark.triangle")
          } description: {
            Text(errorMessage)
          } actions: {
            Button("重试") { Task { await loadContent() } }
          }
        } else if let archive {
          if archive.isWeChatArchive {
            weChatArchiveList(archive)
          } else {
            genericZipEntriesList(archive)
          }
        } else if let downloadedFile {
          ModexQuickLookView(url: downloadedFile.url)
            .ignoresSafeArea(edges: .bottom)
        }
      }
      .navigationTitle(archive?.isWeChatArchive == true ? archive!.title : target.name)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("关闭") { dismiss() }
        }
        if let file = downloadedFile {
          ToolbarItem(placement: .topBarTrailing) {
            ShareLink(item: file.url) {
              Image(systemName: "square.and.arrow.up")
            }
          }
        }
      }
    }
    .presentationDetents([.large])
    .task { await loadContent() }
    .onDisappear {
      downloadedFile?.remove()
      downloadedFile = nil
      previewingEntry?.remove()
      previewingEntry = nil
    }
    .sheet(item: $previewingEntry) { entry in
      NavigationStack {
        ModexQuickLookView(url: entry.url)
          .ignoresSafeArea(edges: .bottom)
          .navigationTitle(entry.url.lastPathComponent)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .topBarLeading) {
              Button("关闭") { previewingEntry = nil }
            }
            ToolbarItem(placement: .topBarTrailing) {
              ShareLink(item: entry.url) {
                Image(systemName: "square.and.arrow.up")
              }
            }
          }
      }
      .onDisappear { entry.remove() }
    }
  }

  private func loadContent() async {
    loading = true
    errorMessage = nil
    defer { loading = false }
    do {
      if target.isZip {
        archive = try await API.fetchWeChatArchive(device, attachmentId: target.attachmentId)
      } else {
        let data = try await API.fetchAttachmentData(device, attachmentId: target.attachmentId)
        guard !Task.isCancelled else { return }
        let url = try writePreviewTempFile(data: data, name: target.name)
        downloadedFile?.remove()
        downloadedFile = PreviewTempFile(url: url)
      }
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func openZipEntry(_ entryPath: String, fileName: String) {
    guard loadingEntryPath == nil else { return }
    loadingEntryPath = entryPath
    Task {
      defer { loadingEntryPath = nil }
      do {
        let data = try await API.fetchWeChatArchiveEntry(
          device, attachmentId: target.attachmentId, entryPath: entryPath)
        let url = try writePreviewTempFile(data: data, name: fileName)
        previewingEntry?.remove()
        previewingEntry = PreviewTempFile(url: url)
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func writePreviewTempFile(data: Data, name: String) throws -> URL {
    try AttachmentPreviewTempStore.writeProtectedPreviewFile(data: data, name: name)
  }

  private func weChatArchiveList(_ archive: WeChatChatArchive) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          FileTypeBadge(fileName: target.name, size: 30)
          VStack(alignment: .leading, spacing: 2) {
            Text(archive.fileName)
              .font(.system(size: 13.5, weight: .semibold))
              .lineLimit(1)
            Text(
              [
                archive.dateRange.isEmpty ? nil : archive.dateRange,
                String(localized: "\(archive.messageCount) 条记录"),
              ].compactMap { $0 }.joined(separator: " · ")
            )
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
          }
          Spacer()
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

        ForEach(archive.messages) { msg in
          HStack(alignment: .top, spacing: 10) {
            let color = Self.avatarPalette[abs(msg.colorIndex) % Self.avatarPalette.count]
            Text(msg.senderInitial)
              .font(.system(size: 13, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 32, height: 32)
              .background(color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 6) {
                Text(msg.sender)
                  .font(.system(size: 13, weight: .semibold))
                  .foregroundStyle(.primary)
                Spacer()
                Text(msg.displayTime)
                  .font(.system(size: 11))
                  .foregroundStyle(.secondary)
                  .monospacedDigit()
              }

              if let mediaEntry = msg.mediaEntry, !mediaEntry.isEmpty {
                Button {
                  openZipEntry(mediaEntry, fileName: msg.mediaName ?? (mediaEntry as NSString).lastPathComponent)
                } label: {
                  HStack(spacing: 8) {
                    FileTypeBadge(fileName: msg.mediaName ?? mediaEntry, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                      Text(msg.mediaName ?? (mediaEntry as NSString).lastPathComponent)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                      if let sz = msg.mediaSize, sz > 0 {
                        Text(AttachmentRules.formatFileSize(Int64(sz)))
                          .font(.system(size: 11))
                          .foregroundStyle(.secondary)
                      }
                    }
                    Spacer()
                    if loadingEntryPath == mediaEntry {
                      ProgressView().controlSize(.mini)
                    } else {
                      Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.indigo)
                    }
                  }
                  .padding(9)
                  .background(
                    Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
              } else if !msg.text.isEmpty {
                Text(verbatim: msg.text)
                  .font(.system(size: 14))
                  .foregroundStyle(.primary)
                  .textSelection(.enabled)
              }
            }
          }
          .padding(.vertical, 4)
          Divider().opacity(0.35)
        }
      }
      .padding(16)
    }
  }

  private func genericZipEntriesList(_ archive: WeChatChatArchive) -> some View {
    List {
      Section("压缩包文件列表（\(archive.entries?.count ?? 0)）") {
        ForEach(archive.entries ?? []) { entry in
          Button {
            openZipEntry(entry.path, fileName: entry.name)
          } label: {
            HStack(spacing: 10) {
              FileTypeBadge(fileName: entry.name, size: 32)
              VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                  .font(.system(size: 14, weight: .medium))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                Text("\(entry.path) · \(AttachmentRules.formatFileSize(Int64(entry.size)))")
                  .font(.system(size: 11.5))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer()
              if loadingEntryPath == entry.path {
                ProgressView().controlSize(.mini)
              }
            }
          }
          .buttonStyle(.plain)
        }
      }
    }
  }
}

private struct ModexQuickLookView: UIViewControllerRepresentable {
  let url: URL

  func makeCoordinator() -> Coordinator { Coordinator(url: url) }

  func makeUIViewController(context: Context) -> QLPreviewController {
    let controller = QLPreviewController()
    controller.dataSource = context.coordinator
    controller.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
    if context.coordinator.url != url {
      context.coordinator.url = url
      uiViewController.reloadData()
    }
  }

  final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    var url: URL
    init(url: URL) { self.url = url }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> QLPreviewItem
    {
      url as NSURL
    }
    func previewController(
      _ controller: QLPreviewController, shouldOpen url: URL, for item: QLPreviewItem
    ) -> Bool {
      false
    }
  }
}
