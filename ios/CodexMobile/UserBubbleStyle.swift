// Adapted from Multigravity's ThemePreset. See ../Multigravity-LICENSE.txt.
import SwiftUI

enum UserBubbleStyle: String, CaseIterable, Identifiable, Sendable {
  case indigo
  case gray
  case blue
  case iceblue
  case sage
  case teal
  case warm

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .indigo: return String(localized: "经典靛蓝")
    case .gray: return String(localized: "柔和灰")
    case .blue: return String(localized: "沉稳蓝")
    case .iceblue: return String(localized: "雾蓝灰")
    case .sage: return String(localized: "松雾绿")
    case .teal: return String(localized: "深松石")
    case .warm: return String(localized: "暖沙纸")
    }
  }

  private func rawColors(isDark: Bool) -> (
    bg: UIColor, fg: UIColor, border: UIColor?, isLightSurface: Bool
  ) {
    switch self {
    case .indigo:
      return (
        bg: isDark ? UIColor.fromHex("#5E5CE6") : UIColor.fromHex("#5856D6"),
        fg: .white,
        border: nil,
        isLightSurface: false
      )
    case .gray:
      return isDark
        ? (
          UIColor.fromHex("#2C2C2E"), UIColor.fromHex("#F5F5F7"),
          UIColor.white.withAlphaComponent(0.09), false
        )
        : (
          UIColor.fromHex("#E5E5EA"), UIColor.fromHex("#1C1C1E"),
          UIColor.black.withAlphaComponent(0.06), true
        )
    case .blue:
      return isDark
        ? (UIColor.fromHex("#2356C8"), .white, nil, false)
        : (UIColor.fromHex("#2563EB"), .white, nil, false)
    case .iceblue:
      return isDark
        ? (
          UIColor.fromHex("#1E2E44"), UIColor.fromHex("#EAF2FD"),
          UIColor.fromHex("#93C5FD").withAlphaComponent(0.16), false
        )
        : (
          UIColor.fromHex("#DCE9FA"), UIColor.fromHex("#13294B"),
          UIColor.fromHex("#2563EB").withAlphaComponent(0.13), true
        )
    case .sage:
      return isDark
        ? (
          UIColor.fromHex("#1D3C31"), UIColor.fromHex("#E9F5EE"),
          UIColor.fromHex("#86EFAC").withAlphaComponent(0.15), false
        )
        : (
          UIColor.fromHex("#DCEFE3"), UIColor.fromHex("#132B1E"),
          UIColor.fromHex("#15803D").withAlphaComponent(0.12), true
        )
    case .teal:
      return isDark
        ? (
          UIColor.fromHex("#15575C"), .white, UIColor.fromHex("#5EEAD4").withAlphaComponent(0.12),
          false
        )
        : (UIColor.fromHex("#0E7478"), .white, nil, false)
    case .warm:
      return isDark
        ? (
          UIColor.fromHex("#322B23"), UIColor.fromHex("#F5EFE6"),
          UIColor.fromHex("#FDE68A").withAlphaComponent(0.13), false
        )
        : (
          UIColor.fromHex("#EFE8DC"), UIColor.fromHex("#2A221A"),
          UIColor.fromHex("#785A32").withAlphaComponent(0.12), true
        )
    }
  }

  func palette(for colorScheme: ColorScheme) -> UserBubblePalette {
    let raw = rawColors(isDark: colorScheme == .dark)
    return UserBubblePalette(
      background: Color(uiColor: raw.bg), foreground: Color(uiColor: raw.fg),
      borderColor: raw.border.map { Color(uiColor: $0) }, isLightSurface: raw.isLightSurface)
  }
}
struct UserBubblePalette {
  let background, foreground: Color
  let borderColor: Color?
  let isLightSurface: Bool
}

struct UserBubbleSwatchBadge: View {
  let style: UserBubbleStyle
  @Environment(\.colorScheme) private var colorScheme

  init(style: UserBubbleStyle) {
    self.style = style
  }

  var body: some View {
    let p = style.palette(for: colorScheme)
    let fallbackBorder =
      colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10)
    ZStack {
      Capsule(style: .continuous)
        .fill(p.background)
      Capsule(style: .continuous)
        .strokeBorder(p.borderColor ?? fallbackBorder, lineWidth: 0.8)
      Capsule(style: .continuous)
        .fill(p.foreground.opacity(p.isLightSurface ? 0.72 : 0.88))
        .frame(width: 12, height: 2.4)
    }
    .frame(width: 26, height: 17)
    .accessibilityHidden(true)
  }
}
