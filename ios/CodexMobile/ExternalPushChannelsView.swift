// Adapted from Multigravity's ExternalPushChannel, APIClient+PushChannels,
// ExternalPushChannelsView, and ExternalPushChannelEditorSheet. See ../Multigravity-LICENSE.txt.
import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - Lightweight Wrapping Flow Layout

struct ModexFlowLayout: Layout {
  var horizontalSpacing: CGFloat = 6
  var verticalSpacing: CGFloat = 6

  private struct Row {
    var elements: [(subview: LayoutSubview, size: CGSize, x: CGFloat)]
    var y: CGFloat
    var height: CGFloat
  }

  private func compute(proposal: ProposedViewSize, subviews: Subviews) -> (CGSize, [Row]) {
    let maxWidth = proposal.width ?? .infinity
    var rows: [Row] = []
    var current: [(subview: LayoutSubview, size: CGSize, x: CGFloat)] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    var widest: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
      if x + size.width > maxWidth + 0.5 && x > 0 {
        rows.append(Row(elements: current, y: y, height: lineHeight))
        current = []
        x = 0
        y += lineHeight + verticalSpacing
        lineHeight = 0
      }
      current.append((subview: subview, size: size, x: x))
      lineHeight = max(lineHeight, size.height)
      x += size.width + horizontalSpacing
      widest = max(widest, x - horizontalSpacing)
    }

    if !current.isEmpty {
      rows.append(Row(elements: current, y: y, height: lineHeight))
      y += lineHeight
    }

    return (CGSize(width: min(widest, maxWidth), height: y), rows)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    compute(proposal: proposal, subviews: subviews).0
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let (_, rows) = compute(
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
      subviews: subviews
    )
    for row in rows {
      let rowY = bounds.minY + row.y
      for item in row.elements {
        let px = bounds.minX + item.x
        let py = rowY + (row.height - item.size.height) / 2
        item.subview.place(at: CGPoint(x: px, y: py), proposal: ProposedViewSize(item.size))
      }
    }
  }
}

// MARK: - Provider, Event, ClickMode, Language & Badge Models

enum ExternalPushChannelType: String, CaseIterable, Identifiable, Codable, Sendable {
  case bark, feishu, dingtalk, telegram, discord, slack, webhook

  var id: String { rawValue }

  var avatarText: String {
    switch self {
    case .bark: return "B"
    case .feishu:
      switch Self.currentAvatarScript {
      case .zhHans: return "飞"
      case .zhHant: return "飛"
      case .latin: return "FS"
      }
    case .dingtalk:
      switch Self.currentAvatarScript {
      case .zhHans: return "钉"
      case .zhHant: return "釘"
      case .latin: return "DT"
      }
    case .telegram: return "TG"
    case .discord: return "DC"
    case .slack: return "SL"
    case .webhook: return "WH"
    }
  }

  /// Strict zero-magenta semantic palette (Indigo / Blue / Sky / Emerald / Red / Slate).
  var avatarColor: Color {
    switch self {
    case .bark: return Color(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0)
    case .feishu: return .blue
    case .dingtalk: return Color(red: 2.0 / 255.0, green: 132.0 / 255.0, blue: 199.0 / 255.0)
    case .telegram: return Color(red: 0.0 / 255.0, green: 136.0 / 255.0, blue: 204.0 / 255.0)
    case .discord: return .indigo
    case .slack: return Color(red: 16.0 / 255.0, green: 163.0 / 255.0, blue: 127.0 / 255.0)
    case .webhook: return Color(red: 71.0 / 255.0, green: 85.0 / 255.0, blue: 105.0 / 255.0)
    }
  }

  private enum AvatarScript { case zhHans, zhHant, latin }

  private static var currentAvatarScript: AvatarScript {
    let primary =
      (Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en")
      .replacingOccurrences(of: "_", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if primary.hasPrefix("zh-hant")
      || primary.contains("-hant")
      || primary.hasPrefix("zh-tw")
      || primary.hasPrefix("zh-hk")
      || primary.hasPrefix("zh-mo")
    {
      return .zhHant
    }
    if primary == "zh" || primary.hasPrefix("zh-") {
      return .zhHans
    }
    return .latin
  }

  static var isSimplifiedChineseLocale: Bool {
    currentAvatarScript == .zhHans
  }

  static func defaultType(isSimplifiedChinese: Bool = isSimplifiedChineseLocale)
    -> ExternalPushChannelType
  {
    isSimplifiedChinese ? .bark : .telegram
  }

  var displayName: String {
    switch self {
    case .bark: return "Bark"
    case .feishu: return String(localized: "飞书")
    case .dingtalk: return String(localized: "钉钉")
    case .telegram: return "Telegram"
    case .discord: return "Discord"
    case .slack: return "Slack"
    case .webhook: return String(localized: "通用 Webhook")
    }
  }

  var compactLabel: String {
    switch self {
    case .bark: return "Bark"
    case .feishu: return String(localized: "飞书")
    case .dingtalk: return String(localized: "钉钉")
    case .telegram: return "Telegram"
    case .discord: return "Discord"
    case .slack: return "Slack"
    case .webhook: return "Webhook"
    }
  }

  var defaultName: String { displayName }

  var urlPlaceholder: String {
    switch self {
    case .bark: return "https://api.day.app/your_device_key"
    case .feishu: return "https://open.feishu.cn/open-apis/bot/v2/hook/..."
    case .dingtalk: return "https://oapi.dingtalk.com/robot/send?access_token=..."
    case .telegram: return ""
    case .discord: return "https://discord.com/api/webhooks/..."
    case .slack: return "https://hooks.slack.com/services/..."
    case .webhook: return "https://example.com/webhook"
    }
  }

  var secretFieldLabel: String {
    switch self {
    case .bark: return String(localized: "加密密钥")
    case .feishu, .dingtalk: return String(localized: "加签密钥")
    case .telegram: return "Bot Token"
    case .discord, .slack: return ""
    case .webhook: return String(localized: "签名密钥")
    }
  }

  var usesSigningSecret: Bool {
    self == .feishu || self == .dingtalk || self == .webhook
  }

  static func normalized(_ raw: String?) -> ExternalPushChannelType {
    let key = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return ExternalPushChannelType(rawValue: key) ?? defaultType()
  }
}

enum ExternalPushEventKey: String, CaseIterable, Identifiable, Codable, Sendable {
  case approval
  case question
  case completed
  case error

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .approval: return String(localized: "等待审批")
    case .question: return String(localized: "等待回答")
    case .completed: return String(localized: "任务完成")
    case .error: return String(localized: "任务异常")
    }
  }

  static func parseFlexible(_ raw: String) -> ExternalPushEventKey? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "approval", "action", "proceed":
      return .approval
    case "question":
      return .question
    case "completed", "complete":
      return .completed
    case "error", "stall":
      return .error
    default:
      return nil
    }
  }
}

enum ExternalPushClickMode: String, CaseIterable, Identifiable, Codable, Sendable {
  case auto, app, web, none

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .auto: return String(localized: "自动适配")
    case .app: return String(localized: "原生 App (codexmobile://)")
    case .web: return String(localized: "Web 控制台")
    case .none: return String(localized: "不跳转")
    }
  }

  static func normalized(_ raw: String?) -> ExternalPushClickMode {
    let key = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return ExternalPushClickMode(rawValue: key) ?? .auto
  }
}

struct ExternalPushLanguageOption: Identifiable, Hashable, Sendable {
  let code: String
  let nativeName: String
  var id: String { code }

