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

  static var defaults: [LocalPromptTemplate] {
    [
      LocalPromptTemplate(
        title: String(localized: "代码审查"),
        prompt: String(localized: "请审查本次改动，重点检查边界条件、并发安全、性能隐患与潜在回归，按严重程度列出。"),
        icon: "checkmark.shield"
      ),
      LocalPromptTemplate(
        title: String(localized: "解释原理"),
        prompt: String(localized: "请从第一性原理拆解这段实现的核心逻辑、数据流与关键取舍，并举例说明。"),
        icon: "lightbulb"
      ),
      LocalPromptTemplate(
        title: String(localized: "编写单测"),
        prompt: String(localized: "请为相关逻辑补充高覆盖率单元测试，覆盖正常路径、边界输入与异常分支。"),
        icon: "testtube.2"
      ),
      LocalPromptTemplate(
        title: String(localized: "总结改动"),
        prompt: String(localized: "请用简洁条目总结目前为止的关键改动、验证结果与遗留风险。"),
        icon: "list.bullet.clipboard"
      ),
    ]
  }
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
        title: String(localized: "拍照"),
        disabled: !allowsImages || remainingImages <= 0,
        trailingIcon: (allowsImages && scannerAvailable) ? "doc.viewfinder" : nil,
        trailingLabel: String(localized: "扫描文稿"),
        trailingDisabled: !allowsImages || remainingImages <= 0,
        action: onCamera,
        trailingAction: (allowsImages && scannerAvailable) ? onScanDocument : nil
      )

      glassRow(
        icon: "photo.on.rectangle.angled",
        title: remainingImages < PhotoDraft.maxPhotos
          ? String(localized: "相册图片（还可添加 \(remainingImages) 张）") : String(localized: "相册图片"),
        disabled: !allowsImages || remainingImages <= 0,
        action: onPhotos
      )

      glassRow(
        icon: "paperclip",
        title: String(localized: "添加文件"),
        disabled: false,
        action: onImportDocument
      )

      glassRow(
        icon: "at",
        title: String(localized: "引用项目文件"),
        disabled: !canSearchFiles,
        action: onMentionFiles
      )

      glassRow(
        icon: "doc.on.clipboard",
        title: String(localized: "粘贴剪贴板"),
        disabled: false,
        trailingIcon: isExpanded ? nil : "arrow.up.left.and.arrow.down.right",
        trailingLabel: String(localized: "全屏编辑"),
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
  var realtimeVoice: ModexRealtimeVoiceManager? = nil
  let open: (ComposerAction) -> Void
  @State private var dictationManager = ModexAudioDictationManager()
  @State private var inputEditor = ComposerText.Editor()
  @State private var toolbarWidth: CGFloat = 0
  @State private var selection = DraftSelection()
  @State private var writing = false
  @State private var more = false
  @State private var showAttachmentSheet = false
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
  @AppStorage("composer.glassAttachmentPopover") private var useGlassAttachmentPopover = false
  @AppStorage("chat.confirmBeforeStop") private var confirmBeforeStop = false
  @AppStorage("voice.enabled") private var voiceEnabled = false
  @AppStorage("voice.wechatHoldToTalk") private var wechatHoldToTalk = false
  @AppStorage("voice.autoSendOnRelease") private var autoSendOnRelease = false
  @AppStorage("voice.codexRealtimeEnabled") private var codexRealtimeEnabled = false
  @AppStorage("voice.wechatBarActive") private var wechatVoiceBarActive = true
  @State private var stopGuard = false
  @State private var stopGuardToken = 0
  @State private var suppressDraftTextBox = false
  @State private var stayInTextEditor = false
  @State private var previewQuote: QuotedText?
  @State private var dismissed: DraftSelection.Trigger?
  @State private var multiline = false
  @State private var lastLongPress: Date = .distantPast
  @Environment(\.scenePhase) private var phase

  private var isInRealtimeCall: Bool {
    realtimeVoice?.isInCall == true
  }

  private var hasSendableDraft: Bool {
    !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !chat.photos.isEmpty
      || !chat.files.isEmpty
  }

  private var isSendDisabled: Bool {
    !chat.streaming || chat.busy || chat.importing || selection.marked || !hasSendableDraft
      || (!chat.photos.isEmpty && !allowsImages)
      || chat.hasUploadingFiles || chat.hasFailedFiles || chat.permissionDraft == .expired
  }

  private var isWeChatFeatureEnabled: Bool {
    voiceEnabled && wechatHoldToTalk && !expanded
  }

  private var isWeChatVoiceBarVisible: Bool {
    guard isWeChatFeatureEnabled, !isInRealtimeCall, wechatVoiceBarActive else { return false }
    if dictationManager.isDictating && dictationManager.triggerSource == .inputBox {
      return true
    }
    if autoSendOnRelease && dictationManager.isFinalizing {
      return true
    }
    if suppressDraftTextBox {
      return true
    }
    if stayInTextEditor {
      return false
    }
    if !autoSendOnRelease && dictationManager.isFinalizing {
      return false
    }
    return chat.draft.isEmpty
  }

  private var showInlineMicButton: Bool {
    let isHoldingInputBox =
      dictationManager.isDictating && dictationManager.triggerSource == .inputBox
    let isHoldingVoiceBtn =
      dictationManager.isDictating && dictationManager.triggerSource == .voiceButton
    return voiceEnabled
      && !isWeChatFeatureEnabled
      && !isInRealtimeCall
      && !isHoldingInputBox
      && !isHoldingVoiceBtn
      && (writing || hasSendableDraft || dictationManager.triggerSource == .inlineMic)
  }

  private var canStartRealtimeVoice: Bool {
    codexRealtimeEnabled && realtimeVoice != nil && !chat.chat.localDraft
  }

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
          chat.error = String(localized: "每次最多选择 8 个技能。")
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

  private func handlePlusTap() {
    if Date().timeIntervalSince(lastLongPress) < 0.35 { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    if useGlassAttachmentPopover {
      withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
        more.toggle()
      }
    } else {
      writing = false
      UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      more = false
      popoverBridge?.presentation = nil
      showAttachmentSheet = true
    }
  }

  private func armStopGuard() {
    stopGuard = true
    stopGuardToken &+= 1
  }

  private func sendPrimaryDraft(forceImmediate: Bool = false) {
    guard !isSendDisabled else { return }
    if dictationManager.isDictating {
      dictationManager.stop()
    }
    stayInTextEditor = false
    suppressDraftTextBox = false
    writing = false
    expanded = false
    follow = true
    armStopGuard()
    let expected = chat.current
    if !chat.live {
      Task { await chat.submit("start", expected: expected) }
      return
    }
    if forceImmediate || delivery == .immediate || chat.queue == nil {
      Task { await chat.submit("steer", expected: expected) }
    } else {
      let draft = chat.draft
      Task { await chat.changeQueue("enqueue", expected: expected, text: draft) }
    }
  }

  private func startDictation(source: ModexDictationTriggerSource, isHoldToTalk: Bool) {
    guard !chat.denied else { return }
    chat.error = nil
    dictationManager.start(
      device: chat.device,
      initialText: chat.draft,
      triggerSource: source,
      isHoldToTalk: isHoldToTalk,
      readCurrentText: { chat.draft },
      onTranscriptUpdate: { updated in
        chat.draft = updated
      },
      onError: { message in
        chat.error = message
      }
    )
  }

  private func finishHoldToTalkDictation(cancelled: Bool) {
    if cancelled {
      dictationManager.cancel()
      return
    }
    if autoSendOnRelease {
      Task { @MainActor in
        let result = await dictationManager.stopAndFlushResult(timeoutSeconds: 45.0)
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.canAutoSend {
          chat.draft = trimmed
          suppressDraftTextBox = false
          stayInTextEditor = false
          sendPrimaryDraft(forceImmediate: false)
        } else if !trimmed.isEmpty {
          suppressDraftTextBox = false
          stayInTextEditor = true
        }
      }
    } else {
      suppressDraftTextBox = false
      stayInTextEditor = true
      dictationManager.stop()
    }
  }

  private func startRealtimeVoiceCall() {
    guard !chat.denied else { return }
    guard !chat.chat.localDraft else {
      chat.error = String(localized: "请先发送首条消息创建会话，再开启实时语音。")
      return
    }
    guard let rv = realtimeVoice else { return }
    writing = false
    UIApplication.shared.sendAction(
      #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    if dictationManager.isDictating {
      dictationManager.cancel()
    }
    rv.startCall(device: chat.device, threadID: chat.chat.id)
  }

  private func toggleWeChatVoiceBar() {
    guard !isInRealtimeCall else { return }
    if isWeChatVoiceBarVisible {
      suppressDraftTextBox = false
      stayInTextEditor = false
      wechatVoiceBarActive = false
      writing = true
    } else {
      writing = false
      UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      stayInTextEditor = false
      wechatVoiceBarActive = true
      suppressDraftTextBox = !chat.draft.isEmpty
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
      chat.error = String(localized: "剪贴板为空。")
    }
  }

  private func openCamera() {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
      chat.error = String(localized: "当前设备不支持拍照。")
      return
    }
    writing = false
    showCamera = true
  }

  private func openDocumentScanner() {
    guard VNDocumentCameraViewController.isSupported else {
      chat.error = String(localized: "当前设备不支持文稿扫描。")
      return
    }
    writing = false
    showDocumentScanner = true
  }

  private func triggerForkCommand() {
    guard full, chat.canFork, !chat.chat.localDraft else {
      chat.error = String(localized: "当前会话暂不支持分叉。")
      return
    }
    guard let latestCompleted = chat.turns.last(where: { $0.status == "completed" }) else {
      chat.error = String(localized: "完成至少一轮对话后可分叉会话。")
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

      if dictationManager.isDictating || dictationManager.isFinalizing {
        ModexDictationActiveBar(
          dictationManager: dictationManager,
          autoSendOnRelease: autoSendOnRelease,
          horizontalInset: floating && !expanded ? 12 : 16,
          onStop: { dictationManager.stop() }
        )
        .transition(.opacity.combined(with: .move(edge: .bottom)))
      }

      if expanded {
        expandedComposerBody
      } else if floating {
        if let offer = visiblePrediction {
          predictionChip(offer).padding(.horizontal, 14).padding(.top, 6)
        }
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

  private var composerWithAppearanceLifecycle: some View {
    composerMainStack
      .onAppear {
        if chat.chat.localDraft && autofocus { writing = true }
        if voiceEnabled {
          dictationManager.syncTrailingPunctuationPreference(device: chat.device)
        }
      }
      .onDisappear {
        chat.flushDraftNow()
        dictationManager.cancel()
        if more {
          more = false
          popoverBridge?.presentation = nil
        }
      }
      .onChange(of: voiceEnabled) { _, enabled in
        if enabled {
          dictationManager.syncTrailingPunctuationPreference(device: chat.device)
        } else if dictationManager.isDictating {
          dictationManager.cancel()
        }
      }
      .onChange(of: useGlassAttachmentPopover) { _, useGlass in
        if !useGlass && more {
          closeMore()
        }
      }
      .onChange(of: more) { _, _ in syncAttachmentPopover() }
      .onChange(of: plusAnchorRect) { _, _ in if more { syncAttachmentPopover() } }
  }

  private var composerWithDraftLifecycle: some View {
    composerWithAppearanceLifecycle
      .onChange(of: chat.chat.id, initial: true) { _, _ in
        guard chat.chat.localDraft else { return }
        selection = DraftSelection(range: NSRange(location: chat.draft.utf16.count, length: 0))
      }
      .onChange(of: expanded) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: chat.photos.count) { _, _ in if more { syncAttachmentPopover() } }
      .onChange(of: chat.busy) { _, busy in
        if busy {
          stayInTextEditor = false
          suppressDraftTextBox = false
        }
        if more { syncAttachmentPopover() }
      }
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
          if suppressDraftTextBox { suppressDraftTextBox = false }
        } else if Range(selection.range, in: text) == nil {
          selection = DraftSelection(range: NSRange(location: text.utf16.count, length: 0))
        }
      }
  }

  private var composerWithLifecycle: some View {
    composerWithDraftLifecycle
      .onChange(of: chat.denied) { _, denied in
        if denied {
          dictationManager.cancel()
          previewQuote = nil
          writing = false
          expanded = false
          importText = false
          more = false
          showAttachmentSheet = false
          popoverBridge?.presentation = nil
          showCamera = false
          showDocumentScanner = false
          showPhotosPicker = false
          showTemplatesSheet = false
        }
      }
      .onChange(of: phase) { _, next in
        if next != .active {
          if next == .background { chat.permissionDraft.invalidate() }
          chat.flushDraftNow()
          more = false
          popoverBridge?.presentation = nil
        }
      }
      .task(id: stopGuardToken) {
        await clearStopGuardAfterDelay()
      }
  }

  private func clearStopGuardAfterDelay() async {
    guard stopGuard else { return }
    try? await Task.sleep(for: .milliseconds(650))
    if !Task.isCancelled { stopGuard = false }
  }

  var body: some View {
    composerWithLifecycle
      .fullScreenCover(item: $previewQuote) { quote in
        TextSelectionSheet(title: String(localized: "引用回复"), content: quote.text)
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
      .sheet(isPresented: $showAttachmentSheet) {
        AttachmentPickerSheet(
          allowsImages: allowsImages,
          remainingImageSlots: remainingImageSlots,
          canSearchFiles: chat.canSearchFiles,
          onPhotosPicked: { assets in
            Task {
              let images = await PhotoAssetLoader.loadImages(assets)
              if !images.isEmpty {
                await chat.addImages(images)
              }
            }
          },
          onEditedImagesPicked: { images in
            Task { await chat.addImages(images) }
          },
          onImportFile: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
              importText = true
            }
          },
          onMentionOrClipboard: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
              if chat.canSearchFiles {
                show("@")
              } else {
                handlePasteFromClipboard()
              }
            }
          },
          onOpenDocumentScanner: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
              openDocumentScanner()
            }
          },
          onOpenCamera: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
              openCamera()
            }
          }
        )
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
        allowedContentTypes: [.item],
        allowsMultipleSelection: true
      ) { result in
        handleFileImportResult(result)
      }
  }

  private func handleFileImportResult(_ result: Result<[URL], Error>) {
    guard case .success(let urls) = result, !urls.isEmpty, !chat.denied, !chat.busy else {
      return
    }
    let imageURLs = urls.filter { AttachmentRules.isImageName($0.lastPathComponent) }
    var fileURLs = urls.filter { !AttachmentRules.isImageName($0.lastPathComponent) }

    if !imageURLs.isEmpty {
      let imageSlots = allowsImages ? remainingImageSlots : 0
      let asPhotos = Array(imageURLs.prefix(imageSlots))
      let overflowImages = Array(imageURLs.dropFirst(imageSlots))
      fileURLs.append(contentsOf: overflowImages)

      if !asPhotos.isEmpty {
        let scopedPhotos = asPhotos.map { url in
          (url: url, scoped: url.startAccessingSecurityScopedResource())
        }
        Task {
          let loaded: [UIImage] = await Task.detached(priority: .userInitiated) {
            scopedPhotos.compactMap { item -> UIImage? in
              defer { if item.scoped { item.url.stopAccessingSecurityScopedResource() } }
              guard let data = try? Data(contentsOf: item.url) else { return nil }
              return UIImage(data: data)
            }
          }.value
          if !loaded.isEmpty {
            await chat.addImages(loaded)
          }
        }
      }
    }

    if !fileURLs.isEmpty {
      chat.addFiles(from: fileURLs)
    }
  }

  @ViewBuilder
  private func draftFilesStrip(compact: Bool) -> some View {
    if !chat.files.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(chat.files) { file in
            DraftFileChipView(
              file: file,
              onRemove: { chat.removeFile(file.id) },
              onRetry: { chat.retryFile(file.id) }
            )
          }
        }
        .padding(.horizontal, compact ? 12 : 16)
        .padding(.top, compact ? 6 : 2)
        .padding(.bottom, compact ? 4 : 2)
      }
    }
  }

  // MARK: - Unified Floating Composer Card (24pt Rounded Liquid Glass)

  private var unifiedFloatingCard: some View {
    let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    let hasTopAttachments = !chat.photos.isEmpty || !chat.files.isEmpty || chat.importing
    return VStack(alignment: .leading, spacing: 0) {
      // 1. Top Unified Media & File Preview Strips
      if !chat.photos.isEmpty || chat.importing {
        PhotoStrip(chat: chat, compactStyle: true)
      }
      draftFilesStrip(compact: true)

      // 2. Borderless Multiline Text Area (or WeChat Hold-to-Talk Bar)
      ZStack {
        editor
          .padding(.top, hasTopAttachments ? 0 : 2)
          .opacity(isWeChatVoiceBarVisible ? 0 : 1)
          .allowsHitTesting(!isWeChatVoiceBarVisible)
          .accessibilityHidden(isWeChatVoiceBarVisible)
          .frame(maxHeight: isWeChatVoiceBarVisible ? 44 : nil)

        if isWeChatFeatureEnabled {
          WeChatHoldToTalkBar(
            dictationManager: dictationManager,
            autoSendOnRelease: autoSendOnRelease,
            barHeight: 42,
            cornerRadius: 16,
            isVisible: isWeChatVoiceBarVisible,
            onStartDictation: {
              writing = false
              startDictation(source: .inputBox, isHoldToTalk: true)
            },
            onFinishDictation: finishHoldToTalkDictation
          )
          .padding(.horizontal, 10)
          .padding(.top, hasTopAttachments ? 2 : 8)
          .padding(.bottom, 2)
        }
      }

      // 3. Integrated Bottom Control Bar (32pt Circular +, optional WeChat toggle, Scrollable Chips, inline mic + Compact 36×36 Send/Stop)
      HStack(alignment: .center, spacing: 8) {
        floatingPlusButton

        if isWeChatFeatureEnabled {
          WeChatVoiceToggleButton(
            isVoiceBarActive: isWeChatVoiceBarVisible,
            size: 32,
            isDisabled: isInRealtimeCall,
            onToggle: toggleWeChatVoiceBar
          )
        }

        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .center, spacing: 6) {
            model
            if full { PermissionChip(chat: chat) }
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

        if showInlineMicButton {
          InlineMicDictationButton(
            dictationManager: dictationManager,
            onStartDictation: startDictation,
            onFinishHold: finishHoldToTalkDictation
          )
        }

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
      HStack(alignment: .bottom, spacing: isWeChatFeatureEnabled ? 8 : 9) {
        if isWeChatFeatureEnabled {
          WeChatVoiceToggleButton(
            isVoiceBarActive: isWeChatVoiceBarVisible,
            size: 38,
            isDisabled: isInRealtimeCall,
            onToggle: toggleWeChatVoiceBar
          )
          .padding(.bottom, 3)
        }

        ZStack {
          editor
            .overlay(alignment: .bottomTrailing) {
              if showInlineMicButton {
                InlineMicDictationButton(
                  dictationManager: dictationManager,
                  onStartDictation: startDictation,
                  onFinishHold: finishHoldToTalkDictation
                )
                .padding(.bottom, 7)
                .padding(.trailing, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
              }
            }
            .frame(minHeight: 44, maxHeight: isWeChatVoiceBarVisible ? 44 : nil)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .background(
              Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 22).stroke(
                Color.secondary.opacity(0.14), lineWidth: 0.8))
            .opacity(isWeChatVoiceBarVisible ? 0 : 1)
            .allowsHitTesting(!isWeChatVoiceBarVisible)
            .accessibilityHidden(isWeChatVoiceBarVisible)

          if isWeChatFeatureEnabled {
            WeChatHoldToTalkBar(
              dictationManager: dictationManager,
              autoSendOnRelease: autoSendOnRelease,
              barHeight: 44,
              cornerRadius: 22,
              isVisible: isWeChatVoiceBarVisible,
              onStartDictation: {
                writing = false
                startDictation(source: .inputBox, isHoldToTalk: true)
              },
              onFinishDictation: finishHoldToTalkDictation
            )
          }
        }
        .frame(maxWidth: .infinity)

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
      ? String(localized: "编辑队列消息…")
      : chat.live ? String(localized: "向本轮追加指令…") : String(localized: "发送给 Agent 的指令…")
    let reserveTrailing = (!expanded && multiline) || (!expanded && !floating && showInlineMicButton)
    return ComposerText(
      editor: inputEditor,
      text: $chat.draft,
      selection: $selection,
      focused: $writing,
      expanded: expanded,
      multiline: multiline,
      placeholder: hint,
      trailingInset: reserveTrailing ? 40 : nil,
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
    let rotated = useGlassAttachmentPopover && more
    return Button(action: handlePlusTap) {
      ZStack {
        Circle()
          .fill(Color.primary.opacity(rotated ? 0.14 : 0.08))
          .frame(width: 32, height: 32)
        Image(systemName: "plus")
          .font(.system(size: 15.5, weight: .semibold))
          .foregroundStyle(rotated ? Color.primary : .indigo)
          .rotationEffect(.degrees(rotated ? 45 : 0))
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
    let rotated = useGlassAttachmentPopover && more
    return Button(action: handlePlusTap) {
      Image(systemName: "plus")
        .font(.system(size: expanded ? 14.5 : 13.5, weight: .semibold))
        .foregroundStyle(expanded || rotated ? Color.primary : .indigo)
        .rotationEffect(.degrees(rotated ? 45 : 0))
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
            insert(String(localized: "请审查本次改动，检查边界条件与潜在回归。"), separate: !chat.draft.isEmpty)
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
    if expanded && voiceEnabled && !isInRealtimeCall {
      InlineMicDictationButton(
        dictationManager: dictationManager,
        onStartDictation: startDictation,
        onFinishHold: finishHoldToTalkDictation
      )
    }
  }

  private var visiblePrediction: ComposerPrediction? {
    guard let offer = chat.composerPrediction, offer.available,
      offer.key.turnID == chat.current, !chat.live, chat.streaming, !chat.isShowingCached,
      !chat.denied, !chat.busy, chat.error == nil, chat.sendingPreview == nil,
      chat.effectiveMode != "plan", chat.permissionDraft != .expired,
      chat.reviews.isEmpty, chat.awaiting.isEmpty, chat.editingQueueItem == nil,
      chat.queue?.items.isEmpty != false, chat.draft.isEmpty, chat.quotes.isEmpty,
      chat.photos.isEmpty, chat.files.isEmpty, chat.selectedSkills.isEmpty, !chat.importing,
      !selection.marked, !expanded, !more, phase == .active, !isWeChatVoiceBarVisible,
      !isInRealtimeCall, !dictationManager.isDictating, !dictationManager.isFinalizing
    else { return nil }
    return offer
  }

  private func predictionChip(_ offer: ComposerPrediction) -> some View {
    ComposerPredictionChip(
      text: offer.text,
      fill: {
        guard visiblePrediction?.id == offer.id, inputEditor.canInsertPrediction else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        chat.dismissPrediction(offer)
        insert(offer.text)
      },
      dismiss: {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeInOut(duration: 0.15)) { chat.dismissPrediction(offer) }
      })
  }

  private var toolbar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(alignment: .top, spacing: 8) {
        plus
        if let offer = visiblePrediction {
          // Leave room for the + button, spacing and both margins in the scroll view.
          PredictionWidthLimit(limit: max(120, toolbarWidth - 74)) { predictionChip(offer) }
        }
        model
        if full { PermissionChip(chat: chat) }
        if let speedRow, !chat.live { TurnSpeedMenu(chat: chat, row: speedRow) }
        skillChips
        modeButton
        if slash { slashShortcutMenu(compact: false) }
        if full && !chat.chat.localDraft { skillsButton }
        if chat.canReadChanges || chat.canSearchFiles { workspaceButton }
      }.padding(.horizontal, 16).padding(.top, 6)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toolbarWidth = $0 }
  }

  @ViewBuilder private var floatingAboveNotices: some View {
    if !allowsImages && !chat.photos.isEmpty {
      Text("当前模型不支持图片，请移除图片或选择支持图片的模型。")
        .font(.footnote).foregroundStyle(.orange).padding(.horizontal, 16)
    }
    if chat.permissionDraft == .expired {
      HStack {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        Text("权限选择已失效，请重新选择。")
        Spacer()
        Button("沿用当前权限") { chat.permissionDraft = .inherit }
          .buttonStyle(.bordered).controlSize(.small)
          .disabled(chat.busy || !chat.streaming).accessibilityIdentifier("permission.inherit")
      }.font(.footnote).padding(.horizontal, 16)
    } else if let change = chat.permissionDraft.change, !chat.live {
      HStack {
        Label("发送后本会话将使用\(change.mode.title)", systemImage: change.mode.icon)
        Spacer()
        Button("撤销") { chat.permissionDraft = .inherit }.disabled(chat.busy)
          .accessibilityIdentifier("permission.undo")
      }.font(.footnote).foregroundStyle(change.mode == .full ? Color.orange : Color.indigo)
        .padding(.horizontal, 16)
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
    if let notice = chat.attachmentNotice {
      HStack(spacing: 6) {
        Text(notice).font(.footnote).foregroundStyle(.orange)
        Spacer(minLength: 4)
        Button {
          chat.attachmentNotice = nil
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 16)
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
    draftFilesStrip(compact: false)
    floatingAboveNotices
  }

  @ViewBuilder private func sendActions(compact: Bool) -> some View {
    let diameter: CGFloat = compact ? 36 : 44
    let arrowSize: CGFloat = compact ? 15.5 : 18
    let stopSize: CGFloat = compact ? 13 : 15
    let expected = chat.current

    let isDictatingFromVoiceButton =
      dictationManager.isDictating && dictationManager.triggerSource == .voiceButton
    let showVoiceSlot =
      isDictatingFromVoiceButton
      || (!isInRealtimeCall && !hasSendableDraft && !chat.busy && !chat.live && voiceEnabled)

    if chat.editingQueueItem != nil {
      let trimmed = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
      let canSave = chat.streaming && !chat.busy && !selection.marked && !trimmed.isEmpty
      Button {
        writing = false
        expanded = false
        Task { await chat.commitEditingQueueItem() }
      } label: {
        Image(systemName: "checkmark")
          .font(compact ? .system(size: 15, weight: .bold) : .title3.bold())
          .foregroundStyle(canSave ? Color.white : Color.secondary.opacity(0.45))
          .frame(width: diameter, height: diameter)
          .background(
            canSave ? Color.indigo : Color(uiColor: .secondarySystemBackground), in: Circle())
      }
      .disabled(!canSave)
      .accessibilityLabel("保存队列消息")
    } else if showVoiceSlot {
      if canStartRealtimeVoice {
        ModexVoiceModeButton(
          diameter: diameter,
          isDictating: isDictatingFromVoiceButton,
          onStartVoiceCall: startRealtimeVoiceCall,
          onStartDictation: { startDictation(source: .voiceButton, isHoldToTalk: true) },
          onStopDictation: {
            if dictationManager.isDictating {
              finishHoldToTalkDictation(cancelled: dictationManager.isCancellingHold)
            }
          }
        )
        .transition(.scale.combined(with: .opacity))
      } else {
        ModexVoiceMicSlotButton(
          diameter: diameter,
          dictationManager: dictationManager,
          onStartDictation: { isHold in
            startDictation(source: .voiceButton, isHoldToTalk: isHold)
          },
          onFinishHold: finishHoldToTalkDictation
        )
        .transition(.scale.combined(with: .opacity))
      }
    } else if isInRealtimeCall && !hasSendableDraft {
      Button {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        realtimeVoice?.endCall()
      } label: {
        ZStack {
          Circle()
            .fill(Color.red)
            .frame(width: diameter, height: diameter)
            .shadow(color: Color.red.opacity(0.28), radius: 4, x: 0, y: 2)
          Image(systemName: "phone.down.fill")
            .font(.system(size: compact ? 14 : 16, weight: .bold))
            .foregroundColor(.white)
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("挂断实时语音通话")
      .transition(.scale.combined(with: .opacity))
    } else if hasSendableDraft {
      let willQueueOnTap = chat.live && delivery == .queue && chat.queue != nil
      SendHoldActionButton(
        diameter: diameter,
        arrowSize: arrowSize,
        isDisabled: isSendDisabled,
        canImmediateHold: !isSendDisabled,
        willQueueOnTap: willQueueOnTap,
        isLive: chat.live,
        onTapSend: { sendPrimaryDraft(forceImmediate: false) },
        onImmediateSend: {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          sendPrimaryDraft(forceImmediate: true)
        }
      )
      .accessibilityIdentifier(chat.live ? (willQueueOnTap ? "chat.enqueue" : "chat.steer") : "chat.send")
      .transition(.scale.combined(with: .opacity))
    } else if chat.live && (chat.busy || stopGuard) {
      // 0.65s anti-accidental-stop guard immediately after sending
      Button(action: {}) {
        ZStack {
          Circle()
            .fill(Color(uiColor: compact ? .tertiarySystemFill : .secondarySystemBackground))
            .frame(width: diameter, height: diameter)
            .overlay(Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 0.8))

          if chat.busy {
            ProgressView()
              .controlSize(.small)
              .tint(.indigo)
          } else {
            Image(systemName: "stop.fill")
              .font(.system(size: stopSize, weight: .bold))
              .foregroundColor(.secondary.opacity(0.38))
          }
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("消息发送中")
      .transition(.scale.combined(with: .opacity))
    } else if chat.live {
      Button {
        if confirmBeforeStop {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          showStopConfirm = true
        } else {
          Task { await chat.submit("interrupt", expected: expected) }
        }
      } label: {
        ZStack {
          Circle()
            .fill(Color(uiColor: compact ? .tertiarySystemFill : .secondarySystemBackground))
            .frame(width: diameter, height: diameter)
            .overlay(Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 0.8))
          Image(systemName: "stop.fill")
            .font(.system(size: stopSize, weight: .bold))
            .foregroundColor(.red)
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("停止")
      .accessibilityIdentifier("chat.stop")
      .disabled(!chat.streaming || chat.busy)
      .transition(.scale.combined(with: .opacity))
    } else {
      Button(action: {}) {
        ZStack {
          Circle()
            .fill(Color(uiColor: .tertiarySystemFill))
            .frame(width: diameter, height: diameter)
            .overlay(Circle().stroke(Color.secondary.opacity(0.22), lineWidth: 0.8))
          Image(systemName: "arrow.up")
            .font(.system(size: arrowSize, weight: .semibold))
            .foregroundColor(Color(uiColor: .tertiaryLabel))
        }
      }
      .disabled(true)
      .buttonStyle(.plain)
      .accessibilityLabel("发送")
      .accessibilityIdentifier("chat.send")
      .transition(.scale.combined(with: .opacity))
    }
  }
}

// MARK: - Desktop composer prediction

// Adapted from Multigravity's SuggestedReplyChipView and ConstrainedMaxWidthLayout.
// Desktop Tab accepts editable text. Neither tap nor long press should send a turn.
private struct ComposerPredictionChip: View {
  let text: String
  let fill, dismiss: () -> Void

  var body: some View {
    Button(action: fill) {
      HStack(alignment: .top, spacing: 5) {
        Image(systemName: "sparkles")
          .font(.system(size: 11.5, weight: .semibold))
          .padding(.top, 2.5)
          .accessibilityHidden(true)
        Text(verbatim: text)
          .font(.footnote.weight(.medium))
          .lineSpacing(2)
          .lineLimit(3)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
      }
      .foregroundStyle(.indigo)
      .padding(.leading, 11).padding(.trailing, 15).padding(.vertical, 7)
      .frame(minHeight: 32, alignment: .leading)
      .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.indigo.opacity(0.35)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: text))
    .accessibilityHint("轻点即可插入到输入框")
    .accessibilityIdentifier("chat.composerPrediction")
    .overlay(alignment: .topTrailing) {
      Button(action: dismiss) {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 15))
          .foregroundStyle(.white, Color.indigo.opacity(0.85))
          .background(Color(uiColor: .systemBackground), in: Circle())
          .frame(width: 30, height: 30)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .offset(x: 11, y: -11)
      .accessibilityLabel("关闭建议")
      .accessibilityIdentifier("chat.dismissComposerPrediction")
    }
    .padding(.trailing, 4)
  }
}

private struct PredictionWidthLimit: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let chip = subviews.first else { return .zero }
    let ideal = chip.sizeThatFits(.unspecified)
    return ideal.width <= limit ? ideal : chip.sizeThatFits(.init(width: limit, height: nil))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
  }
}

// MARK: - Single-Slot Hold-to-Send Button (MGY Parity: 0.38s Amber Immediate Charge Ring)

private struct SendHoldActionButton: View {
  @Environment(\.colorScheme) private var colorScheme
  let diameter: CGFloat
  let arrowSize: CGFloat
  let isDisabled: Bool
  let canImmediateHold: Bool
  let willQueueOnTap: Bool
  let isLive: Bool
  let onTapSend: () -> Void
  let onImmediateSend: () -> Void

  @State private var isPressing = false
  @State private var isCharging = false
  @State private var chargeProgress: CGFloat = 0
  @State private var didFireImmediate = false
  @State private var didDragOut = false
  @State private var chargeTask: Task<Void, Never>? = nil

  private var amberFill: Color {
    colorScheme == .dark
      ? Color(red: 0.96, green: 0.62, blue: 0.08)
      : Color(red: 0.88, green: 0.50, blue: 0.02)
  }

  private var activeFillColor: Color {
    if isDisabled {
      return Color(uiColor: .tertiarySystemFill)
    }
    if isCharging {
      return amberFill
    }
    return Color.indigo
  }

  private var activeIconName: String {
    if isCharging {
      return "bolt.fill"
    }
    return "arrow.up"
  }

  private var accessibilityTitle: String {
    if isLive {
      return willQueueOnTap
        ? String(localized: "加入队列，长按立即追加到本轮")
        : String(localized: "追加到本轮，长按立即发送")
    }
    return String(localized: "发送，长按立即发送")
  }

  private func cancelHoldState() {
    chargeTask?.cancel()
    chargeTask = nil
    isPressing = false
    withAnimation(.easeOut(duration: 0.12)) {
      isCharging = false
      chargeProgress = 0
    }
  }

  var body: some View {
    ZStack {
      if isCharging {
        Circle()
          .trim(from: 0, to: chargeProgress)
          .stroke(
            amberFill,
            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
          .frame(width: diameter + 6, height: diameter + 6)
          .allowsHitTesting(false)
      }

      ZStack {
        Circle()
          .fill(activeFillColor)
          .frame(width: diameter, height: diameter)
          .overlay(
            Circle()
              .stroke(Color.secondary.opacity(isDisabled ? 0.22 : 0), lineWidth: 0.8)
          )

        Image(systemName: activeIconName)
          .font(.system(size: isCharging ? max(13, arrowSize - 1) : arrowSize, weight: .semibold))
          .foregroundColor(isDisabled ? Color(uiColor: .tertiaryLabel) : .white)
      }
      .scaleEffect(isCharging ? 0.92 : (isPressing ? 0.96 : 1.0))
      .animation(.easeOut(duration: 0.12), value: isPressing)
      .animation(.easeOut(duration: 0.14), value: isCharging)
    }
    .frame(width: diameter, height: diameter)
    .contentShape(Circle())
    .background {
      // Preserve iPad / hardware keyboard shortcuts without visible chrome
      Group {
        Button {
          guard !isDisabled else { return }
          onTapSend()
        } label: {
          EmptyView()
        }
        .keyboardShortcut(.return, modifiers: .command)

        Button {
          guard !isDisabled else { return }
          onImmediateSend()
        } label: {
          EmptyView()
        }
        .keyboardShortcut(.return, modifiers: .control)
      }
      .frame(width: 0, height: 0)
      .opacity(0)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
    .highPriorityGesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in
          guard !isDisabled else { return }
          let hitBox = CGRect(x: -18, y: -18, width: diameter + 36, height: diameter + 36)
          if !isPressing && !didFireImmediate && !didDragOut {
            isPressing = true
            didFireImmediate = false
            didDragOut = false
            guard canImmediateHold else { return }
            chargeTask?.cancel()
            chargeTask = Task { @MainActor in
              try? await Task.sleep(nanoseconds: 110_000_000)
              guard !Task.isCancelled, isPressing, !didDragOut, !isDisabled, canImmediateHold else {
                return
              }
              withAnimation(.easeOut(duration: 0.12)) {
                isCharging = true
              }
              withAnimation(.linear(duration: 0.27)) {
                chargeProgress = 1.0
              }
              try? await Task.sleep(nanoseconds: 270_000_000)
              guard !Task.isCancelled, isPressing, !didDragOut, !isDisabled, canImmediateHold else {
                return
              }
              didFireImmediate = true
              isPressing = false
              isCharging = false
              chargeProgress = 0
              chargeTask = nil
              onImmediateSend()
            }
          } else if isPressing && !didFireImmediate && !hitBox.contains(value.location) {
            didDragOut = true
            cancelHoldState()
          }
        }
        .onEnded { value in
          let hitBox = CGRect(x: -18, y: -18, width: diameter + 36, height: diameter + 36)
          let shouldTap =
            !isDisabled && !didFireImmediate && !didDragOut && hitBox.contains(value.location)
          cancelHoldState()
          didFireImmediate = false
          didDragOut = false
          if shouldTap {
            onTapSend()
          }
        }
    )
    .onChange(of: canImmediateHold) { _, allowed in
      if !allowed { cancelHoldState() }
    }
    .onDisappear {
      cancelHoldState()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(accessibilityTitle)
    .accessibilityAction {
      guard !isDisabled else { return }
      onTapSend()
    }
    .accessibilityAction(named: isLive ? "立即追加到本轮" : "立即发送") {
      guard !isDisabled else { return }
      onImmediateSend()
    }
  }
}

// MARK: - Composer Voice Controls (BYOK STT + WeChat Hold-to-Talk + Experimental Realtime Voice)

private struct ModexVoiceShape: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let w = rect.width
    let h = rect.height
    let ox = rect.minX
    let oy = rect.minY

    let bar1 = CGRect(
      x: ox + w * 0.21021, y: oy + h * 0.35083, width: w * 0.08542, height: h * 0.36458)
    let r1 = w * 0.04271
    path.addRoundedRect(in: bar1, cornerSize: CGSize(width: r1, height: r1))

    let bar2 = CGRect(
      x: ox + w * 0.41021, y: oy + h * 0.25969, width: w * 0.08542, height: h * 0.54688)
    path.addRoundedRect(in: bar2, cornerSize: CGSize(width: r1, height: r1))

    let bar3 = CGRect(
      x: ox + w * 0.61021, y: oy + h * 0.41594, width: w * 0.08542, height: h * 0.23438)
    path.addRoundedRect(in: bar3, cornerSize: CGSize(width: r1, height: r1))

    path.move(to: CGPoint(x: ox + w * 0.78958, y: oy + h * 0.37400))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.78158, y: oy + h * 0.36800),
      control: CGPoint(x: ox + w * 0.78358, y: oy + h * 0.37400))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.72416, y: oy + h * 0.26750),
      control: CGPoint(x: ox + w * 0.76635, y: oy + h * 0.30969))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.62366, y: oy + h * 0.21008),
      control: CGPoint(x: ox + w * 0.68197, y: oy + h * 0.22531))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.61766, y: oy + h * 0.20208),
      control: CGPoint(x: ox + w * 0.61766, y: oy + h * 0.20808))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.62366, y: oy + h * 0.19408),
      control: CGPoint(x: ox + w * 0.61766, y: oy + h * 0.19508))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.72416, y: oy + h * 0.13666),
      control: CGPoint(x: ox + w * 0.68197, y: oy + h * 0.17885))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.78158, y: oy + h * 0.03616),
      control: CGPoint(x: ox + w * 0.76635, y: oy + h * 0.09447))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.78958, y: oy + h * 0.03016),
      control: CGPoint(x: ox + w * 0.78358, y: oy + h * 0.03016))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.79758, y: oy + h * 0.03616),
      control: CGPoint(x: ox + w * 0.79658, y: oy + h * 0.03016))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.85538, y: oy + h * 0.13669),
      control: CGPoint(x: ox + w * 0.81343, y: oy + h * 0.09447))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.95550, y: oy + h * 0.19409),
      control: CGPoint(x: ox + w * 0.89733, y: oy + h * 0.17891))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.96150, y: oy + h * 0.20209),
      control: CGPoint(x: ox + w * 0.96150, y: oy + h * 0.19509))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.95550, y: oy + h * 0.21009),
      control: CGPoint(x: ox + w * 0.96150, y: oy + h * 0.20809))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.85500, y: oy + h * 0.26751),
      control: CGPoint(x: ox + w * 0.89719, y: oy + h * 0.22532))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.79758, y: oy + h * 0.36801),
      control: CGPoint(x: ox + w * 0.81281, y: oy + h * 0.30970))
    path.addQuadCurve(
      to: CGPoint(x: ox + w * 0.78958, y: oy + h * 0.37401),
      control: CGPoint(x: ox + w * 0.79658, y: oy + h * 0.37401))
    path.closeSubpath()
    return path
  }
}

