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
  var label: String { fraction > 0 && fraction < 0.01 ? "<1%" : "\(Int(fraction * 100))%" }
  var tint: Color { fraction >= 0.95 ? .red : fraction >= 0.75 ? .orange : .green }
  var cacheHitRate: Double? {
    guard let input, input > 0, let cached, cached >= 0 else { return nil }
    return min(1.0, Double(cached) / Double(input))
  }
  var cacheHitLabel: String? {
    guard let rate = cacheHitRate else { return nil }
    return "\(Int((rate * 100).rounded()))%"
  }
  static func compact(_ count: Int) -> String {
    if count >= 1_000_000 {
      return String(format: "%.2fM", Double(count) / 1_000_000.0)
    }
    if count >= 10_000 {
      return String(format: "%.1fk", Double(count) / 1_000.0)
    }
    if count >= 1_000 {
      return String(format: "%.2fk", Double(count) / 1_000.0)
    }
    return "\(count)"
  }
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
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pulse = false

  private var shouldPulse: Bool {
    !reduceMotion && usage.fraction >= 0.90
  }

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
      .opacity(shouldPulse && pulse ? 0.56 : 1.0)
      .animation(
        shouldPulse
          ? .easeInOut(duration: 0.85).repeatForever(autoreverses: true)
          : .default,
        value: pulse
      )
      .onAppear {
        if shouldPulse { pulse = true }
      }
      .onChange(of: shouldPulse) { _, active in
        pulse = active
      }
      .accessibilityLabel("上下文占用 \(usage.label)")
  }
}