  private static let rawLangPairs: [(String, String)] = [
    ("zh", "简体中文"), ("zh-Hant", "繁體中文"), ("en", "English"), ("ja", "日本語"),
    ("ko", "한국어"), ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"),
    ("pt-BR", "Português"), ("ru", "Русский"), ("it", "Italiano"),
  ]
  private static let allowedCodes: Set<String> = Set([""] + rawLangPairs.map(\.0))

  static var allOptions: [ExternalPushLanguageOption] {
    [ExternalPushLanguageOption(code: "", nativeName: String(localized: "跟随网关默认"))]
      + rawLangPairs.map { ExternalPushLanguageOption(code: $0.0, nativeName: $0.1) }
  }

  static func normalizeCode(_ raw: String?) -> String {
    let cleaned = (raw ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "_", with: "-")
    if cleaned.isEmpty { return "" }
    let lower = cleaned.lowercased()
    if lower == "zh-cn" || lower == "zh-hans" || lower == "zh" { return "zh" }
    if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" {
      return "zh-Hant"
    }
    if lower == "pt-br" || lower == "pt" { return "pt-BR" }
    if allowedCodes.contains(cleaned) { return cleaned }
    return allowedCodes.contains(lower) ? lower : ""
  }
}

enum ExternalPushBadgeTone: String, Equatable, Hashable, Sendable {
  case env, e2ee, recall, signed, web

  var foregroundColor: Color {
    switch self {
    case .env: return .orange
    case .e2ee: return .green
    case .recall: return .blue
    case .signed, .web: return .secondary
    }
  }

  var backgroundColor: Color {
    switch self {
    case .env: return Color.orange.opacity(0.15)
    case .e2ee: return Color.green.opacity(0.15)
    case .recall: return Color.blue.opacity(0.14)
    case .signed, .web: return Color(uiColor: .tertiarySystemFill)
    }
  }
}

struct ExternalPushBadge: Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let text: String
  let tone: ExternalPushBadgeTone
}

// MARK: - Gateway Masked Channel Model

struct ExternalPushChannel: Identifiable, Codable, Equatable, Sendable {
  let id: String
  let type: String
  let name: String
  var enabled: Bool
  let source: String
  let lang: String
  let events: [String]
  let urlMasked: String
  let hasURL: Bool
  let hasSecret: Bool
  let hasBotToken: Bool
  let chatID: String
  let hasEncryptionKey: Bool
  let group: String
  let iconURL: String
  let autoRecall: Bool
  let clickMode: String
  let webBaseURL: String

  enum CodingKeys: String, CodingKey {
    case id, type, name, enabled, source, lang, events, group
    case urlMasked = "url_masked"
    case hasURL = "has_url"
    case hasSecret = "has_secret"
    case hasBotToken = "has_bot_token"
    case chatID = "chat_id"
    case hasEncryptionKey = "has_encryption_key"
    case iconURL = "icon_url"
    case autoRecall = "auto_recall"
    case clickMode = "click_mode"
    case webBaseURL = "web_base_url"
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
    type = try c.decodeIfPresent(String.self, forKey: .type) ?? "bark"
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    source = try c.decodeIfPresent(String.self, forKey: .source) ?? "store"
    lang = try c.decodeIfPresent(String.self, forKey: .lang) ?? ""
    events = try c.decodeIfPresent([String].self, forKey: .events) ?? []
    urlMasked = try c.decodeIfPresent(String.self, forKey: .urlMasked) ?? ""
    hasURL = try c.decodeIfPresent(Bool.self, forKey: .hasURL) ?? false
    hasSecret = try c.decodeIfPresent(Bool.self, forKey: .hasSecret) ?? false
    hasBotToken = try c.decodeIfPresent(Bool.self, forKey: .hasBotToken) ?? false
    chatID = try c.decodeIfPresent(String.self, forKey: .chatID) ?? ""
    hasEncryptionKey = try c.decodeIfPresent(Bool.self, forKey: .hasEncryptionKey) ?? false
    group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
    iconURL = try c.decodeIfPresent(String.self, forKey: .iconURL) ?? ""
    autoRecall = try c.decodeIfPresent(Bool.self, forKey: .autoRecall) ?? true
    clickMode = try c.decodeIfPresent(String.self, forKey: .clickMode) ?? "auto"
    webBaseURL = try c.decodeIfPresent(String.self, forKey: .webBaseURL) ?? ""
  }

  var channelType: ExternalPushChannelType { ExternalPushChannelType.normalized(type) }
  var isEnvReadOnly: Bool {
    source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "env"
  }
  var resolvedClickMode: ExternalPushClickMode { ExternalPushClickMode.normalized(clickMode) }

  var displayName: String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? channelType.displayName : trimmed
  }

  var badges: [ExternalPushBadge] {
    var out: [ExternalPushBadge] = []
    if isEnvReadOnly {
      out.append(ExternalPushBadge(id: "env", text: String(localized: "环境变量"), tone: .env))
    }
    if channelType == .bark {
      if hasEncryptionKey {
        out.append(ExternalPushBadge(id: "e2ee", text: "E2EE", tone: .e2ee))
      }
      if autoRecall {
        out.append(ExternalPushBadge(id: "recall", text: String(localized: "自动撤回"), tone: .recall))
      }
    } else if channelType.usesSigningSecret && hasSecret {
      out.append(ExternalPushBadge(id: "signed", text: String(localized: "已加签"), tone: .signed))
    }
    if !webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || (channelType == .bark && resolvedClickMode == .web)
    {
      out.append(ExternalPushBadge(id: "web", text: String(localized: "Web 跳转"), tone: .web))
    }
    return out
  }

  var summaryLine: String {
    var parts: [String] = []
    if channelType == .telegram {
      let trimmedChat = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
      parts.append(trimmedChat.isEmpty ? "Telegram" : "chat: \(trimmedChat)")
    } else {
      let masked = urlMasked.trimmingCharacters(in: .whitespacesAndNewlines)
      if !masked.isEmpty {
        parts.append(
          masked.lowercased().hasPrefix("https://") ? String(masked.dropFirst(8)) : masked)
      }
    }
    let selected = ExternalPushValidator.normalizeSelectedEvents(events)
    if events.isEmpty || selected.count == ExternalPushEventKey.allCases.count {
      parts.append(String(localized: "全部事件"))
    } else {
      parts.append(selected.map(\.displayName).joined(separator: " · "))
    }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  func withEnabled(_ newEnabled: Bool) -> ExternalPushChannel {
    var copy = self
    copy.enabled = newEnabled
    return copy
  }
}

// MARK: - Validators & Draft State Machine

enum ExternalPushValidator {
  private static let bareBarkKeyForbidden = CharacterSet.whitespacesAndNewlines
    .union(CharacterSet(charactersIn: "/?#:"))
  private static let telegramTokenForbidden = CharacterSet.whitespacesAndNewlines
    .union(CharacterSet(charactersIn: "/?#"))

  static func isValidHttpURL(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty, s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
      let comps = URLComponents(string: s),
      let scheme = comps.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
      let host = comps.host, !host.isEmpty,
      comps.user == nil, comps.password == nil
    else {
      return false
    }
    return true
  }

