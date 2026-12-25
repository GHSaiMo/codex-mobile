// Context ring and usage card adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ContextUsage: Equatable {
  let tokens, window: Int
  let input, cached, output, reasoning, total: Int?
  init?(_ event: ChatEvent) {
    guard let tokens = event.tokens, tokens >= 0, let window = event.window, window > 0 else {
      return nil
    }
    self.tokens = tokens
    self.window = window
    input = event.input
    cached = event.cached
    output = event.output
    reasoning = event.reasoning
    total = event.total
  }
  var fraction: Double { min(1, Double(tokens) / Double(window)) }
  var label: String { fraction > 0 && fraction < 0.01 ? "<1%" : "\(Int(fraction*100))%" }
  var tint: Color { fraction >= 0.95 ? .red : fraction >= 0.75 ? .orange : .green }
  func ringColor(for scheme: ColorScheme) -> Color {
    if fraction >= 0.90 {
      return scheme == .light ? Color(red: 0.78, green: 0.12, blue: 0.12) : .red
    }
    if fraction >= 0.70 {
      return scheme == .light ? Color(red: 0.76, green: 0.38, blue: 0.0) : .orange
    }
    return scheme == .light ? Color(red: 0.08, green: 0.52, blue: 0.22) : .green
  }
}
struct ContextMeter: View {
  let usage: ContextUsage
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let color = usage.ringColor(for: scheme)
    HStack(spacing: 4) {
      ZStack {
        Circle().stroke(color.opacity(scheme == .light ? 0.26 : 0.22), lineWidth: 2)
        Circle().trim(from: 0, to: usage.fraction).stroke(
          color, style: StrokeStyle(lineWidth: 2, lineCap: .round)
        ).rotationEffect(.degrees(-90))
      }.frame(width: 12, height: 12)
      Text(usage.label).font(.system(size: 10, weight: .bold, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(color)
    }.padding(.horizontal, 6).padding(.vertical, 1.5)
      .background(color.opacity(scheme == .light ? 0.14 : 0.12))
      .overlay(Capsule().stroke(color.opacity(scheme == .light ? 0.42 : 0.35), lineWidth: 0.6))
      .clipShape(Capsule())
      .accessibilityLabel("上下文占用 \(usage.label)")
  }
}

extension Conversation {
  var compactUnavailable: String? {
    if !streaming || denied { return "请先连接共享桌面。" }
    if !canCompact { return "如需压缩，请在 Modex 网关允许这台设备压缩会话上下文。" }
    if busy || live { return "请等待当前任务结束。" }
    guard let latest = turns.last else { return "发送第一条消息后可以压缩上下文。" }
    if latest.status == "completed" && latest.items.contains(where: { $0.role == "compaction" }) {
      return "上下文已压缩。继续对话后可再次压缩。"
    }
    if compactRequest == current { return "压缩请求已提交，请在对话中查看进度。" }
    guard let queue else { return "暂时无法确认队列状态。" }
    if queue.more || !queue.items.isEmpty { return "请先处理队列中的待发消息。" }
    return nil
  }

  func compact(expected: String) async {
    guard expected == current, compactUnavailable == nil else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    busy = true
    error = nil
    compactRequest = expected
    defer { busy = false }
    do {
      let reply = try await API.mutate(
        device, Mutation(kind: "compact", thread: chat.id, turn: expected))
      guard reply.thread == chat.id else { throw LinkFailure.unknown }
    } catch {
      if let failure = error as? LinkFailure, [.changed, .denied, .rejected].contains(failure) {
        compactRequest = nil
      }
      self.error = error.localizedDescription
    }
  }
}

struct ContextSheet: View {
  @ObservedObject var chat: Conversation
  @Environment(\.dismiss) private var dismiss
  @State private var target: String?
  @State private var expanded = false
  @State private var collapsedHeight: CGFloat = 360
  @State private var detent = PresentationDetent.height(360)
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let usage = chat.usage {
            VStack(alignment: .leading, spacing: 10) {
              HStack {
                Text("上下文占用").font(.system(size: 15, weight: .bold))
                Spacer()
                ContextMeter(usage: usage)
              }
              ProgressView(value: usage.fraction).tint(usage.tint)
              metric("最近上报的 Token", usage.tokens)
              metric("上下文窗口", usage.window)
              metric("会话累计用量", usage.total)
              if usage.input != nil || usage.output != nil {
                Divider()
                DisclosureGroup("最近一次请求明细", isExpanded: $expanded) {
                  VStack(spacing: 10) {
                    metric("输入", usage.input)
                    metric("其中缓存命中", usage.cached)
                    metric("输出", usage.output)
                    metric("其中推理", usage.reasoning)
                  }.padding(.top, 8)
                }.font(.subheadline.weight(.medium)).accessibilityIdentifier("context.breakdown")
              }
            }.padding(14).background(
              Color(uiColor: .secondarySystemGroupedBackground),
              in: RoundedRectangle(cornerRadius: 12))
            Text("按 Codex 最近上报的 Token 数估算占用。压缩后可能只提供总数。").font(.footnote).foregroundStyle(
              .secondary)
          } else {
            Label("等待 Codex 上报用量", systemImage: "chart.bar").font(.headline)
            Text("连接期间收到新的用量数据后，这里会显示上下文窗口和最近一次请求的统计。").font(.footnote).foregroundStyle(.secondary)
          }
          if let reason = chat.compactUnavailable {
            Text(reason).font(.footnote).foregroundStyle(.secondary)
          }
          if chat.canCompact {
            let disabled = chat.compactUnavailable != nil
            Button {
              target = chat.current
            } label: {
              Label("一键压缩", systemImage: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(disabled ? Color.secondary : Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                  disabled ? Color(uiColor: .tertiarySystemFill) : Color.orange,
                  in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityIdentifier("context.compact")
          }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: { height in
            let next = max(280, ceil(height) + 68)
            guard !expanded, detent != .large, abs(next - collapsedHeight) > 2 else { return }
            collapsedHeight = next
            detent = .height(next)
          }
      }.background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("上下文详情").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
          "压缩当前会话的上下文？",
          isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
          titleVisibility: .visible, presenting: target
        ) { turn in
          Button("确认压缩") {
            dismiss()
            Task { await chat.compact(expected: turn) }
          }.disabled(turn != chat.current || chat.compactUnavailable != nil)
          Button("取消", role: .cancel) {}
        } message: { _ in
          Text("Codex 会用摘要替代部分模型上下文。电脑和手机后续对话都受影响，可能遗漏细节并消耗用量。")
        }
    }
    .onChange(of: expanded) { _, opened in
      if opened { withAnimation { detent = .large } }
    }
    .presentationDetents([.height(collapsedHeight), .large], selection: $detent)
    .presentationDragIndicator(.visible)
  }
  @ViewBuilder private func metric(_ title: String, _ value: Int?) -> some View {
    if let value, value >= 0 {
      HStack {
        Text(title).font(.system(size: 12.5)).foregroundStyle(.secondary)
        Spacer()
        Text(value.formatted()).font(.system(size: 12.5, weight: .semibold, design: .monospaced))
      }
    }
  }
}
