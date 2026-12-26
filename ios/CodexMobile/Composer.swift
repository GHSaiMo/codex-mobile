// Classic toolbar, Liquid Glass attachment popover, unified floating composer,
// and expanded editor adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

// MARK: - Local Quick Prompt Templates (UserDefaults Persistence)

struct LocalPromptTemplate: Codable, Identifiable, Equatable {
  var id: UUID = UUID()
  var title: String
  var prompt: String
  var icon: String = "text.badge.star"

  static let defaults: [LocalPromptTemplate] = [
    LocalPromptTemplate(
      title: "代码审查",
      prompt: "请审查本次改动，重点检查边界条件、并发安全、性能隐患与潜在回归，按严重程度列出。",
      icon: "checkmark.shield"
    ),
    LocalPromptTemplate(
      title: "解释原理",
      prompt: "请从第一性原理拆解这段实现的核心逻辑、数据流与关键取舍，并举例说明。",
      icon: "lightbulb"
    ),
    LocalPromptTemplate(
      title: "编写单测",
      prompt: "请为相关逻辑补充高覆盖率单元测试，覆盖正常路径、边界输入与异常分支。",
      icon: "testtube.2"
    ),
    LocalPromptTemplate(
      title: "总结改动",
      prompt: "请用简洁条目总结目前为止的关键改动、验证结果与遗留风险。",
      icon: "list.bullet.clipboard"
    ),
  ]
}

@MainActor
final class ModexPromptTemplateStore: ObservableObject {
  static let shared = ModexPromptTemplateStore()
  private static let storageKey = "modex.local.promptTemplates.v1"

  @Published var templates: [LocalPromptTemplate] = []

  private init() {
    if let data = UserDefaults.standard.data(forKey: Self.storageKey),
      let decoded = try? JSONDecoder().decode([LocalPromptTemplate].self, from: data)
    {
      templates = decoded
    } else {
      templates = LocalPromptTemplate.defaults
    }
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(templates) {
      UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
  }

  func add(title: String, prompt: String, icon: String = "text.badge.star") {
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanTitle.isEmpty, !cleanPrompt.isEmpty else { return }
    templates.insert(
      LocalPromptTemplate(title: cleanTitle, prompt: cleanPrompt, icon: icon), at: 0)
    persist()
  }

  func update(_ item: LocalPromptTemplate) {
    guard let idx = templates.firstIndex(where: { $0.id == item.id }) else { return }
    templates[idx] = item
    persist()
  }

  func delete(id: UUID) {
    templates.removeAll { $0.id == id }
    persist()
  }
}

// MARK: - Unified Floating Composer Glass Surface (Matches MGY ComposerGlassCard)

private struct ComposerGlassCardBackground<S: Shape>: View {
  @Environment(\.colorScheme) private var scheme
  let shape: S

  var body: some View {
    ZStack {
      shape.fill(.regularMaterial)
      shape.fill(
        scheme == .dark
          ? Color(red: 0.115, green: 0.12, blue: 0.14).opacity(0.84)
          : Color(uiColor: .secondarySystemGroupedBackground).opacity(0.88)
      )
    }
  }
}

private struct ComposerGlassCardBorder<S: InsettableShape>: View {
  @Environment(\.colorScheme) private var scheme
  let shape: S

  var body: some View {
    shape
      .strokeBorder(
        LinearGradient(
          colors: scheme == .dark
            ? [Color.white.opacity(0.20), Color.white.opacity(0.07)]
            : [Color.black.opacity(0.10), Color.black.opacity(0.04)],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ),
        lineWidth: 0.85
      )
      .allowsHitTesting(false)
  }
}

// MARK: - Liquid Glass Attachment Popover (Anchored Above `+`, Preserves Keyboard Focus)

private struct ChatAttachmentGlassPopover: View {
  let allowsImages: Bool
  let remainingImages: Int
  let canSearchFiles: Bool
  let isExpanded: Bool
  let isDisabled: Bool
  let onCamera: () -> Void
  let onScanDocument: () -> Void
  let onPhotos: () -> Void
  let onImportDocument: () -> Void
  let onMentionFiles: () -> Void
  let onPasteClipboard: () -> Void
  let onExpandEditor: () -> Void
  let onDismiss: () -> Void

  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)
    let scannerAvailable = VNDocumentCameraViewController.isSupported

