import SwiftUI

private enum TurnSpeedPermission: EnvironmentKey {
  static let defaultValue = false
}
extension EnvironmentValues {
  var canChooseSpeed: Bool {
    get { self[TurnSpeedPermission.self] }
    set { self[TurnSpeedPermission.self] = newValue }
  }
}

enum SpeedTier: String, Codable, CaseIterable, Identifiable {
  case standard = "default"
  case fast = "priority"
  case ultrafast
  var id: String { rawValue }
  var title: String {
    switch self {
    case .standard: String(localized: "标准")
    case .fast: String(localized: "快速")
    case .ultrafast: String(localized: "超快速")
    }
  }
  var icon: String {
    switch self {
    case .standard: "gauge.with.dots.needle.33percent"
    case .fast: "bolt.fill"
    case .ultrafast: "bolt.double.fill"
    }
  }
}

struct TurnSpeed: Encodable, Equatable {
  let model: String
  let tier: SpeedTier
}

// Explicit only for the next turn. Never serialize an inherited tier or pass
// it to steering, queue or account configuration operations.
struct TurnSpeedMenu: View {
  @ObservedObject var chat: Conversation
  let row: ModelPickerRow
  @State private var pending: TurnSpeed?
  private var inherited: SpeedTier? { chat.settings?.speed.flatMap(SpeedTier.init) }
  private var inheritLabel: String {
    inherited.map { String(localized: "沿用会话 · \($0.title)") } ?? String(localized: "沿用桌面设置")
  }
  private var active: Bool {
    !chat.denied && !chat.busy && chat.streaming && !chat.live
  }
  var body: some View {
    let selected = chat.nextSpeed?.tier
    let dialogTitle = String(localized: "下一轮使用\(pending?.tier.title ?? "")模式？")
    let accessLabel = selected.map { String(localized: "下一轮速度，\($0.title)") } ?? inheritLabel
    Menu {
      menuContent(selected: selected)
    } label: {
      menuLabel(selected: selected)
    }
    .disabled(!active)
    .accessibilityIdentifier("chat.speed")
    .accessibilityLabel(accessLabel)
    .confirmationDialog(
      dialogTitle,
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      titleVisibility: .visible, presenting: pending
    ) { choice in
      Button("仅下一轮使用\(choice.tier.title)") { choose(choice) }
        .accessibilityIdentifier("speed.confirm")
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("加速可能消耗更多套餐额度或点数。发送后自动恢复桌面的速度设置。")
    }
  }

  @ViewBuilder
  private func menuContent(selected: SpeedTier?) -> some View {
    let tiers: [SpeedTier] = [SpeedTier.standard] + row.speeds
    Section("仅下一轮") {
      Button {
        chat.nextSpeed = nil
      } label: {
        Label(inheritLabel, systemImage: selected == nil ? "checkmark" : "desktopcomputer")
      }.accessibilityIdentifier("speed.inherit")
      ForEach(tiers) { tier in
        Button {
          let option = TurnSpeed(model: row.id, tier: tier)
          if tier == .standard { choose(option) } else { pending = option }
        } label: {
          Label(tier.title, systemImage: selected == tier ? "checkmark" : tier.icon)
        }.accessibilityIdentifier("speed." + tier.id)
      }
    }
  }

  private func menuLabel(selected: SpeedTier?) -> some View {
    let title: String = selected?.title ?? inherited?.title ?? String(localized: "速度")
    let icon: String = selected?.icon ?? "speedometer"
    let fgColor: Color = selected == nil ? Color.primary : Color.indigo
    let bgColor: Color =
      selected == nil ? Color(uiColor: .secondarySystemBackground) : Color.indigo.opacity(0.11)
    let strokeColor: Color =
      selected == nil ? Color.secondary.opacity(0.24) : Color.indigo.opacity(0.32)
    return Label(title, systemImage: icon)
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(fgColor)
      .padding(.horizontal, 11).frame(height: 32)
      .background(bgColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .stroke(strokeColor, lineWidth: 0.9)
      )
  }
  private func choose(_ choice: TurnSpeed) {
    guard active, row.id == choice.model,
      choice.tier == .standard || row.speeds.contains(choice.tier)
    else { return }
    chat.nextSpeed = choice
    UISelectionFeedbackGenerator().selectionChanged()
  }
}