  static func isValidBarkTarget(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return false }
    if !s.contains("://") {
      let parts = s.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      return !parts.isEmpty
        && parts.allSatisfy { $0.rangeOfCharacter(from: bareBarkKeyForbidden) == nil }
    }
    if s.contains(",") {
      let parts = s.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      if parts.count > 1 && parts[1].contains("://") {
        return parts.allSatisfy { isValidHttpURL($0) }
      }
    }
    return isValidHttpURL(s)
  }

  static func isValidTelegramBotToken(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return !s.isEmpty && s.rangeOfCharacter(from: telegramTokenForbidden) == nil
  }

  static func normalizeSelectedEvents(_ raw: [String]) -> [ExternalPushEventKey] {
    guard !raw.isEmpty else { return ExternalPushEventKey.allCases }
    let set = Set(raw.compactMap { ExternalPushEventKey.parseFlexible($0) })
    return set.isEmpty
      ? ExternalPushEventKey.allCases : ExternalPushEventKey.allCases.filter { set.contains($0) }
  }

  static func toggleEventSelection(
    current: [ExternalPushEventKey],
    toggling key: ExternalPushEventKey
  ) -> [ExternalPushEventKey] {
    var set = Set(current.isEmpty ? ExternalPushEventKey.allCases : current)
    if set.contains(key) {
      if set.count > 1 { set.remove(key) }
    } else {
      set.insert(key)
    }
    return ExternalPushEventKey.allCases.filter { set.contains($0) }
  }

  static func eventsPayload(from selected: [ExternalPushEventKey]) -> [String] {
    let normalized = ExternalPushEventKey.allCases.filter { selected.contains($0) }
    return (normalized.isEmpty || normalized.count == ExternalPushEventKey.allCases.count)
      ? [] : normalized.map(\.rawValue)
  }

  static func buildTogglePayload(enabled: Bool) -> [String: Bool] {
    ["enabled": enabled]
  }
}

struct ExternalPushChannelDraft: Equatable, Sendable {
  let existingChannel: ExternalPushChannel?
  var type: ExternalPushChannelType = ExternalPushChannelType.defaultType()
  var name: String = ""
  var enabled: Bool = true
  var lang: String = ""
  var selectedEvents: [ExternalPushEventKey] = ExternalPushEventKey.allCases
  var url: String = ""
  var secret: String = ""
  var clearSecret: Bool = false
  var botToken: String = ""
  var clearBotToken: Bool = false
  var chatID: String = ""
  var encryptionKey: String = ""
  var clearEncryptionKey: Bool = false
  var group: String = "Modex"
  var iconURL: String = ""
  var autoRecall: Bool = true
  var clickMode: ExternalPushClickMode = .auto
  var webBaseURL: String = ""

  init(
    existingChannel: ExternalPushChannel? = nil,
    defaultType: ExternalPushChannelType = ExternalPushChannelType.defaultType()
  ) {
    self.existingChannel = existingChannel
    if let ch = existingChannel {
      type = ch.channelType
      name = ch.name
      enabled = ch.enabled
      lang = ExternalPushLanguageOption.normalizeCode(ch.lang)
      selectedEvents = ExternalPushValidator.normalizeSelectedEvents(ch.events)
      chatID = ch.chatID
      group = ch.group
      iconURL = ch.iconURL
      autoRecall = ch.autoRecall
      clickMode = ch.resolvedClickMode
      webBaseURL = ch.webBaseURL
    } else {
      type = defaultType
      group = defaultType == .bark ? "Modex" : ""
    }
  }

  var isEditing: Bool { existingChannel != nil }
  var isEnvReadOnly: Bool { existingChannel?.isEnvReadOnly == true }
  var isSameTypeEdit: Bool { existingChannel.map { !$0.id.isEmpty && $0.channelType == type } ?? false }
  var hasStoredURL: Bool { isSameTypeEdit && existingChannel?.hasURL == true }
  var hasStoredSecret: Bool { isSameTypeEdit && existingChannel?.hasSecret == true }
  var hasStoredBotToken: Bool { isSameTypeEdit && existingChannel?.hasBotToken == true }
  var hasStoredEncryptionKey: Bool { isSameTypeEdit && existingChannel?.hasEncryptionKey == true }

  var isURLModified: Bool {
    isSameTypeEdit && type != .telegram && !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var shouldShowURLChangedSecretWarning: Bool {
    guard isURLModified else { return false }
    if type == .bark {
      return hasStoredEncryptionKey
        && encryptionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && !clearEncryptionKey
    }
    return type.usesSigningSecret
      && hasStoredSecret
      && secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !clearSecret
  }

  mutating func switchType(to newType: ExternalPushChannelType) {
    guard newType != type, !isEnvReadOnly else { return }
    type = newType
    url = ""
    secret = ""
    clearSecret = false
    botToken = ""
    clearBotToken = false
    chatID = ""
    encryptionKey = ""
    clearEncryptionKey = false
    if newType == .bark && group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      group = "Modex"
    }
  }

  mutating func toggleEvent(_ key: ExternalPushEventKey) {
    guard !isEnvReadOnly else { return }
    selectedEvents = ExternalPushValidator.toggleEventSelection(
      current: selectedEvents, toggling: key)
  }

  func validate() -> String? {
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return String(localized: "请填写渠道名称")
    }
    if type == .telegram {
      let trimmedChat = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedToken = botToken.trimmingCharacters(in: .whitespacesAndNewlines)
      let hasToken = hasStoredBotToken && !clearBotToken
      if trimmedChat.isEmpty || (trimmedToken.isEmpty && !hasToken) {
        return String(localized: "请填写 Bot Token 与 Chat ID")
      }
      if !trimmedToken.isEmpty && !ExternalPushValidator.isValidTelegramBotToken(trimmedToken) {
        return String(localized: "Bot Token 格式无效")
      }
    } else {
      let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
      let valid =
        (type == .bark)
        ? ExternalPushValidator.isValidBarkTarget(trimmedURL)
        : ExternalPushValidator.isValidHttpURL(trimmedURL)
      if (trimmedURL.isEmpty && !hasStoredURL) || (!trimmedURL.isEmpty && !valid) {
        return String(localized: "请填写有效的推送地址")
      }
    }
    let trimmedWebBase = webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedWebBase.isEmpty && !ExternalPushValidator.isValidHttpURL(trimmedWebBase) {
      return String(localized: "Web 基址须为有效的 http(s) 地址")
    }
    if type == .bark {
      let trimmedEncKey = encryptionKey.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedEncKey.isEmpty && trimmedEncKey.utf8.count != 32 {
        return String(localized: "Bark 加密密钥须为 32 字节（AES-256-GCM）")
      }
      let trimmedIcon = iconURL.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedIcon.isEmpty && !ExternalPushValidator.isValidHttpURL(trimmedIcon) {
        return String(localized: "自定义图标地址须为有效的 http(s) 地址")
      }
    }
    return nil
  }

  func buildRequestDictionary(includeID: Bool) -> [String: Any] {
    var payload: [String: Any] = [
      "type": type.rawValue,
      "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
      "enabled": enabled,
      "lang": ExternalPushLanguageOption.normalizeCode(lang),
      "events": ExternalPushValidator.eventsPayload(from: selectedEvents),
      "web_base_url": webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
    ]
    if includeID, let id = existingChannel?.id, !id.isEmpty { payload["id"] = id }
    switch type {
    case .bark:
      let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedURL.isEmpty { payload["url"] = trimmedURL }
      applySecret(
        &payload, valueKey: "encryption_key", clearKey: "clear_encryption_key",
        rawValue: encryptionKey, clearFlag: clearEncryptionKey)
      payload["group"] = group.trimmingCharacters(in: .whitespacesAndNewlines)
      payload["icon_url"] = iconURL.trimmingCharacters(in: .whitespacesAndNewlines)
      payload["auto_recall"] = autoRecall
      payload["click_mode"] = clickMode.rawValue
    case .telegram:
      payload["chat_id"] = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
      applySecret(
        &payload, valueKey: "bot_token", clearKey: "clear_bot_token",
        rawValue: botToken, clearFlag: clearBotToken)
    case .feishu, .dingtalk, .webhook:
      let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedURL.isEmpty { payload["url"] = trimmedURL }
      applySecret(
        &payload, valueKey: "secret", clearKey: "clear_secret",
        rawValue: secret, clearFlag: clearSecret)
    case .discord, .slack:
      let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedURL.isEmpty { payload["url"] = trimmedURL }
    }
    return payload
  }

  private func applySecret(
    _ payload: inout [String: Any],
    valueKey: String,
    clearKey: String,
    rawValue: String,
    clearFlag: Bool
  ) {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      payload[valueKey] = trimmed
      payload[clearKey] = false
    } else if clearFlag {
      payload[clearKey] = true
    }
  }
}