/// Right empty-idle slot when `voice.codexRealtimeEnabled == true`:
/// tap <350ms starts Codex Realtime Voice call, hold >=350ms runs BYOK STT dictation.
private struct ModexVoiceModeButton: View {
  var diameter: CGFloat = 44
  let isDictating: Bool
  let onStartVoiceCall: () -> Void
  let onStartDictation: () -> Void
  let onStopDictation: () -> Void

  @Environment(\.colorScheme) private var colorScheme
  @State private var isPressing = false
  @State private var hasTriggeredDictation = false
  @State private var didStopDictationInCurrentPress = false
  @State private var holdTask: Task<Void, Never>? = nil
  @GestureState private var isGestureActive = false

  private var buttonFillColor: Color {
    if isDictating { return Color.indigo }
    if isPressing { return Color.indigo.opacity(colorScheme == .dark ? 0.32 : 0.22) }
    return Color.indigo.opacity(colorScheme == .dark ? 0.20 : 0.12)
  }

  private var buttonBorderColor: Color {
    if isDictating { return Color.white.opacity(0.35) }
    if isPressing { return Color.indigo.opacity(colorScheme == .dark ? 0.45 : 0.30) }
    return Color.indigo.opacity(colorScheme == .dark ? 0.30 : 0.18)
  }