    VStack(alignment: .leading, spacing: 4) {
      glassRow(
        icon: "camera.fill",
        title: "拍照",
        disabled: !allowsImages || remainingImages <= 0,
        trailingIcon: (allowsImages && scannerAvailable) ? "doc.viewfinder" : nil,
        trailingLabel: "扫描文稿",
        trailingDisabled: !allowsImages || remainingImages <= 0,
        action: onCamera,
        trailingAction: (allowsImages && scannerAvailable) ? onScanDocument : nil
      )

      glassRow(
        icon: "photo.on.rectangle.angled",
        title: remainingImages < PhotoDraft.maxPhotos
          ? "相册图片（还可添加 \(remainingImages) 张）" : "相册图片",
        disabled: !allowsImages || remainingImages <= 0,
        action: onPhotos
      )

      glassRow(
        icon: "doc.text",
        title: "导入文档与代码",
        disabled: false,
        action: onImportDocument
      )

      glassRow(
        icon: "at",
        title: "引用项目文件",
        disabled: !canSearchFiles,
        action: onMentionFiles
      )

      glassRow(
        icon: "doc.on.clipboard",
        title: "粘贴剪贴板",
        disabled: false,
        trailingIcon: isExpanded ? nil : "arrow.up.left.and.arrow.down.right",
        trailingLabel: "全屏编辑",
        trailingDisabled: false,
        action: onPasteClipboard,
        trailingAction: isExpanded ? nil : onExpandEditor
      )
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 12)
    .frame(width: 274)
    .disabled(isDisabled)
    .background {
      ZStack {
        cardShape.fill(.ultraThinMaterial)
        cardShape.fill(
          scheme == .dark
            ? Color(red: 0.11, green: 0.115, blue: 0.135).opacity(0.68)
            : Color.white.opacity(0.78)
        )
      }
    }
    .clipShape(cardShape)
    .overlay {
      cardShape
        .strokeBorder(
          LinearGradient(
            colors: scheme == .dark
              ? [Color.white.opacity(0.24), Color.white.opacity(0.07)]
              : [Color.black.opacity(0.12), Color.black.opacity(0.05)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          ),
          lineWidth: 0.9
        )
        .allowsHitTesting(false)
    }
    .shadow(
      color: Color.black.opacity(scheme == .dark ? 0.40 : 0.15),
      radius: 22, x: 0, y: 8
    )
    .transition(
      .asymmetric(
        insertion: .opacity.combined(with: .scale(scale: 0.90, anchor: .bottomLeading)),
        removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .bottomLeading))
      )
    )
  }

  private func glassRow(
    icon: String,
    title: String,
    disabled: Bool,
    trailingIcon: String? = nil,
    trailingLabel: String = "",
    trailingDisabled: Bool = false,
    action: @escaping () -> Void,
    trailingAction: (() -> Void)? = nil
  ) -> some View {
    HStack(spacing: 8) {
      Button {
        guard !disabled else {
          UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
          return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onDismiss()
        action()
      } label: {
        HStack(spacing: 12) {
          ZStack {
            Circle()
              .fill(Color.primary.opacity(scheme == .dark ? 0.11 : 0.07))
              .frame(width: 36, height: 36)
            Image(systemName: icon)
              .font(.system(size: 15.5, weight: .medium))
              .foregroundStyle(disabled ? Color.secondary : Color.indigo)
          }
          Text(title)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(disabled ? Color.secondary : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.84)
          Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.leading, 3)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if let trailingIcon, let trailingAction {
        Button {
          guard !trailingDisabled else {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            return
          }
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          onDismiss()
          trailingAction()
        } label: {
          Image(systemName: trailingIcon)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(trailingDisabled ? Color.secondary.opacity(0.45) : Color.secondary)
            .frame(width: 32, height: 32)
            .background(
              Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 2)
        .accessibilityLabel(trailingLabel)
      }
    }
  }
}

// MARK: - Full-Screen Attachment Popover Host (Tap-Outside Dismiss & Z-Index Hoisting)

@MainActor
final class ComposerPopoverBridge: ObservableObject {
  struct Presentation {
    let anchorRect: CGRect
    let allowsImages: Bool
    let remainingImages: Int
    let canSearchFiles: Bool
    let isExpanded: Bool
    let isDisabled: Bool
    let onCamera: () -> Void
    let onScanDocument: () -> Void
    let onPhotos: () -> Void
    let onImportDocument: () -> Void
    let onMentionFiles: () -> Void
    let onPasteClipboard: () -> Void
    let onExpandEditor: () -> Void
    let onDismiss: () -> Void
  }

  nonisolated static let coordinateSpaceName = "modexComposerPopoverHost"
  @Published var presentation: Presentation?
}

private enum ComposerPopoverBridgeKey: EnvironmentKey {
  static let defaultValue: ComposerPopoverBridge? = nil
}

extension EnvironmentValues {
  var composerPopoverBridge: ComposerPopoverBridge? {
    get { self[ComposerPopoverBridgeKey.self] }
    set { self[ComposerPopoverBridgeKey.self] = newValue }
  }
}

private struct ComposerPopoverHostModifier: ViewModifier {
  @StateObject private var bridge = ComposerPopoverBridge()

  func body(content: Content) -> some View {
    content
      .coordinateSpace(name: ComposerPopoverBridge.coordinateSpaceName)
      .environment(\.composerPopoverBridge, bridge)
      .overlay {
        GeometryReader { proxy in
          if let p = bridge.presentation {
            let leadingOffset: CGFloat = {
              if p.anchorRect.width > 0 {
                return min(max(12, p.anchorRect.minX - 6), max(12, proxy.size.width - 272))
              }
              return 14
            }()
            let bottomOffset: CGFloat = {
              if p.anchorRect.height > 0 {
                return max(12, proxy.size.height - p.anchorRect.minY + 10)
              }
              return 72
            }()
            ZStack(alignment: .bottomLeading) {
              Color.black.opacity(0.001)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                  UIImpactFeedbackGenerator(style: .light).impactOccurred()
                  p.onDismiss()
                }

              ChatAttachmentGlassPopover(
                allowsImages: p.allowsImages,
                remainingImages: p.remainingImages,
                canSearchFiles: p.canSearchFiles,
                isExpanded: p.isExpanded,
                isDisabled: p.isDisabled,
                onCamera: p.onCamera,
                onScanDocument: p.onScanDocument,
                onPhotos: p.onPhotos,
                onImportDocument: p.onImportDocument,
                onMentionFiles: p.onMentionFiles,
                onPasteClipboard: p.onPasteClipboard,
                onExpandEditor: p.onExpandEditor,
                onDismiss: p.onDismiss
              )
              .padding(.leading, leadingOffset)
              .padding(.bottom, bottomOffset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .transition(
              .asymmetric(
                insertion: .scale(scale: 0.88, anchor: .bottomLeading).combined(with: .opacity),
                removal: .scale(scale: 0.92, anchor: .bottomLeading).combined(with: .opacity)
              )
            )
            .zIndex(480)
          }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: bridge.presentation != nil)
      }
  }
}

extension View {
  func modexComposerPopoverHost() -> some View {
    modifier(ComposerPopoverHostModifier())
  }
}

// MARK: - ChatComposer

struct ChatComposer: View {
  @ObservedObject var chat: Conversation
  @EnvironmentObject private var deck: ModelDeck
  @ObservedObject private var templateStore = ModexPromptTemplateStore.shared
  @Environment(\.canChooseSpeed) private var canChooseSpeed
  @Environment(\.composerPopoverBridge) private var popoverBridge
  let full: Bool
  @Binding var expanded: Bool
  @Binding var follow: Bool
  let open: (ComposerAction) -> Void
  @State private var selection = DraftSelection()
  @State private var writing = false
  @State private var more = false
  @State private var plusAnchorRect: CGRect = .zero
  @State private var importText = false
  @State private var showPhotosPicker = false
  @State private var selectedPhotoItems: [PhotosPickerItem] = []
  @State private var showCamera = false
  @State private var showDocumentScanner = false
  @State private var showStopConfirm = false
  @State private var showTemplatesSheet = false
  @AppStorage("composer.delivery") private var delivery = MessageDelivery.immediate
  @AppStorage("composer.floating") private var floating = false
  @AppStorage("composer.autofocus") private var autofocus = true
  @AppStorage("composer.slash") private var slash = true
  @AppStorage("chat.confirmBeforeStop") private var confirmBeforeStop = false
  @State private var stopGuard = false
  @State private var previewQuote: QuotedText?
  @State private var dismissed: DraftSelection.Trigger?
  @State private var multiline = false
  @State private var lastLongPress: Date = .distantPast
  @Environment(\.scenePhase) private var phase

  private var activeRow: ModelPickerRow? {
    let choice = deck.active(chat)
    return deck.rows.first { $0.id == choice.model }
  }
  private var allowsImages: Bool {
    guard full else { return true }
    if chat.live {
      return deck.rows.first(where: { $0.id == chat.settings?.model })?.images != false
    }
    return activeRow?.images != false
  }
  private var remainingImageSlots: Int {
    max(0, PhotoDraft.maxPhotos - chat.photos.count)
  }
  private var speedRow: ModelPickerRow? {
    guard full, canChooseSpeed, let row = activeRow, !row.speeds.isEmpty else { return nil }
    return row
  }

  private var trigger: DraftSelection.Trigger? {
    guard writing, !chat.denied, !chat.busy, chat.streaming, phase == .active, !more else {
      return nil
    }
    let token = selection.trigger(in: chat.draft)
    if token?.files == true && !chat.canSearchFiles { return nil }
    return token
  }
  private func insert(_ value: String, replacing range: NSRange? = nil, separate: Bool = false) {
    var text = chat.draft
    selection.insert(value, into: &text, replacing: range, separate: separate)
    chat.draft = text
    dismissed = nil
    writing = true
  }
  private func show(_ symbol: String) {
    guard symbol != "@" || chat.canSearchFiles else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    if trigger?.files != (symbol == "@") { insert(symbol, separate: true) }
    dismissed = nil
    writing = true
  }
  private func choose(_ item: ComposerOption, for token: DraftSelection.Trigger) {
    guard trigger == token else { return }
    if token.files {
      guard chat.canSearchFiles else { return }
      let path = item.name.contains(where: \.isWhitespace) ? "\"\(item.name)\"" : item.name
      insert("@" + path + " ", replacing: token.range)
    } else if let skill = item.skill, full, skill.enabled {
      if !chat.selectedSkills.contains(where: { $0.id == skill.id }) {
        guard chat.selectedSkills.count < 8 else {
          chat.error = "每次最多选择 8 个技能。"
          return
        }
        chat.selectedSkills.append(skill)
      }
      insert("", replacing: token.range)
    } else if let action = item.action {
      insert("", replacing: token.range)
      if action != .plan { writing = false }
      open(action)
    }
  }

  private func closeMore() {
    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
      more = false
      popoverBridge?.presentation = nil
    }
  }

  private func syncAttachmentPopover() {
    guard let bridge = popoverBridge else { return }
    guard more else {
      if bridge.presentation != nil {
        bridge.presentation = nil
      }
      return
    }
    bridge.presentation = ComposerPopoverBridge.Presentation(
      anchorRect: plusAnchorRect,
      allowsImages: allowsImages,
      remainingImages: remainingImageSlots,
      canSearchFiles: chat.canSearchFiles,
      isExpanded: expanded,
      isDisabled: chat.denied || chat.busy || chat.importing,
      onCamera: openCamera,
      onScanDocument: openDocumentScanner,
      onPhotos: {
        writing = false
        showPhotosPicker = true
      },
      onImportDocument: {
        writing = false
        importText = true
      },
      onMentionFiles: { show("@") },
      onPasteClipboard: handlePasteFromClipboard,
      onExpandEditor: { expand() },
      onDismiss: closeMore
    )
  }

  private func handlePasteFromClipboard() {
    if allowsImages, UIPasteboard.general.hasImages, !UIPasteboard.general.hasStrings {
      let imgs = UIPasteboard.general.images ?? (UIPasteboard.general.image.map { [$0] } ?? [])
      if !imgs.isEmpty {
        Task { await chat.addImages(imgs) }
        return
      }
    }
    if let text = UIPasteboard.general.string, !text.isEmpty {
      insert(text)
    } else if allowsImages, let img = UIPasteboard.general.image {
      Task { await chat.addImages([img]) }
    } else {
      chat.error = "剪贴板为空。"
    }
  }

  private func openCamera() {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
      chat.error = "当前设备不支持拍照。"
      return
    }
    writing = false
    showCamera = true
  }

  private func openDocumentScanner() {
    guard VNDocumentCameraViewController.isSupported else {
      chat.error = "当前设备不支持文稿扫描。"
      return
    }
    writing = false
    showDocumentScanner = true
  }

  private func triggerForkCommand() {
    guard full, chat.canFork, !chat.chat.localDraft else {
      chat.error = "当前会话暂不支持分叉。"
      return
    }
    guard let latestCompleted = chat.turns.last(where: { $0.status == "completed" }) else {
      chat.error = "完成至少一轮对话后可分叉会话。"
      return
    }
    writing = false
    chat.requestedForkTurnID = latestCompleted.id
  }

  private var composerMainStack: some View {
    VStack(alignment: .leading, spacing: expanded ? 0 : 8) {
      if expanded {
        header
      } else {
        if !floating { Divider().opacity(0.45) }
        if let q = chat.queue, !q.items.isEmpty { QueueCard(chat: chat, queue: q) }
      }

      if let editingItem = chat.editingQueueItem {
        queueEditingBanner(editingItem)
      }

      if !floating || expanded {
        notices
      } else {
        floatingAboveNotices
      }

      if !chat.quotes.isEmpty {
        quotesScrollBar
      }

      if expanded {
        expandedComposerBody
      } else if floating {
        unifiedFloatingCard
      } else {
        classicComposerBody
      }
    }
    .padding(.bottom, expanded ? 0 : 6)
    .background(floating && !expanded ? Color.clear : Color(uiColor: .systemBackground))
    .zIndex(20)
  }

  private var quotesScrollBar: some View {
    ScrollView {
      VStack(spacing: 5) {
        ForEach(chat.quotes) { quote in
          ComposerQuoteStripCard(
            item: quote, onTap: { previewQuote = quote },
            onRemove: {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              chat.quotes.removeAll { $0.id == quote.id }
            }
          )
          .disabled(chat.busy)
        }
      }.padding(.horizontal, 16)
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(maxHeight: chat.quotes.count == 1 ? 51 : 106)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var expandedComposerBody: some View {
    Group {
      if !chat.selectedSkills.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack { skillChips }.padding(.horizontal, 16).padding(.top, 6)
        }
      }
      editor.frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider().opacity(0.3)
      HStack(spacing: 8) {
        quickTools
        sendActions(compact: false)
      }
      .padding(.horizontal, 14).padding(.vertical, 8)
      .overlay(alignment: .topLeading) {
        floatingOverlays
      }
    }
  }

  private var composerWithLifecycle: some View {
    composerMainStack
      .onAppear { if chat.chat.localDraft && autofocus { writing = true } }
      .onDisappear {
        chat.flushDraftNow()
        if more {
          more = false
          popoverBridge?.presentation = nil
        }
      }
      .onChange(of: more) { _, _ in syncAttachmentPopover() }
      .onChange(of: plusAnchorRect) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: expanded) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: chat.photos.count) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: chat.busy) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: chat.importing) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: speedRow?.id) { _, model in
        if chat.nextSpeed?.model != model { chat.nextSpeed = nil }
      }
      .onChange(of: speedRow?.speeds) { _, tiers in
        if let speed = chat.nextSpeed, speed.tier != .standard, tiers?.contains(speed.tier) != true {
          chat.nextSpeed = nil
        }
      }
      .onChange(of: chat.quotes.count) { before, after in
        if after > before && !chat.denied && !chat.busy { writing = true }
      }
      .onChange(of: chat.editingQueueItem?.id) { _, next in
        if next != nil { writing = true }
      }
      .onChange(of: chat.draft) { _, text in
        dismissed = nil
        if more && !text.isEmpty { closeMore() }
        if text.isEmpty {
          selection = DraftSelection()
        } else if Range(selection.range, in: text) == nil {
          selection = DraftSelection(range: NSRange(location: text.utf16.count, length: 0))
        }
      }
      .onChange(of: chat.denied) { _, denied in
        if denied {
          previewQuote = nil
          writing = false
          expanded = false
          importText = false
          more = false
          popoverBridge?.presentation = nil
          showCamera = false
          showDocumentScanner = false
          showPhotosPicker = false
          showTemplatesSheet = false
        }
      }
      .onChange(of: phase) { _, next in
        if next != .active {
          chat.flushDraftNow()
          more = false
          popoverBridge?.presentation = nil
        }
      }
      .task(id: stopGuard) {
        guard stopGuard else { return }
        try? await Task.sleep(for: .milliseconds(650))
        if !Task.isCancelled { stopGuard = false }
      }
  }

  var body: some View {
    composerWithLifecycle
      .fullScreenCover(item: $previewQuote) { quote in
        TextSelectionSheet(title: "引用回复", content: quote.text)
      }
      .fullScreenCover(isPresented: $showCamera) {
        CameraPickerView { captured in
          Task { await chat.addImages([captured]) }
        }
        .ignoresSafeArea()
      }
      .fullScreenCover(isPresented: $showDocumentScanner) {
        DocumentScannerView { scannedPages in
          Task { await chat.addImages(scannedPages) }
        }
        .ignoresSafeArea()
      }
      .photosPicker(
        isPresented: $showPhotosPicker,
        selection: $selectedPhotoItems,
        maxSelectionCount: max(1, remainingImageSlots),
        matching: .images
      )
      .onChange(of: selectedPhotoItems) { _, items in
        if !items.isEmpty {
          selectedPhotoItems = []
          Task { await chat.addPhotos(items) }
        }
      }
      .sheet(isPresented: $showTemplatesSheet) {
        PromptTemplatesSheet(store: templateStore) { template in
          showTemplatesSheet = false
          insert(template.prompt, separate: !chat.draft.isEmpty)
        }
      }
      .confirmationDialog(
        "确定停止当前任务吗？",
        isPresented: $showStopConfirm,
        titleVisibility: .visible
      ) {
        Button("停止任务", role: .destructive) {
          let expected = chat.current
          Task { await chat.submit("interrupt", expected: expected) }
        }
        Button("继续运行", role: .cancel) {}
      } message: {
        Text("将中断电脑上正在执行的这一轮回复。")
      }
      .fileImporter(
        isPresented: $importText,
        allowedContentTypes: [
          .plainText, .sourceCode, .json, .commaSeparatedText,
          UTType(filenameExtension: "md") ?? .plainText,
        ]
      ) { result in
        handleFileImportResult(result)
      }
  }

  private func handleFileImportResult(_ result: Result<URL, Error>) {
    guard case .success(let url) = result, !chat.denied, !chat.importing, !chat.busy else {
      return
    }
    chat.importing = true
    Task {
      defer { chat.importing = false }
      let text = await Task.detached { Self.readDraft(url) }.value
      guard !chat.denied, !Task.isCancelled else { return }
      guard let text, text.utf8.count + chat.draft.utf8.count < 64000 else {
        chat.error = "请选择非空的 UTF-8 文本或代码文件，含草稿需小于 64 KB。"
        return
      }
      insert(text, separate: true)
    }
  }

  // MARK: - Unified Floating Composer Card (24pt Rounded Liquid Glass)

  private var unifiedFloatingCard: some View {
    let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    return VStack(alignment: .leading, spacing: 0) {
      // 1. Top 68×68 Unified Media Preview Strip
      if !chat.photos.isEmpty || chat.importing {
        PhotoStrip(chat: chat, compactStyle: true)
      }

      // 2. Borderless Multiline Text Area
      editor
        .padding(.top, (!chat.photos.isEmpty || chat.importing) ? 0 : 2)

      // 3. Integrated Bottom Control Bar (32pt Circular +, Scrollable Chips, Compact 36×36 Send/Stop)
      HStack(alignment: .center, spacing: 8) {
        floatingPlusButton

        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .center, spacing: 6) {
            model
            if let speedRow, !chat.live { TurnSpeedMenu(chat: chat, row: speedRow) }
            skillChips
            modeButton
            if slash { slashShortcutMenu(compact: true) }
            if full && !chat.chat.localDraft { skillsButton }
            if chat.canReadChanges || chat.canSearchFiles { workspaceButton }
          }
          .padding(.horizontal, 2)
          .padding(.vertical, 2)
        }
        .frame(height: 36)

        sendActions(compact: true)
      }
      .padding(.horizontal, 10)
      .padding(.top, 4)
      .padding(.bottom, 9)
    }
    .clipShape(cardShape)
    .background {
      ComposerGlassCardBackground(shape: cardShape)
        .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 4)
    }
    .overlay {
      ComposerGlassCardBorder(shape: cardShape)
    }
    .padding(.horizontal, 12)
    .overlay(alignment: .topLeading) {
      floatingOverlays
    }
  }

  // MARK: - Classic Composer Body

  private var classicComposerBody: some View {
    VStack(spacing: 8) {
      toolbar
      HStack(alignment: .bottom, spacing: 9) {
        editor
          .background(
            Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 22).stroke(
              Color.secondary.opacity(0.14), lineWidth: 0.8))
        sendActions(compact: false)
      }.padding(.horizontal, 16)
    }
    .overlay(alignment: .topLeading) {
      floatingOverlays
    }
  }

  // MARK: - Floating Overlays (Liquid Glass `+` Popover & `@`/`/` Suggestions)

  @ViewBuilder
  private var floatingOverlays: some View {
    ZStack(alignment: .bottomLeading) {
      if more && popoverBridge == nil {
        ChatAttachmentGlassPopover(
          allowsImages: allowsImages,
          remainingImages: remainingImageSlots,
          canSearchFiles: chat.canSearchFiles,
          isExpanded: expanded,
          isDisabled: chat.denied || chat.busy || chat.importing,
          onCamera: openCamera,
          onScanDocument: openDocumentScanner,
          onPhotos: {
            writing = false
            showPhotosPicker = true
          },
          onImportDocument: {
            writing = false
            importText = true
          },
          onMentionFiles: { show("@") },
          onPasteClipboard: handlePasteFromClipboard,
          onExpandEditor: { expand() },
          onDismiss: closeMore
        )
        .padding(.leading, floating ? 14 : 16)
        .padding(.bottom, 8)
      }

      if let token = trigger, token != dismissed {
        ComposerSuggestions(
          chat: chat, full: full, token: token, height: expanded ? 190 : multiline ? 150 : 228,
          choose: { choose($0, for: token) }, close: { dismissed = token }
        )
        .id(token.files ? "@" + token.term : "/")
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(height: 0, alignment: .bottom)
    .animation(.spring(response: 0.24, dampingFraction: 0.88), value: more)
  }

  private func queueEditingBanner(_ item: QueueItem) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "pencil.line")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(.indigo)
      Text("正在编辑队列消息")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(.indigo)
      Spacer()
      Button("取消") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        chat.cancelEditingQueueItem()
      }
      .font(.system(size: 12.5, weight: .medium))
      .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 7)
    .background(Color.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.indigo.opacity(0.24), lineWidth: 0.7)
    )
    .padding(.horizontal, 14)
  }

  nonisolated private static func readDraft(_ url: URL) -> String? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
      let file = try? FileHandle(forReadingFrom: url)
    else { return nil }
    defer { try? file.close() }
    guard let data = try? file.read(upToCount: 64000), data.count < 64000, !data.contains(0),
      let text = String(data: data, encoding: .utf8),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }

  private func expand() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    more = false
    expanded.toggle()
    writing = true
  }

  private var editor: some View {
    let hint =
      chat.editingQueueItem != nil
      ? "编辑队列消息…"
      : chat.live ? "向本轮追加指令…" : "发送给 Agent 的指令…"
    return ComposerText(
      text: $chat.draft,
      selection: $selection,
      focused: $writing,
      expanded: expanded,
      multiline: multiline,
      placeholder: hint,
      onPasteImages: allowsImages
        ? { images in
          Task { await chat.addImages(images) }
        } : nil
    )
    .frame(minHeight: 44)
    .onGeometryChange(for: Bool.self) {
      $0.size.height > 74
    } action: {
      if !expanded { multiline = $0 }
    }
    .overlay(alignment: .topLeading) {
      if chat.draft.isEmpty {
        Text(hint).font(.system(size: 16)).foregroundStyle(.tertiary).padding(.horizontal, 16)
          .padding(.top, 12)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }
    .overlay(alignment: .topTrailing) {
      if multiline && !expanded {
        Button(action: expand) {
          Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
            .frame(width: 24, height: 24)
            .background(Color(uiColor: .tertiarySystemFill).opacity(0.8), in: Circle())
            .contentShape(Circle())
        }.buttonStyle(.plain).padding(7).accessibilityLabel("展开全屏编辑").accessibilityIdentifier(
          "composer.expand")
      }
    }
  }

  private var header: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text("长文本编辑").font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(
          0.85)
        model
        Spacer(minLength: 2)
        Button(action: expand) {
          Label("收起", systemImage: "arrow.down.right.and.arrow.up.left")
            .font(.system(size: 12, weight: .semibold)).foregroundColor(.indigo)
            .padding(.horizontal, 10).frame(height: 28).background(
              Color.indigo.opacity(0.12), in: Capsule())
        }.buttonStyle(.plain).fixedSize().accessibilityLabel("收起全屏编辑").accessibilityIdentifier(
          "composer.collapse")
      }.padding(.horizontal, 16).padding(.vertical, 10)
      Divider().opacity(0.35)
    }
  }

  private var model: some View {
    ModelChip(chat: chat, enabled: full) {
      writing = false
      open(.model)
    }
  }

  private var skillChips: some View {
    ForEach(chat.selectedSkills) { skill in
      ComposerChip(command: ComposerOption(skill)) {
        chat.selectedSkills.removeAll { $0.id == skill.id }
      }.disabled(chat.busy)
    }
  }

  private var floatingPlusButton: some View {
    Button {
      if Date().timeIntervalSince(lastLongPress) < 0.35 { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
        more.toggle()
      }
    } label: {
      ZStack {
        Circle()
          .fill(Color.primary.opacity(more ? 0.14 : 0.08))
          .frame(width: 32, height: 32)
        Image(systemName: "plus")
          .font(.system(size: 15.5, weight: .semibold))
          .foregroundStyle(more ? Color.primary : .indigo)
          .rotationEffect(.degrees(more ? 45 : 0))
      }
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(ComposerPopoverBridge.coordinateSpaceName))
    } action: { rect in
      if rect.width > 0 && rect.height > 0 {
        plusAnchorRect = rect
      }
    }
    .simultaneousGesture(
      LongPressGesture(minimumDuration: 0.45).onEnded { _ in
        guard chat.canSearchFiles else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        lastLongPress = Date()
        more = false
        show("@")
      }
    )
    .accessibilityLabel("更多操作")
    .accessibilityHint(chat.canSearchFiles ? "长按引用项目文件" : "")
  }

  private var plus: some View {
    Button {
      if Date().timeIntervalSince(lastLongPress) < 0.35 { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
        more.toggle()
      }
    } label: {
      Image(systemName: "plus")
        .font(.system(size: expanded ? 14.5 : 13.5, weight: .semibold))
        .foregroundStyle(expanded || more ? Color.primary : .indigo)
        .rotationEffect(.degrees(more ? 45 : 0))
        .frame(width: expanded ? 28 : 34, height: expanded ? 28 : 32)
        .background(
          Color(uiColor: expanded ? .tertiarySystemFill : .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: expanded ? 14 : 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: expanded ? 14 : 10, style: .continuous).stroke(
            Color.secondary.opacity(expanded ? 0 : 0.25)))
    }
    .buttonStyle(.plain)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(ComposerPopoverBridge.coordinateSpaceName))
    } action: { rect in
      if rect.width > 0 && rect.height > 0 {
        plusAnchorRect = rect
      }
    }
    .simultaneousGesture(
      LongPressGesture(minimumDuration: 0.45).onEnded { _ in
        guard chat.canSearchFiles else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        lastLongPress = Date()
        more = false
        show("@")
      }
    )
    .accessibilityLabel("更多操作").accessibilityHint(chat.canSearchFiles ? "长按引用项目文件" : "")
  }

  @ViewBuilder
  private var modeButton: some View {
    if chat.canSwitchMode, ["plan", "default"].contains(chat.settings?.mode ?? "") {
      let plan = chat.effectiveMode == "plan"
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        chat.changeMode()
      } label: {
        Label(plan ? "计划" : "默认", systemImage: plan ? "checklist" : "bolt")
          .font(.system(size: 13, weight: .medium))
          .padding(.horizontal, 11).frame(height: 32)
          .foregroundStyle(plan ? Color.indigo : Color.primary)
          .background(
            plan ? Color.indigo.opacity(0.11) : Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(
              plan ? Color.indigo.opacity(0.32) : Color.secondary.opacity(0.24), lineWidth: 0.9))
      }.buttonStyle(.plain).disabled(chat.live || chat.busy || !chat.streaming)
        .accessibilityIdentifier("chat.mode").accessibilityHint("轻点切换。发送下一条消息时，同步更改电脑上的会话模式。")
    }
  }

  private func slashShortcutMenu(compact: Bool) -> some View {
    Menu {
      Section("快捷命令") {
        Button {
          show("/")
        } label: {
          Label("输入 / 调出技能与命令", systemImage: "slash.circle")
        }
        if chat.canCompact {
          Button {
            writing = false
            open(.compact)
          } label: {
            Label("/compact · 压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left")
          }
        }
        Button {
          if chat.canReadChanges || chat.canSearchFiles {
            writing = false
            open(.changes)
          } else {
            insert("请审查本次改动，检查边界条件与潜在回归。", separate: !chat.draft.isEmpty)
          }
        } label: {
          Label("/review · 代码审查与改动", systemImage: "doc.text.magnifyingglass")
        }
        if chat.canSwitchMode && !chat.live {
          Button {
            open(.plan)
          } label: {
            Label(
              chat.effectiveMode == "plan" ? "/plan · 切换默认模式" : "/plan · 切换计划模式",
              systemImage: "checklist"
            )
          }
        }
        if !chat.chat.localDraft {
          Button {
            writing = false
            open(.tasks)
          } label: {
            Label("/goal · 会话目标与任务", systemImage: "target")
          }
        }
        if full && chat.canFork && !chat.chat.localDraft {
          Button {
            triggerForkCommand()
          } label: {
            Label("/fork · 分叉新会话", systemImage: "arrow.triangle.branch")
          }
        }
      }

      if !templateStore.templates.isEmpty {
        Section("快捷提示模板") {
          ForEach(templateStore.templates.prefix(8)) { template in
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              insert(template.prompt, separate: !chat.draft.isEmpty)
            } label: {
              Label(template.title, systemImage: template.icon)
            }
          }
        }
      }

      Section {
        Button {
          writing = false
          showTemplatesSheet = true
        } label: {
          Label("管理快捷提示模板…", systemImage: "slider.horizontal.3")
        }
      }
    } label: {
      Image(systemName: "slash.circle")
        .font(.system(size: compact ? 14.5 : 15.5, weight: .medium))
        .foregroundStyle(.indigo)
        .frame(width: compact ? 32 : 34, height: 32)
        .background(
          Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color.secondary.opacity(0.24), lineWidth: 0.9))
    }
    .accessibilityLabel("斜杠命令与快捷模板")
    .accessibilityIdentifier("composer.slash")
  }

  private var skillsButton: some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      writing = false
      open(.skills)
    } label: {
      Text("技能")
        .font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
        .padding(.horizontal, 12).frame(height: 32).background(
          Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color.secondary.opacity(0.24), lineWidth: 0.9))
    }.buttonStyle(.plain)
  }

  private var workspaceButton: some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      writing = false
      open(.changes)
    } label: {
      Text(chat.canReadChanges ? "文件改动" : "搜索文件")
        .font(.system(size: 13, weight: .medium)).foregroundColor(.primary)
        .padding(.horizontal, 12).frame(height: 32)
        .background(
          Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(
            Color.secondary.opacity(0.24), lineWidth: 0.9))
    }.buttonStyle(.plain).accessibilityIdentifier("workspace.open")
  }

  @ViewBuilder private var quickTools: some View {
    plus
    if chat.canSearchFiles {
      Button {
        show("@")
      } label: {
        Text("@").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
          .frame(width: 28, height: 28).background(
            Color(uiColor: .tertiarySystemFill).opacity(0.75), in: Circle())
      }.buttonStyle(.plain).accessibilityLabel("引用").accessibilityIdentifier("composer.at")
    }
    if slash {
      Button {
        show("/")
      } label: {
        Text("/").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
          .frame(width: 28, height: 28).background(
            Color(uiColor: .tertiarySystemFill).opacity(0.75), in: Circle())
      }.buttonStyle(.plain).accessibilityLabel("命令").accessibilityIdentifier("composer.slash")

      Button {
        writing = false
        showTemplatesSheet = true
      } label: {
        Image(systemName: "text.badge.star").font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(.indigo)
          .frame(width: 28, height: 28).background(
            Color.indigo.opacity(0.12), in: Circle())
      }.buttonStyle(.plain).accessibilityLabel("快捷提示模板")
    }
    Spacer(minLength: 0)
    if !chat.draft.isEmpty {
      Text("\(chat.draft.count) 字").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(
        .secondary
      ).lineLimit(1).minimumScaleFactor(0.7)
    }
    if writing {
      Button {
        writing = false
      } label: {
        Image(systemName: "keyboard.chevron.compact.down").font(
          .system(size: 12.5, weight: .semibold)
        )
        .foregroundStyle(.secondary).frame(width: 28, height: 28).background(
          Color(uiColor: .tertiarySystemFill).opacity(0.75), in: Circle())
      }.buttonStyle(.plain).accessibilityLabel("收起键盘").accessibilityIdentifier("composer.hide")
    }
  }

  private var toolbar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(alignment: .top, spacing: 8) {
        plus
        model
        if let speedRow, !chat.live { TurnSpeedMenu(chat: chat, row: speedRow) }
        skillChips
        modeButton
        if slash { slashShortcutMenu(compact: false) }
        if full && !chat.chat.localDraft { skillsButton }
        if chat.canReadChanges || chat.canSearchFiles { workspaceButton }
      }.padding(.horizontal, 16).padding(.top, 6)
    }
  }

  @ViewBuilder private var floatingAboveNotices: some View {
    if !allowsImages && !chat.photos.isEmpty {
      Text("当前模型不支持图片，请移除图片或选择支持图片的模型。")
        .font(.footnote).foregroundStyle(.orange).padding(.horizontal, 16)
    }
    if let choice = chat.nextSpeed, !chat.live {
      HStack {
        Label("仅下一轮使用\(choice.tier.title)", systemImage: choice.tier.icon)
        Spacer()
        Button("撤销") { chat.nextSpeed = nil }.disabled(chat.busy)
      }.font(.footnote).foregroundStyle(.indigo).padding(.horizontal, 16)
    }
    if chat.live && !chat.model.isEmpty {
      Text("模型与强度将在下一轮生效").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
    }
    if let error = chat.error {
      Text(error).font(.footnote).foregroundStyle(.orange).padding(.horizontal, 16)
    }
    if let mode = chat.proposedMode, !chat.live {
      HStack {
        Text(mode == "plan" ? "发送后，电脑和手机都将使用计划模式。" : "发送后，电脑和手机都将使用默认模式。")
        Spacer()
        Button("撤销") { chat.proposedMode = nil }.disabled(chat.busy)
      }.font(.footnote).foregroundStyle(Color.indigo).padding(.horizontal, 16)
    }
  }

  @ViewBuilder private var notices: some View {
    if !chat.photos.isEmpty || chat.importing { PhotoStrip(chat: chat) }
    floatingAboveNotices
    if chat.live && (!chat.draft.isEmpty || !chat.photos.isEmpty) && chat.queue != nil
      && chat.editingQueueItem == nil
    {
      HStack(spacing: 14) {
        Label("排队至下一轮", systemImage: "text.badge.plus")
        Label("追加到本轮", systemImage: "arrow.turn.up.right")
      }.font(.caption2).foregroundStyle(.secondary).frame(
        maxWidth: .infinity, alignment: .trailing
      ).padding(.horizontal, 18)
    }
  }

  @ViewBuilder private func sendActions(compact: Bool) -> some View {
    let size: CGFloat = compact ? 36 : 44
    let iconFont: Font = compact ? .system(size: 15, weight: .bold) : .title3.bold()
    let expected = chat.current

    if chat.editingQueueItem != nil {
      let trimmed = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
      let canSave = chat.streaming && !chat.busy && !selection.marked && !trimmed.isEmpty
      Button {
        writing = false
        expanded = false
        Task { await chat.commitEditingQueueItem() }
      } label: {
        Image(systemName: "checkmark")
          .font(iconFont)
          .foregroundStyle(canSave ? Color.white : Color.secondary.opacity(0.45))
          .frame(width: size, height: size)
          .background(
            canSave ? Color.indigo : Color(uiColor: .secondarySystemBackground), in: Circle())
      }
      .disabled(!canSave)
      .accessibilityLabel("保存队列消息")
    } else {
      let hasDraft =
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !chat.photos.isEmpty
      let canQueue =
        chat.live && chat.queue != nil && !chat.importing
        && (chat.photos.isEmpty || allowsImages)
        && hasDraft
      let primaryQueue = canQueue && delivery == .queue

      if canQueue {
        let draft = chat.draft
        Button {
          writing = false
          expanded = false
          stopGuard = true
          Task { await chat.changeQueue("enqueue", expected: expected, text: draft) }
        } label: {
          Image(systemName: "text.badge.plus")
            .font(compact ? .system(size: 15, weight: .semibold) : .title3)
            .foregroundStyle(primaryQueue ? Color.white : .indigo)
            .frame(width: size, height: size)
            .background(
              primaryQueue ? Color.indigo : Color(uiColor: .secondarySystemBackground),
              in: Circle()
            )
            .overlay {
              if !primaryQueue {
                Circle().stroke(Color.secondary.opacity(0.16), lineWidth: 0.8)
              }
            }
        }
        .disabled(!chat.streaming || chat.busy || selection.marked)
        .accessibilityLabel("加入队列")
        .accessibilityHint("由 Codex 在后续轮次处理")
        .accessibilityIdentifier("chat.enqueue")
      }

      if !chat.live || !chat.draft.isEmpty || !chat.photos.isEmpty {
        let kind = chat.live ? "steer" : "start"
        let ready =
          chat.streaming && !chat.busy && !chat.importing && !selection.marked
          && (chat.photos.isEmpty || allowsImages)
          && (!chat.photos.isEmpty
            || !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button {
          writing = false
          expanded = false
          follow = true
          stopGuard = true
          Task { await chat.submit(kind, expected: expected) }
        } label: {
          Image(systemName: chat.live ? "arrow.turn.up.right" : "arrow.up")
            .font(iconFont)
            .foregroundStyle(
              ready ? (primaryQueue ? Color.indigo : .white) : Color.secondary.opacity(0.45)
            )
            .frame(width: size, height: size)
            .background(
              ready && !primaryQueue ? Color.indigo : Color(uiColor: .secondarySystemBackground),
              in: Circle()
            )
            .overlay {
              if !(ready && !primaryQueue) {
                Circle().stroke(Color.secondary.opacity(0.16), lineWidth: 0.8)
              }
            }
        }
        .disabled(!ready)
        .accessibilityLabel(chat.live ? "追加到本轮" : "发送")
        .accessibilityIdentifier(chat.live ? "chat.steer" : "chat.send")
      }

      if chat.live {
        Button {
          if confirmBeforeStop {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showStopConfirm = true
          } else {
            Task { await chat.submit("interrupt", expected: expected) }
          }
        } label: {
          Image(systemName: "stop.fill")
            .font(compact ? .system(size: 13.5, weight: .bold) : .body)
            .foregroundStyle(.red)
            .frame(width: size, height: size)
            .background(Color(uiColor: .secondarySystemBackground), in: Circle())
            .overlay(Circle().stroke(Color.secondary.opacity(0.16), lineWidth: 0.8))
        }
        .accessibilityLabel("停止")
        .accessibilityIdentifier("chat.stop")
        .disabled(!chat.streaming || chat.busy || stopGuard)
      }
    }
  }
}

