// Classic toolbar and expanded editor adapted from Multigravity.
// See ../Multigravity-LICENSE.txt.
import SwiftUI
import UniformTypeIdentifiers

struct ChatComposer: View {
  @ObservedObject var chat: Conversation
  @EnvironmentObject private var deck: ModelDeck
  @Environment(\.canChooseSpeed) private var canChooseSpeed
  let full: Bool
  @Binding var expanded: Bool
  @Binding var follow: Bool
  let open: (ComposerAction) -> Void
  @State private var selection = DraftSelection()
  @State private var writing = false
  @State private var more = false
  @State private var pendingAttachment: (() -> Void)?
  @State private var importText = false
  @AppStorage("composer.delivery") private var delivery = MessageDelivery.immediate
  @AppStorage("composer.floating") private var floating = false
  @AppStorage("composer.autofocus") private var autofocus = true
  @AppStorage("composer.slash") private var slash = true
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
  var body: some View {
    VStack(alignment: .leading, spacing: expanded ? 0 : 8) {
      if expanded {
        header
      } else {
        if !floating { Divider() }
        if let q = chat.queue, !q.items.isEmpty { QueueCard(chat: chat, queue: q) }
      }
      notices
      if !chat.quotes.isEmpty {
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
        }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: chat.quotes.count == 1 ? 51 : 106)
          .fixedSize(horizontal: false, vertical: true)
      }
      if expanded {
        if !chat.selectedSkills.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack { skillChips }.padding(.horizontal, 16).padding(.top, 6)
          }
        }
        editor.frame(maxWidth: .infinity, maxHeight: .infinity)
        Divider().opacity(0.3)
        HStack(spacing: 8) {
          quickTools
          sendActions
        }
        .padding(.horizontal, 14).padding(.vertical, 8).overlay(alignment: .top) {
          popup.fixedSize(horizontal: false, vertical: true).frame(height: 0, alignment: .bottom)
        }
      } else {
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
            sendActions
          }.padding(.horizontal, floating ? 10 : 16)
        }
        .padding(.vertical, floating ? 9 : 0)
        .background {
          if floating {
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.regularMaterial)
              .overlay(
                RoundedRectangle(cornerRadius: 24).strokeBorder(
                  .secondary.opacity(0.18), lineWidth: 0.8)
              )
              .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
          }
        }
        .padding(.horizontal, floating ? 10 : 0)
        .overlay(alignment: .top) {
          popup.fixedSize(horizontal: false, vertical: true).frame(height: 0, alignment: .bottom)
        }
      }
    }
    .padding(.bottom, expanded ? 0 : 6).background(.background)
    .onAppear { if chat.chat.localDraft && autofocus { writing = true } }
    .onChange(of: phase) { if phase == .background { chat.permissionDraft.invalidate() } }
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
    .fullScreenCover(item: $previewQuote) { quote in
      TextSelectionSheet(title: "引用回复", content: quote.text)
    }
    .onChange(of: chat.draft) { _, text in
      dismissed = nil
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
        pendingAttachment = nil
        importText = false
        more = false
      }
    }
    .fileImporter(
      isPresented: $importText,
      allowedContentTypes: [
        .plainText, .sourceCode, .json, .commaSeparatedText,
        UTType(filenameExtension: "md") ?? .plainText,
      ]
    ) { result in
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
    .task(id: stopGuard) {
      guard stopGuard else { return }
      try? await Task.sleep(for: .milliseconds(650))
      if !Task.isCancelled { stopGuard = false }
    }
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
  private func attachment(_ title: String, _ icon: String, action: @escaping () -> Void)
    -> some View
  {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      pendingAttachment = action
      more = false
    } label: {
      HStack(spacing: 12) {
        Image(systemName: icon).font(.system(size: 16, weight: .medium)).frame(
          width: 38, height: 38
        )
        .background(Color.primary.opacity(0.07), in: Circle())
        Text(title).font(.system(size: 15.5, weight: .medium))
        Spacer(minLength: 0)
      }.foregroundStyle(.primary).frame(minHeight: 48).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private var attachments: some View {
    VStack(spacing: 4) {
      if allowsImages {
        attachment("从相册选择", "photo") { open(.photos) }.disabled(chat.photos.count >= 3)
      }
      attachment("导入文本与代码", "doc.text") { importText = true }
      if chat.canSearchFiles { attachment("引用项目文件", "at") { show("@") } }
      attachment("粘贴文本", "doc.on.clipboard") {
        if let text = UIPasteboard.general.string { insert(text) }
      }
      if !expanded { attachment("长文本编辑", "arrow.up.left.and.arrow.down.right") { expand() } }
    }.padding(12).frame(width: 268)
      .disabled(chat.denied || chat.busy || chat.importing)
      .presentationCompactAdaptation(.popover)
      .onDisappear {
        let action = pendingAttachment
        pendingAttachment = nil
        if !chat.denied { action?() }
      }
  }
  @ViewBuilder private var popup: some View {
    if let token = trigger, token != dismissed {
      ComposerSuggestions(
        chat: chat, full: full, token: token, height: expanded ? 190 : multiline ? 150 : 228,
        choose: { choose($0, for: token) }, close: { dismissed = token }
      )
      .id(token.files ? "@" + token.term : "/")
      .padding(.horizontal, 6).padding(.bottom, 5)

    }
  }
  private func expand() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    expanded.toggle()
    writing = true
  }
  private var editor: some View {
    let hint = chat.live ? "向本轮追加指令…" : "发送给 Agent 的指令…"
    return ComposerText(
      text: $chat.draft, selection: $selection, focused: $writing, expanded: expanded,
      multiline: multiline, placeholder: hint
    )
    .frame(minHeight: 44)
    .onGeometryChange(for: Bool.self) {
      $0.size.height > 55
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
  private var plus: some View {
    Button {
      if Date().timeIntervalSince(lastLongPress) < 0.35 { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      writing = false
      more = true
    } label: {
      Image(systemName: more ? "xmark" : "plus").font(
        .system(size: expanded ? 14.5 : 13, weight: .semibold)
      )
      .foregroundStyle(expanded ? Color.primary : .indigo)
      .frame(width: expanded ? 28 : 34, height: expanded ? 28 : 32)
      .background(
        Color(uiColor: expanded ? .tertiarySystemFill : .secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: expanded ? 14 : 10)
      )
      .overlay(
        RoundedRectangle(cornerRadius: expanded ? 14 : 10).stroke(
          Color.secondary.opacity(expanded ? 0 : 0.25)))
    }.buttonStyle(.plain)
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
      .popover(isPresented: $more, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
        attachments
      }
  }
  @ViewBuilder private var quickTools: some View {
    plus
    ForEach((chat.canSearchFiles ? ["@"] : []) + (slash ? ["/"] : []), id: \.self) { symbol in
      Button {
        show(symbol)
      } label: {
        Text(symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
          .frame(width: 28, height: 28).background(
            Color(uiColor: .tertiarySystemFill).opacity(0.75), in: Circle())
      }.buttonStyle(.plain).accessibilityLabel(symbol == "@" ? "引用" : "命令").accessibilityIdentifier(
        symbol == "@" ? "composer.at" : "composer.slash")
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
        if full { PermissionChip(chat: chat) }
        if let speedRow, !chat.live { TurnSpeedMenu(chat: chat, row: speedRow) }
        skillChips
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
                in: RoundedRectangle(cornerRadius: 10)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 10).stroke(
                  plan ? Color.indigo.opacity(0.25) : Color.clear))
          }.buttonStyle(.plain).disabled(chat.live || chat.busy || !chat.streaming)
            .accessibilityIdentifier("chat.mode").accessibilityHint("轻点切换。发送下一条消息时，同步更改电脑上的会话模式。")
        }

        if slash {
          Button {
            show("/")
          } label: {
            Image(systemName: "slash.circle").font(.system(size: 16, weight: .medium))
              .foregroundStyle(.indigo)
              .frame(width: 34, height: 32).background(
                Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10)
              )
              .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
          }.buttonStyle(.plain).accessibilityLabel("斜杠命令与技能").accessibilityIdentifier(
            "composer.slash")
        }
        if full && !chat.chat.localDraft {
          Button("技能") {
            writing = false
            open(.skills)
          }.font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
            .padding(.horizontal, 11).frame(height: 32).background(
              Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        if chat.canReadChanges || chat.canSearchFiles {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            writing = false
            open(.changes)
          } label: {
            Text(chat.canReadChanges ? "文件改动" : "搜索文件")
              .font(.system(size: 13, weight: .medium)).foregroundColor(.primary)
              .padding(.horizontal, 14).frame(height: 32)
              .background(
                Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(
                  Color.secondary.opacity(0.25), lineWidth: 1))
          }.buttonStyle(.plain).accessibilityIdentifier("workspace.open")
        }
      }.padding(.horizontal, 16).padding(.top, 6)
    }
  }
  @ViewBuilder private var notices: some View {
    if !chat.photos.isEmpty || chat.importing { PhotoStrip(chat: chat) }
    if !allowsImages && !chat.photos.isEmpty {
      Text("当前模型不支持图片，请移除图片或选择支持图片的模型。")
        .font(.footnote).foregroundStyle(.orange).padding(.horizontal)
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
      Text("模型与强度将在下一轮生效").font(.caption).foregroundStyle(.secondary).padding(.horizontal)
    }
    if let error = chat.error {
      Text(error).font(.footnote).foregroundStyle(.orange).padding(.horizontal)
    }
    if let mode = chat.proposedMode, !chat.live {
      HStack {
        Text(mode == "plan" ? "发送后，电脑和手机都将使用计划模式。" : "发送后，电脑和手机都将使用默认模式。")
        Spacer()
        Button("撤销") { chat.proposedMode = nil }.disabled(chat.busy)
      }.font(.footnote).foregroundStyle(Color.indigo).padding(.horizontal, 16)
    }
    if chat.live && !chat.draft.isEmpty && chat.queue != nil && chat.photos.isEmpty {
      HStack(spacing: 14) {
        Label("排队至下一轮", systemImage: "text.badge.plus")
        Label("追加到本轮", systemImage: "arrow.turn.up.right")
      }.font(.caption2).foregroundStyle(.secondary).frame(
        maxWidth: .infinity, alignment: .trailing
      ).padding(.horizontal, 18)
    }

  }
  @ViewBuilder private var sendActions: some View {
    let expected = chat.current
    let canQueue =
      chat.live && chat.queue != nil && chat.photos.isEmpty && !chat.importing
      && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let primaryQueue = canQueue && delivery == .queue
    if canQueue {
      let draft = chat.draft
      Button {
        writing = false
        expanded = false
        stopGuard = true
        Task { await chat.changeQueue("enqueue", expected: expected, text: draft) }
      } label: {
        Image(systemName: "text.badge.plus").font(.title3).foregroundStyle(
          primaryQueue ? Color.white : .indigo
        )
        .frame(width: 44, height: 44).background(
          primaryQueue ? Color.indigo : Color(uiColor: .secondarySystemBackground), in: Circle())
      }.disabled(!chat.streaming || chat.busy || selection.marked || chat.permissionDraft == .expired)
        .accessibilityLabel("加入队列")
        .accessibilityHint("由 Codex 在后续轮次处理").accessibilityIdentifier("chat.enqueue")
    }
    if !chat.live || !chat.draft.isEmpty || !chat.photos.isEmpty {
      let kind = chat.live ? "steer" : "start"
      let ready =
        chat.streaming && !chat.busy && !chat.importing && !selection.marked
        && chat.permissionDraft != .expired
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
        Image(systemName: chat.live ? "arrow.turn.up.right" : "arrow.up").font(.title3.bold())
          .foregroundStyle(
            ready ? (primaryQueue ? Color.indigo : .white) : Color.secondary.opacity(0.45)
          )
          .frame(width: 44, height: 44).background(
            ready && !primaryQueue ? Color.indigo : Color(uiColor: .secondarySystemBackground),
            in: Circle())
      }.disabled(!ready).accessibilityLabel(chat.live ? "追加到本轮" : "发送").accessibilityIdentifier(
        chat.live ? "chat.steer" : "chat.send")
    }
    if chat.live {
      Button {
        Task { await chat.submit("interrupt", expected: expected) }
      } label: {
        Image(systemName: "stop.fill").foregroundStyle(.red).frame(width: 44, height: 44)
          .background(Color(uiColor: .secondarySystemBackground), in: Circle())
      }.accessibilityLabel("停止").accessibilityIdentifier("chat.stop").disabled(
        !chat.streaming || chat.busy || stopGuard)
    }

  }
}