  private var iconForegroundColor: Color {
    if isDictating { return .white }
    if colorScheme == .dark {
      return isPressing
        ? .white : Color(red: 165 / 255.0, green: 166 / 255.0, blue: 246 / 255.0)
    }
    return Color.indigo
  }

  var body: some View {
    ZStack {
      Circle()
        .fill(buttonFillColor)
        .frame(width: diameter, height: diameter)
        .overlay(Circle().stroke(buttonBorderColor, lineWidth: isDictating ? 1.5 : 0.8))
        .shadow(
          color: isDictating ? Color.indigo.opacity(0.4) : .clear, radius: isDictating ? 6 : 0,
          x: 0, y: isDictating ? 2 : 0
        )
        .scaleEffect(isDictating ? 1.08 : (isPressing ? 0.94 : 1.0))
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isDictating)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: isPressing)

      ModexVoiceShape()
        .fill(iconForegroundColor)
        .frame(width: round(diameter * 0.5), height: round(diameter * 0.5))
        .scaleEffect(isDictating ? 1.1 : 1.0)
    }
    .contentShape(Circle())
    .simultaneousGesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .updating($isGestureActive) { _, state, _ in state = true }
        .onChanged { _ in
          if !isPressing {
            isPressing = true
            hasTriggeredDictation = false
            didStopDictationInCurrentPress = false
            holdTask?.cancel()
            holdTask = Task { @MainActor in
              try? await Task.sleep(nanoseconds: 350_000_000)
              if !Task.isCancelled && isPressing {
                hasTriggeredDictation = true
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                onStartDictation()
              }
            }
          }
        }
        .onEnded { _ in
          holdTask?.cancel()
          holdTask = nil
          let wasDictating = isDictating || hasTriggeredDictation
          let alreadyStopped = didStopDictationInCurrentPress
          isPressing = false
          hasTriggeredDictation = false
          didStopDictationInCurrentPress = false
          if wasDictating {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onStopDictation()
          } else if !alreadyStopped {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onStartVoiceCall()
          }
        }
    )
    .onChange(of: isGestureActive) { wasActive, nowActive in
      if wasActive && !nowActive {
        holdTask?.cancel()
        holdTask = nil
        if isPressing {
          let wasDictating = isDictating || hasTriggeredDictation
          isPressing = false
          hasTriggeredDictation = false
          if wasDictating {
            didStopDictationInCurrentPress = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onStopDictation()
          }
        }
      }
    }
    .onDisappear {
      holdTask?.cancel()
      holdTask = nil
      if isPressing && (isDictating || hasTriggeredDictation) {
        onStopDictation()
      }
      isPressing = false
      hasTriggeredDictation = false
      didStopDictationInCurrentPress = false
    }
    .accessibilityLabel(isDictating ? "正在听写，松开结束" : "实时语音对话，按住语音听写")
    .accessibilityHint("短按开始 Codex 实时语音对话，按住说话进行语音转文字")
    .accessibilityAction(named: "实时语音对话") { onStartVoiceCall() }
    .accessibilityAction(named: isDictating ? "停止语音听写" : "开始语音听写") {
      if isDictating { onStopDictation() } else { onStartDictation() }
    }
  }
}

