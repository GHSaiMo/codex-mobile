import SwiftUI

struct ReviewPrompt: Decodable, Identifiable, Equatable {
  struct Question: Decodable, Identifiable, Equatable {
    struct Option: Decodable, Equatable {
      let label, description: String
    }
    let id, header, question: String
    let isOther: Bool
    let options: [Option]?
  }
  let id, version, turn, kind: String
  let command, directory, reason: String?
  let choices: [String]?
  let questions: [Question]?
  let sourceItem, missingGrant: String?
}
struct ReviewReply: Encodable {
  let id, version, decision: String
  var answers: [String: String]?
  var patchVersion: String?
}

extension Conversation {
  func respond(
    _ prompt: ReviewPrompt, _ decision: String, answers: [String: String]? = nil,
    patchVersion: String? = nil
  ) async {
    guard (prompt.kind == "patch") == (patchVersion != nil), !busy, streaming, live,
      current == prompt.turn, reviews.contains(prompt),
      !awaiting.contains(prompt.id)
    else { return }
    busy = true
    awaiting.insert(prompt.id)
    error = nil
    defer { busy = false }
    let reply = ReviewReply(
      id: prompt.id, version: prompt.version, decision: decision, answers: answers,
      patchVersion: patchVersion)
    do {
      let receipt = try await API.mutate(
        device, Mutation(kind: "review", thread: chat.id, turn: prompt.turn, reply: reply))
      guard receipt.thread == chat.id, receipt.turn == prompt.turn else {
        throw LinkFailure.changed
      }
      resolve(prompt.id)
    } catch {
      if reviews.contains(prompt) {
        self.error = error.localizedDescription
        if (error as? LinkFailure) == .changed || (error as? LinkFailure) == .denied {
          resolve(prompt.id)
        }
      }
    }
  }
  func resolve(_ id: String) {
    reviews.removeAll { $0.id == id }
    awaiting.remove(id)
  }
}