// MARK: - Local Quick Prompt Templates Management Sheet

private struct PromptTemplatesSheet: View {
  @ObservedObject var store: ModexPromptTemplateStore
  let onInsert: (LocalPromptTemplate) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var editing: LocalPromptTemplate?
  @State private var addingNew = false

  var body: some View {
    NavigationStack {
      List {
        if store.templates.isEmpty {
          ContentUnavailableView(
            "暂无快捷模板",
            systemImage: "text.badge.star",
            description: Text("添加常用提示词，随时通过 / 一键插入。")
          )
        } else {
          Section("轻点即可插入到输入框") {
            ForEach(store.templates) { item in
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onInsert(item)
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  HStack(spacing: 7) {
                    Image(systemName: item.icon)
                      .font(.system(size: 13, weight: .semibold))
                      .foregroundStyle(.indigo)
                    Text(item.title)
                      .font(.system(size: 15, weight: .semibold))
                      .foregroundStyle(.primary)
                  }
                  Text(item.prompt)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                .padding(.vertical, 3)
              }
              .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("删除", role: .destructive) {
                  store.delete(id: item.id)
                }
                Button("编辑") {
                  editing = item
                }
                .tint(.indigo)
              }
              .contextMenu {
                Button("插入到输入框", systemImage: "text.insert") { onInsert(item) }
                Button("编辑模板", systemImage: "pencil") { editing = item }
                Button("删除模板", systemImage: "trash", role: .destructive) {
                  store.delete(id: item.id)
                }
              }
            }
          }
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle("快捷提示模板")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("关闭") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            addingNew = true
          } label: {
            Label("新建", systemImage: "plus")
          }
          .tint(.indigo)
        }
      }
      .sheet(isPresented: $addingNew) {
        PromptTemplateEditorSheet(initial: nil) { title, prompt in
          store.add(title: title, prompt: prompt)
        }
      }
      .sheet(item: $editing) { existing in
        PromptTemplateEditorSheet(initial: existing) { title, prompt in
          var updated = existing
          updated.title = title
          updated.prompt = prompt
          store.update(updated)
        }
      }
    }
    .modexPage()
  }
}

private struct PromptTemplateEditorSheet: View {
  let initial: LocalPromptTemplate?
  let onSave: (String, String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var title: String
  @State private var prompt: String

  init(initial: LocalPromptTemplate?, onSave: @escaping (String, String) -> Void) {
    self.initial = initial
    self.onSave = onSave
    _title = State(initialValue: initial?.title ?? "")
    _prompt = State(initialValue: initial?.prompt ?? "")
  }

  private var valid: Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("模板名称") {
          TextField("例如：重构建议、排查日志", text: $title)
        }
        Section("提示词正文") {
          TextEditor(text: $prompt)
            .frame(minHeight: 140)
        }
      }
      .navigationTitle(initial == nil ? "新建模板" : "编辑模板")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("取消") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("保存") {
            onSave(
              title.trimmingCharacters(in: .whitespacesAndNewlines),
              prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            dismiss()
          }
          .fontWeight(.semibold)
          .disabled(!valid)
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
}