/// Right empty-idle slot when `voice.enabled == true` and `voice.codexRealtimeEnabled == false`:
/// tap toggles BYOK STT dictation, hold >=280ms does hold-to-talk with slide-up `-44pt` cancel.
private struct ModexVoiceMicSlotButton: View {
  let diameter: CGFloat
  let dictationManager: ModexAudioDictationManager
  let onStartDictation: (Bool) -> Void
  let onFinishHold: (Bool) -> Void

  @Environment(\.colorScheme) private var colorScheme
  @State private var isPressing = false
  @State private var hasTriggeredHold = false
  @State private var holdTask: Task<Void, Never>? = nil
  @GestureState private var isGestureActive = false

  private let cancelDragThreshold: CGFloat = -44

  private var isActiveHere: Bool {
    dictationManager.isDictating && dictationManager.triggerSource == .voiceButton
  }

  private var fillColor: Color {
    if isActiveHere && dictationManager.isCancellingHold { return .red }
    if isActiveHere { return .indigo }
    if isPressing { return Color.indigo.opacity(colorScheme == .dark ? 0.30 : 0.20) }
    return Color.indigo.opacity(colorScheme == .dark ? 0.20 : 0.12)
  }

  private var iconColor: Color {
    if isActiveHere { return .white }
    if colorScheme == .dark {
      return isPressing
        ? .white : Color(red: 165 / 255.0, green: 166 / 255.0, blue: 246 / 255.0)
    }
    return .indigo
  }