// MARK: - Store & REST Client (/v1/push/channels*)

private struct PushChannelsListEnvelope: Decodable {
  let channels: [ExternalPushChannel]
  enum CodingKeys: String, CodingKey { case channels }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    channels = try c.decodeIfPresent([ExternalPushChannel].self, forKey: .channels) ?? []
  }
}

private struct PushChannelSingleEnvelope: Decodable {
  let channel: ExternalPushChannel
}

private struct PushChannelActionError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

@MainActor
@Observable
final class ModexExternalPushChannelsStore {
  static let shared = ModexExternalPushChannelsStore()

  private(set) var channels: [ExternalPushChannel] = []
  private(set) var isSupported: Bool = true
  private(set) var isLoading: Bool = false
  private(set) var hasLoadedOnce: Bool = false
  private(set) var lastError: String? = nil

  @ObservationIgnored private var loadedDeviceID: String? = nil

  private init() {}

  var enabledCount: Int { channels.filter(\.enabled).count }
  var totalCount: Int { channels.count }

  var entrySummary: String {
    if !isSupported { return String(localized: "需升级网关") }
    if !hasLoadedOnce && channels.isEmpty { return "" }
    if channels.isEmpty { return String(localized: "未配置") }
    return String(localized: "已启用 \(enabledCount)/\(totalCount)")
  }

  var headerBadgeText: String {
    channels.isEmpty ? "" : String(localized: "已启用 \(enabledCount) / \(totalCount)")
  }

  func hasEnabledChannel(
    for event: ModexNotificationManager.NotificationEvent, deviceID: String
  ) -> Bool {
    guard loadedDeviceID == deviceID else { return false }
    guard let key = ExternalPushEventKey(rawValue: event.rawValue) else { return false }
    return channels.contains { ch in
      guard ch.enabled else { return false }
      if ch.events.isEmpty { return true }
      return ExternalPushValidator.normalizeSelectedEvents(ch.events).contains(key)
    }
  }

  func clearError() { lastError = nil }

  func refreshIfNeeded(for device: Device) async {
    if !hasLoadedOnce || loadedDeviceID != device.id {
      await fetchChannels(for: device)
    }
  }

  func fetchChannels(for device: Device) async {
    if loadedDeviceID != device.id {
      channels = []
      isSupported = true
      hasLoadedOnce = false
      lastError = nil
    }
    isLoading = true
    defer { isLoading = false }

    do {
      let data = try await API.request(device, path: "push/channels", method: "GET")
      let decoded = try JSONDecoder().decode(PushChannelsListEnvelope.self, from: data)
      channels = decoded.channels
      isSupported = true
      hasLoadedOnce = true
      loadedDeviceID = device.id
      lastError = nil
    } catch LinkFailure.rejected, LinkFailure.denied {
      isSupported = false
      channels = []
      hasLoadedOnce = true
      loadedDeviceID = device.id
      lastError = nil
    } catch {
      lastError = Self.friendlyError(error, fallback: String(localized: "推送渠道同步失败"))
    }
  }

  @discardableResult
  func toggleChannel(_ channel: ExternalPushChannel, enabled: Bool, for device: Device) async
    -> Bool
  {
    guard let idx = channels.firstIndex(where: { $0.id == channel.id }) else { return false }
    let previous = channels[idx]
    channels[idx] = previous.withEnabled(enabled)
    lastError = nil

    guard let body = try? JSONSerialization.data(
      withJSONObject: ExternalPushValidator.buildTogglePayload(enabled: enabled))
    else { return false }

    do {
      let path = "push/channels/\(Self.encodePathSegment(channel.id))"
      let data = try await API.request(device, path: path, method: "PUT", body: body)
      if let decoded = try? JSONDecoder().decode(PushChannelSingleEnvelope.self, from: data) {
        replaceChannel(decoded.channel)
      }
      lastError = nil
      return true
    } catch {
      replaceChannel(previous)
      lastError = Self.friendlyError(error, fallback: String(localized: "更新渠道开关失败"))
      return false
    }
  }

  func createChannel(draft: ExternalPushChannelDraft, for device: Device) async
    -> Result<ExternalPushChannel, Error>
  {
    guard
      let body = try? JSONSerialization.data(
        withJSONObject: draft.buildRequestDictionary(includeID: false))
    else {
      return .failure(PushChannelActionError(message: String(localized: "请求编码失败")))
    }
    do {
      let data = try await API.request(device, path: "push/channels", method: "POST", body: body)
      let decoded = try JSONDecoder().decode(PushChannelSingleEnvelope.self, from: data)
      channels.append(decoded.channel)
      isSupported = true
      hasLoadedOnce = true
      loadedDeviceID = device.id
      lastError = nil
      return .success(decoded.channel)
    } catch {
      let msg = Self.friendlyError(
        error, fallback: String(localized: "保存渠道失败，请检查地址与密钥格式"))
      return .failure(PushChannelActionError(message: msg))
    }
  }

  func updateChannel(id: String, draft: ExternalPushChannelDraft, for device: Device) async
    -> Result<ExternalPushChannel, Error>
  {
    guard
      let body = try? JSONSerialization.data(
        withJSONObject: draft.buildRequestDictionary(includeID: false))
    else {
      return .failure(PushChannelActionError(message: String(localized: "请求编码失败")))
    }
    do {
      let path = "push/channels/\(Self.encodePathSegment(id))"
      let data = try await API.request(device, path: path, method: "PUT", body: body)
      let decoded = try JSONDecoder().decode(PushChannelSingleEnvelope.self, from: data)
      replaceChannel(decoded.channel)
      lastError = nil
      return .success(decoded.channel)
    } catch {
      let msg = Self.friendlyError(
        error, fallback: String(localized: "保存渠道失败，请检查地址与密钥格式"))
      return .failure(PushChannelActionError(message: msg))
    }
  }

  func deleteChannel(id: String, for device: Device) async -> Result<Void, Error> {
    do {
      let path = "push/channels/\(Self.encodePathSegment(id))"
      _ = try await API.request(device, path: path, method: "DELETE")
      channels.removeAll { $0.id == id }
      lastError = nil
      return .success(())
    } catch {
      let msg = Self.friendlyError(error, fallback: String(localized: "删除渠道失败"))
      return .failure(PushChannelActionError(message: msg))
    }
  }

  func testSavedChannel(id: String, for device: Device) async -> Result<Void, Error> {
    do {
      let path = "push/channels/\(Self.encodePathSegment(id))/test"
      _ = try await API.request(
        device, path: path, method: "POST", body: Data("{}".utf8), timeout: 20)
      lastError = nil
      return .success(())
    } catch {
      let msg = Self.friendlyError(
        error, fallback: String(localized: "测试推送发送失败，请检查目标地址、网络连通性与密钥配置"))
      return .failure(PushChannelActionError(message: msg))
    }
  }

