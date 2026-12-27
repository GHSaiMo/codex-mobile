// Compact diff controls adapted from Multigravity's InteractionCardView.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

private struct ApprovalPatch: Decodable {
  let files: [PatchPreviewFile]
  let version: String
}

struct PatchApprovalSheet: View {
  @ObservedObject var chat: Conversation
  let prompt: ReviewPrompt
  @Environment(\.dismiss) private var dismiss
  @State private var patch: ApprovalPatch?
  @State private var fullFile: PatchPreviewFile?
  @State private var error: String?
  @State private var choice: String?

  private var active: Bool {
    chat.streaming && chat.canReadChanges && chat.live && chat.current == prompt.turn
      && chat.reviews.contains(prompt)
  }
  private var busy: Bool { chat.busy || chat.awaiting.contains(prompt.id) }
  private var title: String {
    switch choice {
    case "accept": return String(localized: "允许在电脑上应用全部改动？")
    case "decline": return String(localized: "拒绝改动并让任务继续？")
    default: return String(localized: "拒绝改动并取消本轮？")
    }
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if let reason = prompt.reason, !reason.isEmpty {
            Text(verbatim: reason).font(.footnote).foregroundStyle(.secondary)
          }
          if let patch {
            Text("待审批 · \(patch.files.count) 个文件").font(.subheadline.weight(.semibold))
            ForEach(patch.files) { file in
              PatchPreviewCard(file: file, initiallyOpen: patch.files.count == 1) {
                fullFile = file
              }
            }
            Text("路径和改动来自电脑上的 Codex。允许后将应用本次请求的全部改动。")
              .font(.footnote).foregroundStyle(.secondary)
            if let message = chat.error { Text(message).font(.footnote).foregroundStyle(.orange) }
          } else if let error {
            Label(error, systemImage: "desktopcomputer").font(.subheadline).foregroundStyle(
              .secondary)
          } else {
            ProgressView("正在核对待审批改动…").frame(maxWidth: .infinity)
          }
        }.padding()
      }
      .safeAreaInset(edge: .bottom) {
        if patch != nil && active {
          HStack {
            Button("拒绝") { choice = "decline" }.buttonStyle(.bordered)
              .accessibilityIdentifier("patch.patchdecline")
            Button("取消本轮", role: .destructive) { choice = "cancel" }.buttonStyle(.bordered)
              .accessibilityIdentifier("patch.patchcancel")
            Spacer()
            if busy {
              ProgressView()
            } else {
              Button("仅本次允许") { choice = "accept" }.buttonStyle(.borderedProminent).tint(.indigo)
                .accessibilityIdentifier("patch.patchaccept")
            }
          }.font(.subheadline).disabled(busy).padding().background(.regularMaterial)
        }
      }
      .navigationTitle("文件改动审批").navigationBarTitleDisplayMode(.inline)
      .presentationDragIndicator(.visible)
      .alert(
        title, isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
        presenting: choice
      ) { value in
        Button(
          value == "accept" ? "确认仅本次允许" : value == "cancel" ? "确认取消本轮" : "确认拒绝",
          role: value == "accept" ? nil : .destructive
        ) {
          guard active, !busy, let patch else { return }
          Task { await chat.respond(prompt, value, patchVersion: patch.version) }
        }.accessibilityIdentifier("patch.patchconfirm")
        Button("返回", role: .cancel) {}
      } message: { value in
        Text(
          value == "accept"
            ? "将写入 \(patch?.files.count ?? 0) 个文件的改动，可能覆盖或删除电脑上的内容。本次确认不会放行后续请求。" : "本次文件改动不会被允许。")
      }
      .onChange(of: active) { _, valid in
        if !valid {
          choice = nil
          fullFile = nil
          patch = nil
          dismiss()
        }
      }
      .task {
        guard active else {
          dismiss()
          return
        }
        do {
          let data = try await API.fetch(
            ApprovalPatch.self, chat.device,
            API.path(
              "changes",
              [
                "thread": chat.chat.id, "turn": prompt.turn, "review": prompt.id,
                "version": prompt.version,
              ]))
          guard active, !Task.isCancelled else { return }
          guard data.version.count == 64, !data.files.isEmpty,
            !data.files.contains(where: \.truncated)
          else { throw LinkFailure.changed }
          patch = data
        } catch {
          if !Task.isCancelled { self.error = String(localized: "无法核对完整补丁，或审批请求已更新。请在电脑上查看。") }
        }
      }
    }
    .sheet(item: $fullFile) { file in DiffViewerSheet(file: file) }
  }
}

private struct PatchPreviewCard: View {
  let file: PatchPreviewFile
  let open: () -> Void
  @State private var expanded: Bool
  init(file: PatchPreviewFile, initiallyOpen: Bool, open: @escaping () -> Void) {
    self.file = file
    self.open = open
    _expanded = State(initialValue: initiallyOpen)
  }
  private var operation: String {
    if file.moveTo != nil { return String(localized: "移动并修改") }
    switch file.kind {
    case "add": return String(localized: "新增")
    case "delete": return String(localized: "删除")
    default: return String(localized: "修改")
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(operation).font(.system(size: 11, weight: .semibold))
          .foregroundStyle(file.kind == "delete" ? Color.red : .indigo)
        Spacer()
        Button(action: open) {
          Label("完整差异", systemImage: "arrow.up.left.and.arrow.down.right")
            .font(.caption).padding(.horizontal, 4).frame(minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(.bordered).controlSize(.small).tint(.indigo).accessibilityIdentifier(
          "review.showfile")
      }
      path(file.name)
      if let dest = file.moveTo {
        Text("移动到").font(.caption2).foregroundStyle(.secondary)
        path(dest)
      }
      Button {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "doc.text.magnifyingglass").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
          Text(expanded ? "收起改动" : "预览改动").font(.system(size: 11.5, weight: .medium))
          if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(.green) }
          if file.deletions > 0 { Text("-\(file.deletions)").foregroundStyle(.red) }
          Spacer()
          Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
        }.font(.system(size: 11, weight: .semibold, design: .monospaced))
          .padding(.horizontal, 10).padding(.vertical, 6)
          .background(
            Color(uiColor: .tertiarySystemFill).opacity(0.75), in: RoundedRectangle(cornerRadius: 8)
          )
      }.buttonStyle(.plain)
      if expanded {
        ScrollView([.horizontal, .vertical], showsIndicators: true) {
          VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(file.diffLines.prefix(40).enumerated()), id: \.offset) { _, line in
              let add = line.type == "INSERT"
              let remove = line.type == "DELETE"
              Text(verbatim: (add ? "+ " : remove ? "- " : "  ") + line.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(add ? Color.green : remove ? .red : .secondary)
                .padding(.horizontal, 8).padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  add ? Color.green.opacity(0.11) : remove ? Color.red.opacity(0.11) : .clear)
            }
          }.padding(.vertical, 6)
        }.frame(height: min(CGFloat(file.diffLines.count) * 17 + 14, 180))
          .background(
            Color(uiColor: .systemBackground).opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
        if file.diffLines.count > 40 {
          Text("仅展示前 40 行，请打开完整差异。").font(.caption2).foregroundStyle(.secondary)
        }
      }
    }.padding(12).background(
      Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12)
    )
    .environment(\.layoutDirection, .leftToRight)
  }
  private func path(_ text: String) -> some View {
    Text(verbatim: text).font(.system(size: 12, weight: .semibold, design: .monospaced))
      .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
  }
}