  var body: some View {
    let cancelling = isActiveHere && dictationManager.isCancellingHold
    ZStack {
      Circle()
        .fill(fillColor)
        .frame(width: diameter, height: diameter)
        .overlay(
          Circle().stroke(
            isActiveHere ? Color.white.opacity(0.32) : Color.indigo.opacity(0.24),
            lineWidth: isActiveHere ? 1.4 : 0.8))
        .scaleEffect(isActiveHere ? 1.06 : (isPressing ? 0.94 : 1.0))
        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isActiveHere)
        .animation(.spring(response: 0.18, dampingFraction: 0.75), value: isPressing)

      Image(systemName: cancelling ? "xmark" : (isActiveHere ? "mic.fill" : "mic"))
        .font(.system(size: diameter >= 42 ? 17 : 15, weight: .semibold))
        .foregroundStyle(iconColor)
    }
    .frame(width: diameter, height: diameter)
    .contentShape(Circle())
    .simultaneousGesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .updating($isGestureActive) { _, state, _ in state = true }
        .onChanged { value in
          if !isPressing {
            isPressing = true
            hasTriggeredHold = false
            holdTask?.cancel()
            if !dictationManager.isDictating {
              holdTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 280_000_000)
                if !Task.isCancelled && isPressing {
                  hasTriggeredHold = true
                  UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                  onStartDictation(true)
                }
              }
            }
          } else if hasTriggeredHold {
            let shouldCancel = value.translation.height < cancelDragThreshold
            if dictationManager.isCancellingHold != shouldCancel {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              dictationManager.isCancellingHold = shouldCancel
            }
          }
        }
        .onEnded { _ in
          holdTask?.cancel()
          holdTask = nil
          let wasHold = hasTriggeredHold
          let shouldCancel = dictationManager.isCancellingHold
          isPressing = false
          hasTriggeredHold = false
          if wasHold {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onFinishHold(shouldCancel)
          } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if dictationManager.isDictating {
              dictationManager.stop()
            } else {
              onStartDictation(false)
            }
          }
        }
    )
    .onChange(of: isGestureActive) { wasActive, nowActive in
      if wasActive && !nowActive {
        holdTask?.cancel()
        holdTask = nil
        if isPressing {
          let wasHold = hasTriggeredHold
          let shouldCancel = dictationManager.isCancellingHold
          isPressing = false
          hasTriggeredHold = false
          if wasHold && dictationManager.isDictating {
            onFinishHold(shouldCancel)
          }
        }
      }
    }
    .onDisappear {
      holdTask?.cancel()
      holdTask = nil
      if isPressing && hasTriggeredHold && dictationManager.isDictating {
        dictationManager.stop()
      }
      isPressing = false
      hasTriggeredHold = false
    }
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(isActiveHere ? "正在语音输入" : "语音输入")
    .accessibilityHint("轻点开始或停止语音转文字，按住说话松手结束")
    .accessibilityAction {
      if dictationManager.isDictating {
        dictationManager.stop()
      } else {
        onStartDictation(false)
      }
    }
  }
}