extension Conversation {
  var compactUnavailable: String? {
    if !streaming || denied { return String(localized: "请先连接共享桌面。") }
    if !canCompact { return String(localized: "如需压缩，请在 Modex 网关允许这台设备压缩会话上下文。") }
    if busy || live { return String(localized: "请等待当前任务结束。") }
    guard let latest = turns.last else { return String(localized: "发送第一条消息后可以压缩上下文。") }
    if latest.status == "completed" && latest.items.contains(where: { $0.role == "compaction" }) {
      return String(localized: "上下文已压缩。继续对话后可再次压缩。")
    }
    if compactRequest == current { return String(localized: "压缩请求已提交，请在对话中查看进度。") }
    guard let queue else { return String(localized: "暂时无法确认队列状态。") }
    if queue.more || !queue.items.isEmpty { return String(localized: "请先处理队列中的待发消息。") }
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
  var onNewSession: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var target: String?
  @State private var expanded = false
  @State private var collapsedHeight: CGFloat = 400
  @State private var detent = PresentationDetent.height(400)

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let usage = chat.usage {
            if usage.fraction >= 0.95 {
              warningBanner(
                icon: "exclamationmark.octagon.fill",
                title: String(localized: "上下文即将溢出（\(usage.label)）"),
                detail: String(localized: "继续发送可能触发上下文超限错误，建议立即压缩或开启新会话。"),
                color: .red
              )
            } else if usage.fraction >= 0.75 {
              warningBanner(
                icon: "exclamationmark.triangle.fill",
                title: String(localized: "上下文占用较高（\(usage.label)）"),
                detail: String(localized: "适时压缩上下文有助于保持推理准确度与响应速度。"),
                color: .orange
              )
            }

            VStack(alignment: .leading, spacing: 10) {
              HStack {
                Text("上下文占用").font(.system(size: 15, weight: .bold))
                Spacer()
                if let hitLabel = usage.cacheHitLabel {
                  HStack(spacing: 3) {
                    Image(systemName: "bolt.fill")
                      .font(.system(size: 9.5, weight: .semibold))
                    Text("缓存 \(hitLabel)")
                      .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                  }
                  .foregroundStyle(.teal)
                  .padding(.horizontal, 7)
                  .padding(.vertical, 2.5)
                  .background(Color.teal.opacity(0.12), in: Capsule())
                }
                ContextMeter(usage: usage)
              }
              ProgressView(value: usage.fraction).tint(usage.tint)

              // Compact summary tiles (k/M formatting)
              HStack(spacing: 8) {
                compactTile(String(localized: "当前占用"), ContextUsage.compact(usage.tokens), accent: usage.tint)
                compactTile(String(localized: "窗口上限"), ContextUsage.compact(usage.window), accent: .indigo)
                if let total = usage.total {
                  compactTile(String(localized: "累计消耗"), ContextUsage.compact(total), accent: .blue)
                }
              }

              metric(String(localized: "最近上报 Token"), usage.tokens)
              metric(String(localized: "上下文窗口"), usage.window)
              metric(String(localized: "会话累计用量"), usage.total)

              if usage.input != nil || usage.output != nil {
                Divider()
                DisclosureGroup("最近一次请求明细", isExpanded: $expanded) {
                  VStack(spacing: 10) {
                    metric(String(localized: "输入"), usage.input)
                    if let cached = usage.cached {
                      HStack {
                        Text("其中缓存命中").font(.system(size: 12.5)).foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 6) {
                          if let hitLabel = usage.cacheHitLabel {
                            Text(hitLabel)
                              .font(.system(size: 11, weight: .bold, design: .monospaced))
                              .foregroundStyle(.teal)
                              .padding(.horizontal, 6)
                              .padding(.vertical, 1.5)
                              .background(Color.teal.opacity(0.12), in: Capsule())
                          }
                          Text(ContextUsage.compact(cached))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        }
                      }
                    }
                    metric(String(localized: "输出"), usage.output)
                    metric(String(localized: "其中推理"), usage.reasoning)
                  }.padding(.top, 8)
                }.font(.subheadline.weight(.medium)).accessibilityIdentifier("context.breakdown")
              }
            }.padding(14).background(
              Color(uiColor: .secondarySystemGroupedBackground),
              in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("按 Codex 最近上报的 Token 数估算占用。压缩后可能只提供总数。").font(.footnote).foregroundStyle(
              .secondary)
          } else {
            Label("等待 Codex 上报用量", systemImage: "chart.bar").font(.headline)
            Text("连接期间收到新的用量数据后，这里会显示上下文窗口和最近一次请求的统计。").font(.footnote).foregroundStyle(.secondary)
          }

          if let reason = chat.compactUnavailable {
            Text(reason).font(.footnote).foregroundStyle(.secondary)
          }

          // Action Row: Compact + Companion "开启新会话"
          if chat.canCompact || onNewSession != nil {
            HStack(spacing: 10) {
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

              if let onNewSession {
                Button {
                  UIImpactFeedbackGenerator(style: .light).impactOccurred()
                  dismiss()
                  onNewSession()
                } label: {
                  Label("开启新会话", systemImage: "plus.bubble")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.indigo)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                      Color.indigo.opacity(0.12),
                      in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                      RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.indigo.opacity(0.28), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("context.newSession")
              }
            }
          }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: { height in
            let next = max(300, ceil(height) + 68)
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

  private func warningBanner(icon: String, title: String, detail: String, color: Color) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: icon)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(color)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(color)
        Text(detail)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(12)
    .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(color.opacity(0.28), lineWidth: 0.8)
    )
  }

  private func compactTile(_ title: String, _ value: String, accent: Color) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Text(value)
        .font(.system(size: 14.5, weight: .bold, design: .monospaced))
        .foregroundStyle(accent)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
  }

  @ViewBuilder private func metric(_ title: String, _ value: Int?) -> some View {
    if let value, value >= 0 {
      HStack {
        Text(title).font(.system(size: 12.5)).foregroundStyle(.secondary)
        Spacer()
        Text("\(ContextUsage.compact(value)) (\(value.formatted()))")
          .font(.system(size: 12, weight: .semibold, design: .monospaced))
      }
    }
  }
}
