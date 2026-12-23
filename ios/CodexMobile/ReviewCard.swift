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
  @State private var decision: String?
  @State private var showSheet = false
  private var pending: Bool { chat.awaiting.contains(prompt.id) }
  private var patch: Bool { prompt.kind == "patch" }
  private var command: Bool { prompt.kind == "command" }
  private var desktop: Bool { prompt.kind == "desktop" }
  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(spacing: 9) {
        Image(
          systemName: desktop
            ? "desktopcomputer"
            : patch
              ? "doc.badge.ellipsis"
              : command ? "shield.lefthalf.filled" : "questionmark.bubble.fill"
        )
        .font(.title3).foregroundStyle(Color.indigo)
        Text(desktop ? "请在电脑上处理" : patch ? "文件改动审批" : command ? "命令执行审批" : "需要你的回答").font(
          .subheadline.weight(.semibold))
        Spacer()
        if pending {
          ProgressView().controlSize(.small)
        } else {
          Text(command || patch ? "安全确认" : desktop ? "等待中" : "待回答").font(
            .caption2.weight(.semibold)
          )
          .foregroundStyle(Color.indigo)
          .padding(.horizontal, 8).padding(.vertical, 4).background(
            Color.indigo.opacity(0.1), in: Capsule())
        }
      }
      if desktop {
        Text("此请求需要桌面确认。请检查 Mac 上的待处理内容或设备审批权限。").font(.footnote).foregroundStyle(.secondary)
      } else if patch {
        Text("查看本次改动的完整路径和差异后，再决定是否允许写入。")
          .font(.footnote).foregroundStyle(.secondary)
        Button("预览改动", systemImage: "doc.text.magnifyingglass") { showSheet = true }
          .buttonStyle(.borderedProminent).tint(.indigo).accessibilityIdentifier("patch.patchopen")
      } else if command {
        Text(verbatim: prompt.command ?? "").font(.system(.footnote, design: .monospaced))
          .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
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
      } else {
        Text(verbatim: prompt.questions?.first?.question ?? "").font(.subheadline).lineLimit(3)
        Button("回答问题", systemImage: "text.bubble") { showSheet = true }.buttonStyle(
          .borderedProminent
        ).tint(.indigo).accessibilityIdentifier("review.answer")
      }
    }.padding(14).background(
      Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18)
    )
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.indigo.opacity(0.25)))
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
  @State private var answers: [String: String] = [:]
  @State private var custom: Set<String> = []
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
        } else if let questions = prompt.questions {
          ForEach(questions) { q in
            Section(q.header) {
              Text(verbatim: q.question).font(.headline)
              ForEach(Array((q.options ?? []).enumerated()), id: \.offset) { i, o in
                Button {
                  custom.remove(q.id)
                  answers[q.id] = o.label
                } label: {
                  HStack {
                    Image(
                      systemName: answers[q.id] == o.label && !custom.contains(q.id)
                        ? "checkmark.circle.fill" : "circle"
                    ).foregroundStyle(Color.indigo)
                    VStack(alignment: .leading, spacing: 5) {
                      Text(verbatim: o.label).foregroundStyle(.primary)
                      if !o.description.isEmpty {
                        Text(verbatim: o.description).font(.footnote).foregroundStyle(.secondary)
                      }
                    }
                    Spacer(minLength: 0)
                  }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("option." + q.id + "." + String(i))
              }
              if q.isOther || q.options?.isEmpty != false {
                if custom.contains(q.id) || q.options?.isEmpty != false {
                  TextField(
                    "输入回答",
                    text: Binding(get: { answers[q.id] ?? "" }, set: { answers[q.id] = $0 }),
                    axis: .vertical
                  ).lineLimit(2...8)
                } else {
                  Button("其他回答") {
                    custom.insert(q.id)
                    answers[q.id] = ""
                  }
                }
              }
            }
          }
          Button("提交回答") {
            let copy = answers
            Task { await chat.respond(prompt, "answer", answers: copy) }
          }.disabled(
            questions.contains { q in
              let a = answers[q.id] ?? ""
              return a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || a.utf8.count > 4000
            }
          ).accessibilityIdentifier("review.reply")
        }
        if let error = chat.error { Text(error).foregroundStyle(.orange) }
      }.disabled(!active || chat.busy || chat.awaiting.contains(prompt.id))
        .navigationTitle(prompt.kind == "command" ? "命令执行审批" : "回答问题")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("关闭") { dismiss() } }
        .confirmationDialog("允许在电脑上执行此命令？", isPresented: $confirm, titleVisibility: .visible) {
          Button("确认仅本次允许") { Task { await chat.respond(prompt, "accept") } }
          Button("取消", role: .cancel) {}
        }
        .onChange(of: active) { _, valid in if !valid { dismiss() } }
    }
  }
}