private struct InlineMicDictationButton: View {
  let dictationManager: ModexAudioDictationManager
  let onStartDictation: (ModexDictationTriggerSource, Bool) -> Void
  let onFinishHold: (Bool) -> Void

  @State private var isPressing = false
  @State private var hasTriggeredHold = false
  @State private var holdTask: Task<Void, Never>? = nil
  @GestureState private var isGestureActive = false

  private let cancelDragThreshold: CGFloat = -44

  private var isActiveHere: Bool {
    dictationManager.isDictating && dictationManager.triggerSource == .inlineMic
  }

  var body: some View {
    let cancelling = isActiveHere && dictationManager.isCancellingHold
    ZStack {
      Circle()
        .fill(
          cancelling
            ? Color.red
            : (isActiveHere
              ? Color.indigo : (isPressing ? Color.primary.opacity(0.08) : Color.clear))
        )
        .frame(width: 30, height: 30)
        .scaleEffect(isActiveHere ? 1.08 : (isPressing ? 0.92 : 1.0))
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isActiveHere)
        .animation(.spring(response: 0.18, dampingFraction: 0.75), value: isPressing)

      Image(systemName: cancelling ? "xmark" : (isActiveHere ? "mic.fill" : "mic"))
        .font(.system(size: isActiveHere ? 14 : 16, weight: .medium))
        .foregroundStyle(isActiveHere ? Color.white : Color.secondary)
    }
    .frame(width: 30, height: 30)
    .contentShape(Circle())
    .simultaneousGesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .updating($isGestureActive) { _, state, _ in state = true }
        .onChanged { value in
          if !isPressing {
            isPressing = true
            hasTriggeredHold = false
            holdTask?.cancel()
            if !dictationManager.isDictating {
              holdTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 280_000_000)
                if !Task.isCancelled && isPressing {
                  hasTriggeredHold = true
                  UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                  onStartDictation(.inlineMic, true)
                }
              }
            }
          } else if hasTriggeredHold {
            let shouldCancel = value.translation.height < cancelDragThreshold
            if dictationManager.isCancellingHold != shouldCancel {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              dictationManager.isCancellingHold = shouldCancel
            }
          }
        }
        .onEnded { _ in
          holdTask?.cancel()
          holdTask = nil
          let wasHold = hasTriggeredHold
          let shouldCancel = dictationManager.isCancellingHold
          isPressing = false
          hasTriggeredHold = false

          if wasHold {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onFinishHold(shouldCancel)
          } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if dictationManager.isDictating {
              dictationManager.stop()
            } else {
              onStartDictation(.inlineMic, false)
            }
          }
        }
    )
    .onChange(of: isGestureActive) { wasActive, nowActive in
      if wasActive && !nowActive {
        holdTask?.cancel()
        holdTask = nil
        if isPressing {
          let wasHold = hasTriggeredHold
          let shouldCancel = dictationManager.isCancellingHold
          isPressing = false
          hasTriggeredHold = false
          if wasHold && dictationManager.isDictating {
            onFinishHold(shouldCancel)
          }
        }
      }
    }
    .onDisappear {
      holdTask?.cancel()
      holdTask = nil
      if isPressing && hasTriggeredHold && dictationManager.isDictating {
        dictationManager.stop()
      }
      isPressing = false
      hasTriggeredHold = false
    }
    .accessibilityLabel("语音输入")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction {
      if dictationManager.isDictating {
        dictationManager.stop()
      } else {
        onStartDictation(.inlineMic, false)
      }
    }
  }
}

private struct WeChatVoiceToggleButton: View {
  let isVoiceBarActive: Bool
  var size: CGFloat = 34
  var isDisabled: Bool = false
  let onToggle: () -> Void

  var body: some View {
    WeChatVoiceToggleButtonRepresentable(
      isVoiceBarActive: isVoiceBarActive,
      size: size,
      isDisabled: isDisabled,
      onToggle: onToggle
    )
    .frame(width: size, height: size)
  }
}

private struct WeChatVoiceToggleButtonRepresentable: UIViewRepresentable {
  let isVoiceBarActive: Bool
  let size: CGFloat
  let isDisabled: Bool
  let onToggle: () -> Void

  func makeUIView(context: Context) -> WeChatVoiceToggleControlView {
    let view = WeChatVoiceToggleControlView()
    view.configure(
      isVoiceBarActive: isVoiceBarActive, size: size, isDisabled: isDisabled, onToggle: onToggle)
    return view
  }

  func updateUIView(_ uiView: WeChatVoiceToggleControlView, context: Context) {
    uiView.configure(
      isVoiceBarActive: isVoiceBarActive, size: size, isDisabled: isDisabled, onToggle: onToggle)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, uiView: WeChatVoiceToggleControlView, context: Context
  ) -> CGSize? {
    CGSize(width: size, height: size)
  }
}