  func testDraftChannel(draft: ExternalPushChannelDraft, for device: Device) async
    -> Result<Void, Error>
  {
    if draft.isEnvReadOnly, let id = draft.existingChannel?.id, !id.isEmpty {
      return await testSavedChannel(id: id, for: device)
    }
    guard
      let body = try? JSONSerialization.data(
        withJSONObject: draft.buildRequestDictionary(includeID: true))
    else {
      return .failure(PushChannelActionError(message: String(localized: "请求编码失败")))
    }
    do {
      _ = try await API.request(
        device, path: "push/channels/test", method: "POST", body: body, timeout: 20)
      lastError = nil
      return .success(())
    } catch {
      let msg = Self.friendlyError(
        error, fallback: String(localized: "测试推送发送失败，请检查目标地址、网络连通性与密钥配置"))
      return .failure(PushChannelActionError(message: msg))
    }
  }

  private func replaceChannel(_ updated: ExternalPushChannel) {
    if let idx = channels.firstIndex(where: { $0.id == updated.id }) {
      channels[idx] = updated
    } else {
      channels.append(updated)
    }
  }

  private static func encodePathSegment(_ raw: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/")
    return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
  }

  private static func friendlyError(_ error: Error, fallback: String) -> String {
    if case LinkFailure.rejected = error {
      return fallback
    }
    if case LinkFailure.denied = error {
      return String(localized: "暂时无法修改外部推送渠道，请更新电脑端 Modex 网关后重试。")
    }
    return error.localizedDescription
  }
}

// MARK: - L2/L3 External Push Channels List View

struct ExternalPushChannelsView: View {
  let device: Device

  private enum EditorTarget: Identifiable {
    case create
    case edit(ExternalPushChannel)

    var id: String {
      switch self {
      case .create: return "create"
      case .edit(let ch): return "edit:\(ch.id)"
      }
    }
  }

  private enum InlineTestState: Equatable {
    case idle
    case testing
    case delivered
    case failed
  }

  private struct StatusBanner: Equatable {
    let message: String
    let isError: Bool
  }

  @State private var store = ModexExternalPushChannelsStore.shared
  @State private var pushManager = ModexNotificationManager.shared
  @State private var editorTarget: EditorTarget? = nil
  @State private var inlineTestStates: [String: InlineTestState] = [:]
  @State private var inlineTestTimers: [String: Task<Void, Never>] = [:]
  @State private var togglingChannelIDs: Set<String> = []
  @State private var statusBanner: StatusBanner? = nil
  @State private var bannerTimer: Task<Void, Never>? = nil