struct ReviewCard: View {
  @ObservedObject var chat: Conversation
  let prompt: ReviewPrompt
  var docked: Bool = false
  @State private var decision: String?
  @State private var showSheet = false
  @State private var collapsed = false
  private var pending: Bool { chat.awaiting.contains(prompt.id) }
  private var patch: Bool { prompt.kind == "patch" }
  private var command: Bool { prompt.kind == "command" }
  private var desktop: Bool { prompt.kind == "desktop" }
  private var title: LocalizedStringKey {
    if desktop { return prompt.missingGrant == nil ? "请在电脑上处理" : "手机缺少审批权限" }
    return patch ? "文件改动审批" : "命令执行审批"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: collapsed ? 0 : 10) {
      HStack(spacing: 9) {
        Image(
          systemName: desktop
            ? "desktopcomputer"
            : patch
              ? "doc.badge.ellipsis"
              : "shield.lefthalf.filled"
        )
        .font(docked ? .body.weight(.semibold) : .title3).foregroundStyle(Color.indigo)
        Text(title).font(
          .subheadline.weight(.semibold))
        Spacer()
        if pending {
          ProgressView().controlSize(.small)
        } else {
          Text(desktop ? "等待中" : "安全确认").font(
            .caption2.weight(.semibold)
          )
          .foregroundStyle(Color.indigo)
          .padding(.horizontal, 8).padding(.vertical, 3.5).background(
            Color.indigo.opacity(0.1), in: Capsule())
        }
        if docked {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.18)) { collapsed.toggle() }
          } label: {
            Image(systemName: collapsed ? "chevron.up" : "chevron.down")
              .font(.caption.bold())
              .foregroundStyle(.secondary)
              .frame(width: 26, height: 26)
              .background(Color(uiColor: .tertiarySystemFill), in: Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(collapsed ? "展开审批卡片" : "收起审批卡片")
        }
      }
      if !collapsed {
        if desktop {
          Group {
            switch prompt.missingGrant {
            case "review": Text("这部手机未获一次性命令审批及回答问题权限，请在电脑上处理。")
            case "patch": Text("这部手机缺少改动预览或文件审批权限，请在电脑上处理。")
            default: Text("此请求需要桌面确认，请在电脑端 Codex 中处理。")
            }
          }.font(.footnote).foregroundStyle(.secondary)
        } else if patch {
          Text("查看本次改动的完整路径和差异后，再决定是否允许写入。")
            .font(.footnote).foregroundStyle(.secondary)
          Button("预览改动", systemImage: "doc.text.magnifyingglass") { showSheet = true }
            .buttonStyle(.borderedProminent).tint(.indigo).accessibilityIdentifier("patch.patchopen")
        } else if command {
          Text(verbatim: prompt.command ?? "").font(.system(.footnote, design: .monospaced))
            .lineLimit(docked ? 3 : 4).frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).background(
              Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
          HStack {
            if prompt.choices?.contains("decline") == true {
              Button("拒绝") { decision = "decline" }.buttonStyle(.bordered).accessibilityIdentifier(
                "review.decline")
            }
            if prompt.choices?.contains("cancel") == true {
              Button("取消本轮", role: .destructive) { decision = "cancel" }.buttonStyle(.bordered)
                .accessibilityIdentifier("review.cancelreview")
            }
            Spacer()
            Button("查看详情", systemImage: "chevron.right") { showSheet = true }.buttonStyle(
              .borderedProminent
            ).tint(.indigo).accessibilityIdentifier("review.approve")
          }.font(.subheadline)
        }
      }
    }
    .padding(docked ? 12 : 14)
    .background(
      docked ? Color(uiColor: .systemBackground) : Color(uiColor: .secondarySystemBackground),
      in: RoundedRectangle(cornerRadius: docked ? 16 : 18, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: docked ? 16 : 18, style: .continuous)
        .stroke(Color.indigo.opacity(docked ? 0.38 : 0.25), lineWidth: docked ? 1.0 : 0.9)
    )
    .shadow(color: docked ? .black.opacity(0.08) : .clear, radius: docked ? 6 : 0, y: docked ? 2 : 0)
    .disabled(!chat.streaming || chat.busy || pending)
    .confirmationDialog(
      decision == "cancel" ? "取消电脑上正在运行的这一轮？" : "拒绝此命令并让任务继续？",
      isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }),
      titleVisibility: .visible, presenting: decision
    ) { choice in
      Button(choice == "cancel" ? "确认取消本轮" : "确认拒绝", role: .destructive) {
        Task { await chat.respond(prompt, choice) }
      }
      Button("返回", role: .cancel) {}
    }
    .sheet(isPresented: $showSheet) {
      if patch {
        PatchApprovalSheet(chat: chat, prompt: prompt)
      } else {
        ReviewSheet(chat: chat, prompt: prompt)
      }
    }
  }
}

private struct ReviewSheet: View {
  @ObservedObject var chat: Conversation
  let prompt: ReviewPrompt
  @State private var confirm = false
  @Environment(\.dismiss) private var dismiss
  private var active: Bool {
    chat.streaming && chat.current == prompt.turn && chat.reviews.contains(prompt)
  }
  var body: some View {
    NavigationStack {
      Form {
        if prompt.kind == "command" {
          Section("待执行的完整命令") {
            Text(verbatim: prompt.command ?? "").font(.system(.body, design: .monospaced))
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true).environment(
                \.layoutDirection, .leftToRight)
          }
          Section("工作目录") {
            Text(verbatim: prompt.directory ?? "").font(.footnote.monospaced()).textSelection(
              .enabled)
          }
          if let reason = prompt.reason, !reason.isEmpty {
            Section("Agent 提供的原因") { Text(verbatim: reason) }
          }
          if prompt.choices?.contains("accept") == true {
            Section {
              Button("仅允许这一次", systemImage: "shield.lefthalf.filled") { confirm = true }
                .accessibilityIdentifier("review.once")
            } footer: {
              Text("命令可能在电脑的沙箱外执行。请核对完整命令与工作目录。此决定不会创建长期规则。")
            }
          }
        }
        if let error = chat.error { Text(error).foregroundStyle(.orange) }
      }.disabled(!active || chat.busy || chat.awaiting.contains(prompt.id))
        .navigationTitle("命令执行审批")
        .navigationBarTitleDisplayMode(.inline)
        .presentationDragIndicator(.visible)
        .confirmationDialog("允许在电脑上执行此命令？", isPresented: $confirm, titleVisibility: .visible) {
          Button("确认仅本次允许") { Task { await chat.respond(prompt, "accept") } }
          Button("取消", role: .cancel) {}
        }
        .onChange(of: active) { _, valid in if !valid { dismiss() } }
    }
  }
}