private final class WeChatVoiceToggleControlView: UIControl {
  private let iconView = UIImageView()
  private let haptic = UIImpactFeedbackGenerator(style: .light)

  private var isVoiceBarActive = false
  private var controlSize: CGFloat = 34
  private var isToggleDisabled = false
  private var onToggle: (() -> Void)?
  private var cachedSymbolPointSize: CGFloat = 0
  private var cachedMicImage: UIImage?
  private var cachedKeyboardImage: UIImage?

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      applyHighlightState()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupView()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupView() {
    isMultipleTouchEnabled = false
    isExclusiveTouch = true
    isAccessibilityElement = true
    clipsToBounds = true
    layer.cornerCurve = .circular

    iconView.contentMode = .center
    iconView.isUserInteractionEnabled = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(iconView)

    NSLayoutConstraint.activate([
      iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
      iconView.trailingAnchor.constraint(equalTo: trailingAnchor),
      iconView.topAnchor.constraint(equalTo: topAnchor),
      iconView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    addTarget(self, action: #selector(handleTouchUpInside), for: .touchUpInside)

    registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (self: WeChatVoiceToggleControlView, _) in
      self.applyAppearance()
    }
    applyAppearance()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let radius = min(bounds.width, bounds.height) * 0.5
    if abs(layer.cornerRadius - radius) > 0.25 {
      layer.cornerRadius = radius
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      haptic.prepare()
      applyAppearance()
    }
  }

  func configure(
    isVoiceBarActive: Bool, size: CGFloat, isDisabled: Bool, onToggle: @escaping () -> Void
  ) {
    self.isVoiceBarActive = isVoiceBarActive
    self.controlSize = size
    self.isToggleDisabled = isDisabled
    self.onToggle = onToggle
    self.isEnabled = !isDisabled
    if isDisabled && isHighlighted { isHighlighted = false }
    applyAppearance()
  }

  @objc private func handleTouchUpInside() {
    guard !isToggleDisabled else { return }
    haptic.impactOccurred()
    haptic.prepare()
    onToggle?()
  }

  private func ensureSymbolImages(pointSize: CGFloat) {
    guard
      abs(cachedSymbolPointSize - pointSize) > 0.1 || cachedMicImage == nil
        || cachedKeyboardImage == nil
    else { return }
    cachedSymbolPointSize = pointSize
    let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
    cachedMicImage = UIImage(systemName: "mic", withConfiguration: config)?.withRenderingMode(
      .alwaysTemplate)
    cachedKeyboardImage = UIImage(systemName: "keyboard", withConfiguration: config)?
      .withRenderingMode(.alwaysTemplate)
  }

  private func applyHighlightState() {
    UIView.performWithoutAnimation {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      iconView.alpha = (isHighlighted && !isToggleDisabled) ? 0.55 : 1.0
      CATransaction.commit()
    }
  }

  private func applyAppearance() {
    let isDark = traitCollection.userInterfaceStyle == .dark
    let pointSize = controlSize * 0.44
    ensureSymbolImages(pointSize: pointSize)

    let bg: UIColor = isDark ? .tertiarySystemBackground : .secondarySystemBackground
    let border = UIColor.label.withAlphaComponent(isDark ? 0.12 : 0.08)
    let fg: UIColor = isToggleDisabled ? .tertiaryLabel : .label
    let image = isVoiceBarActive ? cachedKeyboardImage : cachedMicImage

    UIView.performWithoutAnimation {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      backgroundColor = bg
      layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
      layer.borderWidth = 0.8
      layer.cornerRadius = controlSize * 0.5
      iconView.layer.removeAllAnimations()
      if iconView.image !== image { iconView.image = image }
      iconView.tintColor = fg
      iconView.alpha = (isHighlighted && !isToggleDisabled) ? 0.55 : 1.0
      CATransaction.commit()
    }

    accessibilityTraits = isToggleDisabled ? [.button, .notEnabled] : .button
    accessibilityLabel =
      isToggleDisabled
      ? String(localized: "语音通话中")
      : (isVoiceBarActive ? String(localized: "切换为键盘输入") : String(localized: "切换为按住说话"))
  }
}

/// Pure UIKit `touchesBegan` 0ms-latency hold-to-talk bar with `-44pt` slide-up cancel.
private struct WeChatHoldToTalkBar: View {
  let dictationManager: ModexAudioDictationManager
  let autoSendOnRelease: Bool
  var barHeight: CGFloat = 44
  var cornerRadius: CGFloat = 22
  var isVisible: Bool = true
  let onStartDictation: () -> Void
  let onFinishDictation: (_ cancelled: Bool) -> Void

  var body: some View {
    WeChatHoldToTalkBarRepresentable(
      isExternalDictating: dictationManager.isDictating
        && dictationManager.triggerSource == .inputBox,
      isExternalCancelling: dictationManager.isCancellingHold,
      isFinalizing: dictationManager.isFinalizing,
      autoSendOnRelease: autoSendOnRelease,
      barHeight: barHeight,
      cornerRadius: cornerRadius,
      isVisible: isVisible,
      onStartDictation: {
        dictationManager.isCancellingHold = false
        onStartDictation()
      },
      onCancelStateChanged: { cancelling in
        dictationManager.isCancellingHold = cancelling
      },
      onFinishDictation: { cancelled in
        dictationManager.isCancellingHold = false
        onFinishDictation(cancelled)
      }
    )
    .frame(maxWidth: .infinity)
    .frame(height: barHeight)
    .allowsHitTesting(isVisible)
    .accessibilityHidden(!isVisible)
  }
}

private struct WeChatHoldToTalkBarRepresentable: UIViewRepresentable {
  let isExternalDictating: Bool
  let isExternalCancelling: Bool
  let isFinalizing: Bool
  let autoSendOnRelease: Bool
  let barHeight: CGFloat
  let cornerRadius: CGFloat
  let isVisible: Bool
  let onStartDictation: () -> Void
  let onCancelStateChanged: (Bool) -> Void
  let onFinishDictation: (_ cancelled: Bool) -> Void

  func makeUIView(context: Context) -> WeChatHoldToTalkControlView {
    let view = WeChatHoldToTalkControlView()
    view.configure(
      cornerRadius: cornerRadius,
      autoSendOnRelease: autoSendOnRelease,
      externalDictating: isExternalDictating,
      externalCancelling: isExternalCancelling,
      isFinalizing: isFinalizing,
      isVisible: isVisible,
      onStartDictation: onStartDictation,
      onCancelStateChanged: onCancelStateChanged,
      onFinishDictation: onFinishDictation
    )
    return view
  }

  func updateUIView(_ uiView: WeChatHoldToTalkControlView, context: Context) {
    uiView.configure(
      cornerRadius: cornerRadius,
      autoSendOnRelease: autoSendOnRelease,
      externalDictating: isExternalDictating,
      externalCancelling: isExternalCancelling,
      isFinalizing: isFinalizing,
      isVisible: isVisible,
      onStartDictation: onStartDictation,
      onCancelStateChanged: onCancelStateChanged,
      onFinishDictation: onFinishDictation
    )
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, uiView: WeChatHoldToTalkControlView, context: Context
  ) -> CGSize? {
    CGSize(width: proposal.width ?? UIView.noIntrinsicMetric, height: barHeight)
  }
}

private final class WeChatHoldToTalkControlView: UIView {
  private enum PressState: Equatable {
    case idle
    case recording
    case cancelling
    case finalizing
  }

  private let cancelDragThreshold: CGFloat = -44
  private let contentStack = UIStackView()
  private let iconView = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let titleLabel = UILabel()

  private let startHaptic = UIImpactFeedbackGenerator(style: .medium)
  private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
  private let cancelHaptic = UINotificationFeedbackGenerator()

  private var pressState: PressState = .idle
  private weak var activeTouch: UITouch?
  private var startGlobalY: CGFloat = 0

  private var autoSendOnRelease = false
  private var externalDictating = false
  private var externalCancelling = false
  private var isFinalizing = false
  private var onStartDictation: (() -> Void)?
  private var onCancelStateChanged: ((Bool) -> Void)?
  private var onFinishDictation: ((Bool) -> Void)?

  private static let iconConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
  private static let micImage = UIImage(systemName: "mic.fill", withConfiguration: iconConfig)
  private static let waveformImage = UIImage(systemName: "waveform", withConfiguration: iconConfig)
  private static let cancelImage = UIImage(
    systemName: "xmark.circle.fill", withConfiguration: iconConfig)

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupView()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupView() {
    isMultipleTouchEnabled = false
    isExclusiveTouch = true
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityHint = String(localized: "按住说话，松开完成语音转文字，向上滑动取消")

    layer.cornerCurve = .continuous
    clipsToBounds = true

    contentStack.axis = .horizontal
    contentStack.alignment = .center
    contentStack.spacing = 7
    contentStack.isUserInteractionEnabled = false
    contentStack.translatesAutoresizingMaskIntoConstraints = false

    iconView.contentMode = .scaleAspectFit
    iconView.isUserInteractionEnabled = false
    iconView.setContentHuggingPriority(.required, for: .horizontal)

    spinner.hidesWhenStopped = true
    spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
    spinner.isUserInteractionEnabled = false

    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.numberOfLines = 1
    titleLabel.adjustsFontSizeToFitWidth = true
    titleLabel.minimumScaleFactor = 0.68
    titleLabel.isUserInteractionEnabled = false

    contentStack.addArrangedSubview(spinner)
    contentStack.addArrangedSubview(iconView)
    contentStack.addArrangedSubview(titleLabel)
    addSubview(contentStack)

    NSLayoutConstraint.activate([
      contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
      contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
    ])

    registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (self: WeChatHoldToTalkControlView, _) in
      self.applyAppearance()
    }
    applyAppearance()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      startHaptic.prepare()
      lightHaptic.prepare()
      cancelHaptic.prepare()
      applyAppearance()
    }
  }