  var body: some View {
    Form {
      if !store.isSupported {
        legacyGatewaySection
      } else if store.channels.isEmpty {
        emptyStateSection
      } else {
        configuredChannelsSection
      }

      if store.isSupported && !store.channels.isEmpty {
        appAutoMuteSection
        addChannelActionSection
      }
    }
    .navigationTitle("外部推送渠道")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          editorTarget = .create
        } label: {
          Image(systemName: "plus")
        }
        .disabled(!store.isSupported)
        .accessibilityLabel("添加外部推送渠道")
      }
    }
    .safeAreaInset(edge: .bottom) {
      bottomBannerOverlay
    }
    .refreshable {
      await refreshAll()
    }
    .task(id: device.id) {
      await refreshAll()
    }
    .onDisappear {
      cancelAllTimers()
    }
    .sheet(item: $editorTarget) { target in
      switch target {
      case .create:
        ExternalPushChannelEditorSheet(device: device, existingChannel: nil) { message in
          showBanner(message, isError: false)
        }
      case .edit(let channel):
        ExternalPushChannelEditorSheet(device: device, existingChannel: channel) { message in
          showBanner(message, isError: false)
        }
      }
    }
  }

  // MARK: - Sections

  private var legacyGatewaySection: some View {
    Section {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.title3)
            .foregroundStyle(.orange)
          Text("需升级网关")
            .font(.headline)
        }
        Text("当前连接的电脑端网关版本暂不支持外部推送渠道管理，请升级 cmgateway 后重试。")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await refreshAll() }
        } label: {
          HStack(spacing: 6) {
            if store.isLoading {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "arrow.clockwise")
            }
            Text("重试")
          }
          .font(.subheadline.weight(.medium))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .tint(.orange)
        .disabled(store.isLoading)
      }
      .padding(.vertical, 6)
    }
  }

  private var emptyStateSection: some View {
    Section {
      if store.isLoading && !store.hasLoadedOnce {
        HStack(spacing: 10) {
          ProgressView()
          Text("正在加载推送渠道…")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 20)
      } else {
        VStack(spacing: 12) {
          ZStack {
            Circle()
              .fill(Color.indigo.opacity(0.12))
              .frame(width: 48, height: 48)
            Image(systemName: "bell.badge.fill")
              .font(.title3)
              .foregroundStyle(.indigo)
          }
          Text("暂未配置外部推送渠道")
            .font(.headline)
          Text("支持 Bark、飞书、钉钉、Telegram、Discord、Slack 与通用 Webhook，配置以 0600 权限保存于本机网关")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            editorTarget = .create
          } label: {
            Label("添加第一个渠道", systemImage: "plus")
              .font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 10)
              .foregroundStyle(.white)
              .background(Color.indigo, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          }
          .buttonStyle(.plain)
          .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
      }
    } footer: {
      if !(store.isLoading && !store.hasLoadedOnce) {
        credentialsPrivacyFooter
      }
    }
  }

  private var configuredChannelsSection: some View {
    Section {
      ForEach(store.channels) { channel in
        channelRow(channel)
      }
    } header: {
      HStack(spacing: 8) {
        Text("已配置渠道")
        Spacer()
        if !store.headerBadgeText.isEmpty {
          Text(store.headerBadgeText)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.indigo)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color.indigo.opacity(0.12), in: Capsule())
            .textCase(nil)
        }
      }
    } footer: {
      Text("轻点任一渠道查看或编辑配置，点击「测试推送」可立即验证连通性；环境变量渠道支持开关与测试。")
    }
  }

  private var appAutoMuteSection: some View {
    Section {
      Toggle(
        isOn: Binding(
          get: { pushManager.settings.muteAppPushWhenExternalActive },
          set: { newValue in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
              await pushManager.updatePushSettings(
                for: device,
                patch: ["mute_app_push_when_external_active": newValue],
                optimistic: { $0.muteAppPushWhenExternalActive = newValue }
              )
            }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: 3) {
          Text("外部渠道启用时静音 App 通知")
          Text("有匹配当前事件的已启用外部渠道时暂停本机通知，避免重复提醒；关闭渠道后自动恢复")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .tint(.indigo)
    } footer: {
      if let syncErr = pushManager.settingsSyncError, !syncErr.isEmpty {
        Text(syncErr).foregroundStyle(.red)
      }
    }
  }

  private var addChannelActionSection: some View {
    Section {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        editorTarget = .create
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "plus")
          Text("添加外部推送渠道")
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.indigo)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 2)
      }
    } footer: {
      credentialsPrivacyFooter
    }
  }

  private var credentialsPrivacyFooter: some View {
    Text("凭据以 0600 权限保存在电脑端网关，界面仅展示脱敏摘要；编辑时留空密钥字段将自动保留原凭据。")
  }

  // MARK: - Channel Row

  private func channelRow(_ channel: ExternalPushChannel) -> some View {
    let testState = inlineTestStates[channel.id] ?? .idle
    let isToggling = togglingChannelIDs.contains(channel.id)

    return HStack(spacing: 12) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        editorTarget = .edit(channel)
      } label: {
        HStack(spacing: 11) {
          Text(channel.channelType.avatarText)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(
              channel.channelType.avatarColor,
              in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )

          VStack(alignment: .leading, spacing: 4) {
            ModexFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
              Text(channel.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

              ForEach(channel.badges) { badge in
                Text(badge.text)
                  .font(.caption2.weight(.medium))
                  .foregroundStyle(badge.tone.foregroundColor)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(badge.tone.backgroundColor, in: Capsule())
              }
            }

            if !channel.summaryLine.isEmpty {
              Text(channel.summaryLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
          }
          Spacer(minLength: 4)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      HStack(spacing: 8) {
        inlineTestButton(for: channel, state: testState)

        Toggle(
          "",
          isOn: Binding(
            get: { channel.enabled },
            set: { newValue in
              guard !isToggling else { return }
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              Task { await performToggle(channel, enabled: newValue) }
            }
          )
        )
        .labelsHidden()
        .tint(.indigo)
        .fixedSize()
        .disabled(isToggling)
      }
    }
    .padding(.vertical, 3)
  }

  @ViewBuilder
  private func inlineTestButton(for channel: ExternalPushChannel, state: InlineTestState) -> some View
  {
    Button {
      guard state != .testing else { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      Task { await performInlineTest(channel) }
    } label: {
      Group {
        switch state {
        case .idle:
          Text("测试推送")
            .foregroundStyle(.primary)
        case .testing:
          ProgressView()
            .controlSize(.mini)
        case .delivered:
          Text("✓ 已送达")
            .foregroundStyle(.green)
        case .failed:
          Text("发送失败")
            .foregroundStyle(.red)
        }
      }
      .font(.caption.weight(.medium))
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(testButtonBackground(for: state), in: Capsule())
    }
    .buttonStyle(.plain)
    .disabled(state == .testing)
    .fixedSize(horizontal: true, vertical: false)
  }

  private func testButtonBackground(for state: InlineTestState) -> Color {
    switch state {
    case .idle, .testing: return Color(uiColor: .secondarySystemFill)
    case .delivered: return Color.green.opacity(0.16)
    case .failed: return Color.red.opacity(0.14)
    }
  }

  // MARK: - Bottom Banner

  @ViewBuilder
  private var bottomBannerOverlay: some View {
    let activeBanner: StatusBanner? = {
      if let banner = statusBanner { return banner }
      if let err = store.lastError, !err.isEmpty {
        return StatusBanner(message: err, isError: true)
      }
      return nil
    }()

    if let banner = activeBanner {
      HStack(spacing: 8) {
        Image(
          systemName: banner.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
        )
        .foregroundStyle(banner.isError ? Color.red : Color.green)
        Text(banner.message)
          .font(.caption.weight(.medium))
          .foregroundStyle(banner.isError ? Color.red : Color.green)
          .lineLimit(2)
        Spacer(minLength: 4)
        Button {
          statusBanner = nil
          store.clearError()
        } label: {
          Image(systemName: "xmark")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(
        (banner.isError ? Color.red : Color.green).opacity(0.14),
        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(
            (banner.isError ? Color.red : Color.green).opacity(0.28), lineWidth: 0.75)
      )
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .padding(.horizontal, 16)
      .padding(.bottom, 8)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }

  // MARK: - Actions

  private func refreshAll() async {
    async let channelsTask: Void = store.fetchChannels(for: device)
    async let prefsTask: Void = pushManager.fetchPushSettings(for: device)
    _ = await (channelsTask, prefsTask)
  }

  private func performToggle(_ channel: ExternalPushChannel, enabled: Bool) async {
    togglingChannelIDs.insert(channel.id)
    defer { togglingChannelIDs.remove(channel.id) }
    let ok = await store.toggleChannel(channel, enabled: enabled, for: device)
    if !ok, let err = store.lastError, !err.isEmpty {
      showBanner(err, isError: true)
    }
  }

  private func performInlineTest(_ channel: ExternalPushChannel) async {
    inlineTestTimers[channel.id]?.cancel()
    inlineTestStates[channel.id] = .testing

    let result = await store.testSavedChannel(id: channel.id, for: device)
    switch result {
    case .success:
      inlineTestStates[channel.id] = .delivered
      showBanner(String(localized: "\(channel.displayName) 测试推送已送达"), isError: false)
    case .failure(let err):
      inlineTestStates[channel.id] = .failed
      showBanner(err.localizedDescription, isError: true)
    }

    let channelID = channel.id
    inlineTestTimers[channelID] = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 3_500_000_000)
      guard !Task.isCancelled else { return }
      inlineTestStates[channelID] = .idle
      inlineTestTimers.removeValue(forKey: channelID)
    }
  }

  private func showBanner(_ message: String, isError: Bool) {
    bannerTimer?.cancel()
    withAnimation(.easeInOut(duration: 0.2)) {
      statusBanner = StatusBanner(message: message, isError: isError)
    }
    if !isError {
      bannerTimer = Task { @MainActor in
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
          statusBanner = nil
        }
      }
    }
  }

  private func cancelAllTimers() {
    bannerTimer?.cancel()
    bannerTimer = nil
    for (_, task) in inlineTestTimers {
      task.cancel()
    }
    inlineTestTimers.removeAll()
  }
}

// MARK: - External Push Channel Editor Sheet (All 7 Providers)

struct ExternalPushChannelEditorSheet: View {
  private enum FormStatusTone {
    case ok, error, info

    var foregroundColor: Color {
      switch self {
      case .ok: return .green
      case .error: return .red
      case .info: return .orange
      }
    }
    var backgroundColor: Color { foregroundColor.opacity(0.14) }
    var iconName: String {
      switch self {
      case .ok: return "checkmark.circle.fill"
      case .error: return "exclamationmark.circle.fill"
      case .info: return "info.circle.fill"
      }
    }
  }

  private struct FormStatus {
    let message: String
    let tone: FormStatusTone
  }

  let device: Device
  private let onCompleteNotice: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var store = ModexExternalPushChannelsStore.shared
  @State private var draft: ExternalPushChannelDraft
  @State private var isSaving = false
  @State private var isTesting = false
  @State private var isDeleting = false
  @State private var showDeleteConfirm = false
  @State private var formStatus: FormStatus? = nil

  private static let telegramChatIDPlaceholder = "-1001234567890"
  private static let barkDefaultGroupPlaceholder = "Modex"

  init(
    device: Device,
    existingChannel: ExternalPushChannel?,
    defaultType: ExternalPushChannelType = ExternalPushChannelType.defaultType(),
    onCompleteNotice: @escaping (String) -> Void = { _ in }
  ) {
    self.device = device
    self._draft = State(
      initialValue: ExternalPushChannelDraft(
        existingChannel: existingChannel, defaultType: defaultType))
    self.onCompleteNotice = onCompleteNotice
  }

  private var isBusy: Bool { isSaving || isTesting || isDeleting }
  private var fieldsDisabled: Bool { draft.isEnvReadOnly || isBusy }

  private var navigationTitleText: String {
    if draft.isEnvReadOnly { return String(localized: "环境变量渠道") }
    return draft.isEditing ? String(localized: "编辑推送渠道") : String(localized: "添加外部推送渠道")
  }

  private var shouldShowDisplaySection: Bool {
    if draft.type == .bark { return true }
    return !draft.isEnvReadOnly
      || !draft.webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var eventsHeaderSummary: String {
    let count = draft.selectedEvents.count
    let total = ExternalPushEventKey.allCases.count
    if count == total {
      return String(localized: "已选 \(count)/\(total)（全部）")
    }
    return String(localized: "已选 \(count)/\(total)")
  }

  var body: some View {
    NavigationStack {
      Form {
        if draft.isEnvReadOnly {
          envReadOnlyBannerSection
        }

        providerTypeSection
        primaryFieldsSection

        if shouldShowDisplaySection {
          displayOptionsSection
        }

        eventFilterSection
      }
      .navigationTitle(navigationTitleText)
      .navigationBarTitleDisplayMode(.inline)
      .interactiveDismissDisabled(isBusy)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(draft.isEnvReadOnly ? String(localized: "关闭") : String(localized: "取消")) {
            dismiss()
          }
          .disabled(isBusy)
        }

        if draft.isEditing && !draft.isEnvReadOnly {
          ToolbarItem(placement: .topBarTrailing) {
            Button(String(localized: "删除")) {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              showDeleteConfirm = true
            }
            .foregroundStyle(.red)
            .disabled(isBusy)
          }
        }
      }
      .confirmationDialog(
        String(localized: "确定删除该推送渠道吗？"),
        isPresented: $showDeleteConfirm,
        titleVisibility: .visible
      ) {
        Button(String(localized: "删除"), role: .destructive) {
          Task { await performDelete() }
        }
        Button(String(localized: "取消"), role: .cancel) {}
      }
      .safeAreaInset(edge: .bottom) {
        stickyBottomBar
      }
    }
  }

  // MARK: - Sections

  private var envReadOnlyBannerSection: some View {
    Section {
      HStack(alignment: .top, spacing: 10) {
        Text("环境变量")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.orange)
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(Color.orange.opacity(0.18), in: Capsule())
          .fixedSize()
        Text("由宿主机环境变量配置，不可在移动端修改或删除；可点击下方按钮验证连通性。")
          .font(.caption)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, 2)
      .listRowBackground(Color.orange.opacity(0.10))
    }
  }

  private var providerTypeSection: some View {
    Section("推送服务商") {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(ExternalPushChannelType.allCases) { provider in
            let isSelected = draft.type == provider
            Button {
              guard provider != draft.type, !fieldsDisabled else { return }
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              draft.switchType(to: provider)
              formStatus = nil
            } label: {
              HStack(spacing: 6) {
                Text(provider.avatarText)
                  .font(.system(size: 10.5, weight: .bold))
                  .foregroundStyle(.white)
                  .frame(width: 22, height: 22)
                  .background(
                    provider.avatarColor,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                  )
                Text(provider.compactLabel)
                  .font(.subheadline.weight(isSelected ? .semibold : .medium))
                  .foregroundStyle(isSelected ? Color.indigo : Color.primary)
                  .lineLimit(1)
              }
              .padding(.leading, 5)
              .padding(.trailing, 10)
              .padding(.vertical, 5)
              .background(
                isSelected ? Color.indigo.opacity(0.12) : Color(uiColor: .secondarySystemFill),
                in: Capsule()
              )
              .overlay(
                Capsule()
                  .strokeBorder(
                    isSelected ? Color.indigo.opacity(0.65) : Color.clear,
                    lineWidth: 1
                  )
              )
            }
            .buttonStyle(.plain)
            .disabled(fieldsDisabled)
          }
        }
        .padding(.vertical, 4)
      }
      .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
    }
  }

  private var primaryFieldsSection: some View {
    Section("基本配置") {
      HStack(spacing: 12) {
        Text("渠道名称")
          .fixedSize()
        TextField(draft.type.defaultName, text: $draft.name)
          .multilineTextAlignment(.trailing)
          .disabled(fieldsDisabled)
      }

      if draft.type == .telegram {
        secretFieldRow(
          label: "Bot Token",
          placeholder: "123456:ABC-DEF...",
          text: $draft.botToken,
          clearFlag: $draft.clearBotToken,
          hasStored: draft.hasStoredBotToken
        )

        HStack(spacing: 12) {
          Text(verbatim: "Chat ID")
            .fixedSize()
          TextField(Self.telegramChatIDPlaceholder, text: $draft.chatID)
            .font(.system(.subheadline, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .multilineTextAlignment(.trailing)
            .disabled(fieldsDisabled)
        }
      } else {
        pushURLRow
      }

      if draft.type == .bark {
        secretFieldRow(
          label: String(localized: "加密密钥"),
          placeholder: String(localized: "可选，32 字节 AES-256-GCM 密钥"),
          text: $draft.encryptionKey,
          clearFlag: $draft.clearEncryptionKey,
          hasStored: draft.hasStoredEncryptionKey
        )

        HStack(spacing: 12) {
          Text("通知分组")
            .fixedSize()
          TextField(Self.barkDefaultGroupPlaceholder, text: $draft.group)
            .multilineTextAlignment(.trailing)
            .disabled(fieldsDisabled)
        }
      } else if draft.type.usesSigningSecret {
        secretFieldRow(
          label: draft.type.secretFieldLabel,
          placeholder: String(localized: "可选"),
          text: $draft.secret,
          clearFlag: $draft.clearSecret,
          hasStored: draft.hasStoredSecret
        )
      }

      Picker(String(localized: "通知语言"), selection: $draft.lang) {
        ForEach(ExternalPushLanguageOption.allOptions) { option in
          Text(option.nativeName).tag(option.code)
        }
      }
      .disabled(fieldsDisabled)
    }
  }

  private var pushURLRow: some View {
    let masked =
      draft.existingChannel?.urlMasked.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let placeholder: String = {
      if draft.hasStoredURL {
        return masked.isEmpty ? String(localized: "已配置（留空不变）") : masked
      }
      return draft.type.urlPlaceholder
    }()

    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 12) {
        Text("推送地址")
          .fixedSize()
        if draft.isEnvReadOnly {
          Spacer(minLength: 8)
          Text(verbatim: masked.isEmpty ? String(localized: "已配置（只读）") : masked)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .environment(\.layoutDirection, .leftToRight)
        } else {
          TextField(placeholder, text: $draft.url)
            .font(.system(.subheadline, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .multilineTextAlignment(.trailing)
            .environment(\.layoutDirection, .leftToRight)
            .disabled(fieldsDisabled)
        }
      }

      if draft.hasStoredURL && !draft.isEnvReadOnly && !draft.isURLModified {
        Text(
          draft.type == .bark
            ? String(localized: "已配置（留空不变）；支持裸 Key 或逗号分隔多地址")
            : String(localized: "已配置（留空不变）")
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
      }

      if draft.shouldShowURLChangedSecretWarning && !draft.isEnvReadOnly {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
          Text("检测到推送地址已变更，为防止旧凭据外泄，保存时不会沿用原密钥，请重新填写或确认清除。")
            .font(.caption2)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
    }
    .padding(.vertical, 2)
  }

  private func secretFieldRow(
    label: String,
    placeholder: String,
    text: Binding<String>,
    clearFlag: Binding<Bool>,
    hasStored: Bool
  ) -> some View {
    let preservesStoredWhenBlank = hasStored && !clearFlag.wrappedValue && !draft.isURLModified

    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 12) {
        Text(label)
          .fixedSize()
        if draft.isEnvReadOnly {
          Spacer(minLength: 8)
          Text(hasStored ? String(localized: "已配置（只读）") : String(localized: "未配置"))
            .font(.caption)
            .foregroundStyle(hasStored ? Color.green : Color.secondary)
        } else {
          SecureField(
            preservesStoredWhenBlank ? "••••••••" : placeholder,
            text: text
          )
          .font(.system(.subheadline, design: .monospaced))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .multilineTextAlignment(.trailing)
          .disabled(fieldsDisabled)
          .onChange(of: text.wrappedValue) { _, newValue in
            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              && clearFlag.wrappedValue
            {
              clearFlag.wrappedValue = false
            }
          }
        }
      }

      if hasStored && !draft.isEnvReadOnly {
        HStack(spacing: 8) {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            clearFlag.wrappedValue.toggle()
            if clearFlag.wrappedValue {
              text.wrappedValue = ""
            }
          } label: {
            HStack(spacing: 6) {
              Image(systemName: clearFlag.wrappedValue ? "checkmark.square.fill" : "square")
                .font(.subheadline)
                .foregroundStyle(clearFlag.wrappedValue ? Color.orange : Color.secondary)
              Text("清除已存密钥")
                .font(.caption)
                .foregroundStyle(clearFlag.wrappedValue ? Color.orange : Color.secondary)
            }
          }
          .buttonStyle(.plain)
          .disabled(fieldsDisabled)

          Spacer(minLength: 8)

          if preservesStoredWhenBlank
            && text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          {
            Text("已配置（留空不变）")
              .font(.caption2.weight(.medium))
              .foregroundStyle(.green)
          }
        }
      }
    }
    .padding(.vertical, 2)
  }

  private var displayOptionsSection: some View {
    Section("展示与跳转") {
      if draft.type == .bark {
        HStack(spacing: 10) {
          Text("状态图标")
          Spacer(minLength: 8)
          HStack(spacing: 5) {
            statusIconBadge("checkmark.circle.fill", color: .green)
            statusIconBadge("exclamationmark.shield.fill", color: .orange)
            statusIconBadge("questionmark.bubble.fill", color: .blue)
            statusIconBadge("xmark.octagon.fill", color: .red)
          }
          Text("4 色状态")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if !draft.isEnvReadOnly
          || !draft.iconURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          HStack(spacing: 12) {
            Text("自定义图标地址")
              .fixedSize()
            TextField(String(localized: "可选，留空使用默认状态图标"), text: $draft.iconURL)
              .font(.system(.subheadline, design: .monospaced))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .keyboardType(.URL)
              .multilineTextAlignment(.trailing)
              .disabled(fieldsDisabled)
          }
        }

        Toggle(isOn: $draft.autoRecall) {
          VStack(alignment: .leading, spacing: 2) {
            Text("审批自动撤回")
            Text("电脑或手机完成审批后自动清除过期 Bark 通知")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .tint(.indigo)
        .disabled(fieldsDisabled)

        Picker(String(localized: "点击跳转"), selection: $draft.clickMode) {
          ForEach(ExternalPushClickMode.allCases) { mode in
            Text(mode.displayName).tag(mode)
          }
        }
        .disabled(fieldsDisabled)
      }

      if !draft.isEnvReadOnly
        || !draft.webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        HStack(spacing: 12) {
          Text("Web 基址")
            .fixedSize()
          TextField(String(localized: "可选，用于通知卡片跳转链接"), text: $draft.webBaseURL)
            .font(.system(.subheadline, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .multilineTextAlignment(.trailing)
            .disabled(fieldsDisabled)
        }
      }
    }
  }

  private func statusIconBadge(_ systemName: String, color: Color) -> some View {
    Image(systemName: systemName)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 22, height: 22)
      .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }

  private var eventFilterSection: some View {
    Section {
      ModexFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
        ForEach(ExternalPushEventKey.allCases) { event in
          let isSelected = draft.selectedEvents.contains(event)
          Button {
            guard !fieldsDisabled else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            draft.toggleEvent(event)
          } label: {
            HStack(spacing: 4) {
              if isSelected {
                Image(systemName: "checkmark")
                  .font(.caption2.weight(.bold))
              }
              Text(event.displayName)
                .font(.caption.weight(.medium))
            }
            .foregroundStyle(isSelected ? Color.indigo : Color.secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
              isSelected ? Color.indigo.opacity(0.12) : Color(uiColor: .secondarySystemFill),
              in: Capsule()
            )
            .overlay(
              Capsule()
                .strokeBorder(
                  isSelected
                    ? Color.indigo.opacity(0.65) : Color(uiColor: .separator).opacity(0.45),
                  lineWidth: isSelected ? 1 : 0.75
                )
            )
          }
          .buttonStyle(.plain)
          .disabled(fieldsDisabled)
        }
      }
      .padding(.vertical, 4)
    } header: {
      HStack {
        Text("订阅事件过滤")
        Spacer()
        Text(eventsHeaderSummary)
          .font(.caption)
          .foregroundStyle(.secondary)
          .textCase(nil)
      }
    } footer: {
      Text("至少保留 1 项订阅事件；全选时将接收网关全部推送类型。")
    }
  }

  // MARK: - Sticky Bottom Action Bar

  private var stickyBottomBar: some View {
    VStack(spacing: 10) {
      if let status = formStatus {
        HStack(spacing: 8) {
          Image(systemName: status.tone.iconName)
            .foregroundStyle(status.tone.foregroundColor)
          Text(status.message)
            .font(.caption.weight(.medium))
            .foregroundStyle(status.tone.foregroundColor)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
          status.tone.backgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }

      HStack(spacing: 12) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await performTest() }
        } label: {
          HStack(spacing: 6) {
            if isTesting {
              ProgressView()
                .controlSize(.small)
                .tint(draft.isEnvReadOnly ? Color.white : Color.primary)
            }
            Text("测试推送")
              .font(.subheadline.weight(.semibold))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 12)
          .foregroundStyle(draft.isEnvReadOnly ? Color.white : Color.primary)
          .background(
            draft.isEnvReadOnly ? Color.indigo : Color(uiColor: .secondarySystemFill),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
          )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)

        if !draft.isEnvReadOnly {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await performSave() }
          } label: {
            HStack(spacing: 6) {
              if isSaving {
                ProgressView()
                  .controlSize(.small)
                  .tint(.white)
              }
              Text("保存渠道")
                .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(.white)
            .background(Color.indigo, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          }
          .buttonStyle(.plain)
          .disabled(isBusy)
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 10)
    .padding(.bottom, 12)
    .background(.bar)
    .overlay(alignment: .top) {
      Divider()
    }
  }

  // MARK: - Actions

  private func performTest() async {
    guard !isBusy else { return }
    if !draft.isEnvReadOnly, let validationError = draft.validate() {
      formStatus = FormStatus(message: validationError, tone: .error)
      return
    }
    isTesting = true
    formStatus = nil
    defer { isTesting = false }

    let result = await store.testDraftChannel(draft: draft, for: device)
    switch result {
    case .success:
      formStatus = FormStatus(message: String(localized: "测试推送已发送"), tone: .ok)
    case .failure(let err):
      formStatus = FormStatus(message: err.localizedDescription, tone: .error)
    }
  }

  private func performSave() async {
    guard !isBusy, !draft.isEnvReadOnly else { return }
    if let validationError = draft.validate() {
      formStatus = FormStatus(message: validationError, tone: .error)
      return
    }
    isSaving = true
    formStatus = nil
    defer { isSaving = false }

    let result: Result<ExternalPushChannel, Error>
    if let existingID = draft.existingChannel?.id, !existingID.isEmpty {
      result = await store.updateChannel(id: existingID, draft: draft, for: device)
    } else {
      result = await store.createChannel(draft: draft, for: device)
    }

    switch result {
    case .success:
      onCompleteNotice(String(localized: "保存成功"))
      dismiss()
    case .failure(let err):
      formStatus = FormStatus(message: err.localizedDescription, tone: .error)
    }
  }

  private func performDelete() async {
    guard !isBusy, !draft.isEnvReadOnly, let existingID = draft.existingChannel?.id,
      !existingID.isEmpty
    else { return }
    isDeleting = true
    formStatus = nil
    defer { isDeleting = false }

    let result = await store.deleteChannel(id: existingID, for: device)
    switch result {
    case .success:
      onCompleteNotice(String(localized: "渠道已删除"))
      dismiss()
    case .failure(let err):
      formStatus = FormStatus(message: err.localizedDescription, tone: .error)
    }
  }
}