// Keep ordinary questions above the composer while the transcript continues
// to stream. Only the user can submit a choice. Folding never sends a reply.
struct QuestionPanel: View {
  @ObservedObject var chat: Conversation
  @State private var selection = ""
  @State private var collapsed = false
  @State private var choices: [String: [String: String]] = [:]
  @State private var writeIns: [String: [String: String]] = [:]
  @State private var contentHeight: CGFloat = 144
  @FocusState private var focus: String?
  @Environment(\.verticalSizeClass) private var vertical
  private var prompts: [ReviewPrompt] { chat.reviews.filter { $0.kind == "questions" } }
  private var current: ReviewPrompt? { prompts.first { $0.version == selection } ?? prompts.first }
  private func key(_ p: ReviewPrompt, _ q: ReviewPrompt.Question) -> String { p.version + q.id }
  private func custom(_ p: ReviewPrompt, _ q: ReviewPrompt.Question) -> Bool {
    q.options?.isEmpty != false || choices[p.version]?[q.id] == ""
  }
  private func answers(_ p: ReviewPrompt) -> [String: String]? {
    guard let questions = p.questions, !questions.isEmpty else { return nil }
    var result = [String: String]()
    for q in questions {
      let selected = custom(p, q) ? writeIns[p.version]?[q.id] : choices[p.version]?[q.id]
      guard let answer = selected?.trimmingCharacters(in: .whitespacesAndNewlines),
        !answer.isEmpty, answer.utf8.count <= 4000
      else { return nil }
      result[q.id] = answer
    }
    return result
  }
  var body: some View {
    if let p = current, let questions = p.questions {
      let sending = chat.awaiting.contains(p.id)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Button {
            focus = nil
            withAnimation(.easeInOut(duration: 0.18)) { collapsed.toggle() }
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
              Text(questions.count == 1 ? "询问用户" : "需要确认 \(questions.count) 个问题")
                .font(.system(size: 14, weight: .semibold))
              Spacer()
              Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                .font(.caption.bold()).foregroundStyle(.secondary)
                .frame(width: 26, height: 26).background(
                  Color(uiColor: .tertiarySystemFill), in: Circle())
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityIdentifier("question.toggle")
          if prompts.count > 1 {
            Button {
              focus = nil
              let i = prompts.firstIndex(of: p) ?? 0
              selection = prompts[(i + 1) % prompts.count].version
              collapsed = false
            } label: {
              Text("\((prompts.firstIndex(of: p) ?? 0) + 1)/\(prompts.count)  下一组").font(.caption)
            }.accessibilityIdentifier("question.next")
          }
        }
        if !collapsed {
          ScrollViewReader { proxy in
            ScrollView {
              VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(questions.enumerated()), id: \.element.id) { index, q in
                  form(p, q, index: index, count: questions.count)
                }
              }.frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                  $0.size.height
                } action: {
                  contentHeight = $0
                }
            }
            .frame(
              height: min(contentHeight, vertical == .compact ? 100 : focus == nil ? 286 : 174)
            )
            .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
            .id(p.version)
            .onChange(of: focus) { _, id in
              if let id {
                Task { @MainActor in
                  try? await Task.sleep(for: .milliseconds(230))
                  if focus == id { proxy.scrollTo(id, anchor: .bottom) }
                }
              }
            }
          }.disabled(sending)
          HStack(spacing: 8) {
            Button {
              focus = nil
              collapsed = true
            } label: {
              Text("稍后回答").frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(
                  Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
            }.foregroundStyle(.secondary)
            Button {
              guard let values = answers(p) else { return }
              focus = nil
              Task { await chat.respond(p, "answer", answers: values) }
            } label: {
              Text(sending ? "等待确认" : "提交").frame(maxWidth: .infinity).padding(.vertical, 9)
                .foregroundStyle(.white)
                .background(Color.blue, in: RoundedRectangle(cornerRadius: 8))
            }.disabled(
              !chat.streaming || !chat.live || chat.current != p.turn || chat.busy || sending
                || answers(p) == nil
            )
            .opacity(answers(p) == nil || sending ? 0.55 : 1).accessibilityIdentifier(
              "review.reply")
          }.buttonStyle(.plain).font(.system(size: 14, weight: .medium))
        }
      }.padding(12)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.orange.opacity(0.43)))
        .compositingGroup()
        .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .onChange(of: prompts.map(\.version)) { old, next in
          choices = choices.filter { next.contains($0.key) }
          writeIns = writeIns.filter { next.contains($0.key) }
          if !next.contains(selection) { selection = "" }
          if next.contains(where: { !old.contains($0) }) { collapsed = false }
        }
    }
  }

  private func form(_ p: ReviewPrompt, _ q: ReviewPrompt.Question, index: Int, count: Int)
    -> some View
  {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top, spacing: 6) {
        if count > 1 {
          Text("Q\(index + 1)").font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 4).padding(.vertical, 2).background(
              .orange, in: RoundedRectangle(cornerRadius: 4))
        }
        Text(verbatim: q.question).font(.subheadline.weight(.semibold)).fixedSize(
          horizontal: false, vertical: true)
      }
      ForEach(Array((q.options ?? []).enumerated()), id: \.offset) { i, o in
        row(o.label, detail: o.description, selected: choices[p.version]?[q.id] == o.label) {
          focus = nil
          choices[p.version, default: [:]][q.id] = o.label
        }.accessibilityIdentifier("option." + q.id + "." + String(i))
      }
      if q.isOther && q.options?.isEmpty == false {
        row(String(localized: "自定义输入"), detail: "", selected: custom(p, q), pencil: true) {
          choices[p.version, default: [:]][q.id] = ""
          focus = key(p, q)
        }.accessibilityIdentifier("custom." + q.id)
      }
      if custom(p, q) {
        TextField(
          "输入自定义回答…",
          text: Binding(
            get: { writeIns[p.version]?[q.id] ?? "" },
            set: { writeIns[p.version, default: [:]][q.id] = $0 }), axis: .vertical
        )
        .textFieldStyle(.roundedBorder).lineLimit(1...4).focused($focus, equals: key(p, q))
        .accessibilityIdentifier("answer." + q.id).id(key(p, q))
      }
    }
  }

  private func row(
    _ label: String, detail: String, selected: Bool, pencil: Bool = false,
    choose: @escaping () -> Void
  ) -> some View {
    Button(action: choose) {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: pencil ? "pencil" : "text.bubble.fill").font(.caption2)
          .foregroundStyle(selected ? Color.white : .secondary)
          .frame(width: 20, height: 20)
          .background(
            selected ? Color.blue : Color(uiColor: .tertiarySystemFill),
            in: RoundedRectangle(cornerRadius: 5))
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: label).font(.subheadline).fixedSize(horizontal: false, vertical: true)
          if !detail.isEmpty { Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary) }
        }
        Spacer(minLength: 0)
        Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 15))
          .foregroundStyle(selected ? Color.blue : Color(uiColor: .tertiaryLabel))
      }.padding(.horizontal, 10).padding(.vertical, 8)
        .background(
          selected ? Color.blue.opacity(0.08) : Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 9)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 9).stroke(selected ? Color.blue.opacity(0.4) : .clear)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }
}