  func configure(
    cornerRadius: CGFloat,
    autoSendOnRelease: Bool,
    externalDictating: Bool,
    externalCancelling: Bool,
    isFinalizing: Bool,
    isVisible: Bool,
    onStartDictation: @escaping () -> Void,
    onCancelStateChanged: @escaping (Bool) -> Void,
    onFinishDictation: @escaping (Bool) -> Void
  ) {
    self.autoSendOnRelease = autoSendOnRelease
    self.externalDictating = externalDictating
    self.externalCancelling = externalCancelling
    self.isFinalizing = isFinalizing
    self.onStartDictation = onStartDictation
    self.onCancelStateChanged = onCancelStateChanged
    self.onFinishDictation = onFinishDictation
    UIView.performWithoutAnimation {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.cornerRadius = cornerRadius
      isHidden = !isVisible
      isUserInteractionEnabled = isVisible
      CATransaction.commit()
    }
    applyAppearance()
  }

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    pressState == .idle && !isFinalizing
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard !isFinalizing, activeTouch == nil, let touch = touches.first else { return }
    activeTouch = touch
    startGlobalY = touch.location(in: nil).y
    pressState = .recording
    applyAppearance()
    startHaptic.impactOccurred()
    startHaptic.prepare()
    onStartDictation?()
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let activeTouch, touches.contains(activeTouch), pressState != .idle else { return }
    let deltaY = activeTouch.location(in: nil).y - startGlobalY
    let nextState: PressState = deltaY < cancelDragThreshold ? .cancelling : .recording
    guard nextState != pressState else { return }
    pressState = nextState
    applyAppearance()
    let cancelling = (nextState == .cancelling)
    if cancelling {
      cancelHaptic.notificationOccurred(.warning)
      cancelHaptic.prepare()
    } else {
      lightHaptic.impactOccurred()
      lightHaptic.prepare()
    }
    onCancelStateChanged?(cancelling)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let activeTouch, touches.contains(activeTouch) else { return }
    let deltaY = activeTouch.location(in: nil).y - startGlobalY
    let shouldCancel = (pressState == .cancelling) || (deltaY < cancelDragThreshold)
    finishCurrentPress(cancelled: shouldCancel, fireReleaseHaptic: !shouldCancel)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let activeTouch, touches.contains(activeTouch) else { return }
    finishCurrentPress(cancelled: true, fireReleaseHaptic: false)
  }

  private func finishCurrentPress(cancelled: Bool, fireReleaseHaptic: Bool) {
    let wasActive = (pressState != .idle) || externalDictating
    activeTouch = nil
    pressState = .idle
    applyAppearance()
    guard wasActive else { return }
    if fireReleaseHaptic {
      startHaptic.impactOccurred()
      startHaptic.prepare()
    }
    onFinishDictation?(cancelled)
  }

  private var effectiveState: PressState {
    if pressState != .idle { return pressState }
    if externalDictating { return externalCancelling ? .cancelling : .recording }
    if isFinalizing { return .finalizing }
    return .idle
  }

  private func applyAppearance() {
    let isDark = traitCollection.userInterfaceStyle == .dark
    let state = effectiveState

    let bg: UIColor
    let border: UIColor
    let fg: UIColor
    let icon: UIImage?
    let title: String
    let showSpinner: Bool

    switch state {
    case .cancelling:
      bg = Self.opaqueTinted(.systemRed, alpha: isDark ? 0.26 : 0.14, traits: traitCollection)
      border = UIColor.systemRed.withAlphaComponent(0.55)
      fg = .systemRed
      icon = Self.cancelImage
      title = String(localized: "松开手指，取消发送")
      showSpinner = false
    case .recording:
      bg = Self.opaqueTinted(.systemIndigo, alpha: isDark ? 0.28 : 0.14, traits: traitCollection)
      border = UIColor.systemIndigo.withAlphaComponent(0.45)
      fg = .systemIndigo
      icon = Self.waveformImage
      title =
        autoSendOnRelease
        ? String(localized: "松开 发送 · 上滑取消") : String(localized: "松开 转文字 · 上滑取消")
      showSpinner = false
    case .finalizing:
      bg = Self.opaqueTinted(.systemIndigo, alpha: isDark ? 0.16 : 0.08, traits: traitCollection)
      border = UIColor.systemIndigo.withAlphaComponent(0.32)
      fg = .systemIndigo
      icon = nil
      title = String(localized: "正在识别语音…")
      showSpinner = true
    case .idle:
      bg = isDark ? .tertiarySystemBackground : .secondarySystemBackground
      border = UIColor.label.withAlphaComponent(isDark ? 0.12 : 0.08)
      fg = .label
      icon = Self.micImage
      title = String(localized: "按住 说话")
      showSpinner = false
    }

    backgroundColor = bg
    layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
    layer.borderWidth = (state == .idle) ? 0.8 : 1.2
    if showSpinner {
      iconView.isHidden = true
      spinner.color = fg
      if !spinner.isAnimating { spinner.startAnimating() }
    } else {
      if spinner.isAnimating { spinner.stopAnimating() }
      iconView.isHidden = false
      iconView.image = icon
      iconView.tintColor = fg
    }
    titleLabel.text = title
    titleLabel.textColor = fg
    accessibilityLabel = title
  }

  private static func opaqueTinted(
    _ tint: UIColor, alpha: CGFloat, traits: UITraitCollection
  ) -> UIColor {
    let base = UIColor.systemBackground.resolvedColor(with: traits)
    let fg = tint.resolvedColor(with: traits)
    var br: CGFloat = 0
    var bg: CGFloat = 0
    var bb: CGFloat = 0
    var ba: CGFloat = 1
    var fr: CGFloat = 0
    var fgG: CGFloat = 0
    var fb: CGFloat = 0
    var fa: CGFloat = 1
    base.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
    fg.getRed(&fr, green: &fgG, blue: &fb, alpha: &fa)
    let inv = 1 - alpha
    return UIColor(
      red: br * inv + fr * alpha, green: bg * inv + fgG * alpha, blue: bb * inv + fb * alpha,
      alpha: 1.0)
  }
}

private struct ModexDictationActiveBar: View {
  let dictationManager: ModexAudioDictationManager
  let autoSendOnRelease: Bool
  var horizontalInset: CGFloat = 16
  let onStop: () -> Void

  var body: some View {
    let isCancelling = dictationManager.isCancellingHold
    let isFinalizingOnly = !dictationManager.isDictating && dictationManager.isFinalizing
    let isHold = dictationManager.isHoldToTalkActive

    HStack(spacing: 10) {
      if isCancelling {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.red)
        Text("松手取消本次语音")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.red)
          .lineLimit(1)
        Spacer(minLength: 0)
      } else if isFinalizingOnly {
        ProgressView()
          .controlSize(.mini)
          .tint(.indigo)
        Text(autoSendOnRelease ? "正在识别并发送…" : "正在识别语音…")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 0)
      } else if isHold {
        waveformBars(
          levels: Array(dictationManager.soundLevels.suffix(10)),
          barWidth: 2.5, spacing: 2, maxHeight: 16)
        Text(autoSendOnRelease ? "松手发送 · 上滑取消" : "正在录音，松手转文字 · 上滑取消")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .minimumScaleFactor(0.78)
        Spacer(minLength: 0)
      } else {
        Text("语音输入")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        waveformBars(
          levels: dictationManager.soundLevels, barWidth: 3, spacing: 2.5, maxHeight: 18
        )
        .frame(maxWidth: .infinity)
        Button("完成") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          onStop()
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.indigo)
        .buttonStyle(.plain)
      }
    }
    .frame(height: 20)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(isCancelling ? Color.red.opacity(0.14) : Color.indigo.opacity(0.09))
    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .stroke(
          isCancelling ? Color.red.opacity(0.30) : Color.indigo.opacity(0.20), lineWidth: 0.75)
    )
    .padding(.horizontal, horizontalInset)
    .animation(.easeOut(duration: 0.14), value: isCancelling)
  }

  private func waveformBars(
    levels: [CGFloat], barWidth: CGFloat, spacing: CGFloat, maxHeight: CGFloat
  ) -> some View {
    let minHeight: CGFloat = 3.5
    return HStack(spacing: spacing) {
      ForEach(0..<levels.count, id: \.self) { index in
        let level = min(1.0, max(0.0, levels[index]))
        let barHeight = minHeight + level * (maxHeight - minHeight)
        RoundedRectangle(cornerRadius: barWidth / 2, style: .continuous)
          .fill(Color.indigo)
          .frame(width: barWidth, height: barHeight)
          .animation(.easeOut(duration: 0.065), value: level)
      }
    }
    .frame(height: maxHeight)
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
