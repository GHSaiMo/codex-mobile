// Adapted from Multigravity's AIAssistEngineSettingsView (VoiceDictationEngineSettingsView).
// See ../Multigravity-LICENSE.txt.
import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - Voice STT & Realtime Voice Wire Models

struct ModexVoiceSTTPreset: Codable, Identifiable, Equatable, Sendable {
  let id: String
  let label: String
  let baseUrl: String
  let defaultModel: String

  enum CodingKeys: String, CodingKey {
    case id, label, baseUrl, defaultModel
    case baseUrlSnake = "base_url"
    case defaultModelSnake = "default_model"
  }

  init(id: String, label: String, baseUrl: String, defaultModel: String) {
    self.id = id
    self.label = label
    self.baseUrl = baseUrl
    self.defaultModel = defaultModel
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
    label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
    baseUrl =
      try c.decodeIfPresent(String.self, forKey: .baseUrl)
      ?? c.decodeIfPresent(String.self, forKey: .baseUrlSnake) ?? ""
    defaultModel =
      try c.decodeIfPresent(String.self, forKey: .defaultModel)
      ?? c.decodeIfPresent(String.self, forKey: .defaultModelSnake) ?? ""
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(label, forKey: .label)
    try c.encode(baseUrl, forKey: .baseUrl)
    try c.encode(defaultModel, forKey: .defaultModel)
  }

  static let builtInDefaults: [ModexVoiceSTTPreset] = [
    ModexVoiceSTTPreset(
      id: "local-sensevoice", label: "Local SenseVoice",
      baseUrl: "http://127.0.0.1:8000/v1", defaultModel: "FunAudioLLM/SenseVoiceSmall"),
    ModexVoiceSTTPreset(
      id: "whisper-cpp", label: "whisper.cpp",
      baseUrl: "http://127.0.0.1:8080/v1", defaultModel: "whisper-1"),
    ModexVoiceSTTPreset(
      id: "siliconflow-stt", label: "SiliconFlow",
      baseUrl: "https://api.siliconflow.cn/v1", defaultModel: "FunAudioLLM/SenseVoiceSmall"),
    ModexVoiceSTTPreset(
      id: "groq-stt", label: "Groq",
      baseUrl: "https://api.groq.com/openai/v1", defaultModel: "whisper-large-v3-turbo"),
    ModexVoiceSTTPreset(
      id: "openai-stt", label: "OpenAI",
      baseUrl: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini-transcribe"),
  ]
}

struct ModexVoiceSettingsState: Decodable, Equatable, Sendable {
  var configured: Bool
  var ready: Bool
  var baseUrl: String
  var model: String
  var language: String
  var prompt: String
  var trailingPunctuation: Bool
  var hasApiKey: Bool
  var maskedApiKey: String
  var displayName: String
  var presets: [ModexVoiceSTTPreset]
  var realtimeSupported: Bool
  var testOk: Bool?
  var testMessage: String?
  var testLatencyMs: Int?

  static let empty = ModexVoiceSettingsState(
    configured: false,
    ready: false,
    baseUrl: "",
    model: "",
    language: "",
    prompt: "",
    trailingPunctuation: false,
    hasApiKey: false,
    maskedApiKey: "",
    displayName: "",
    presets: ModexVoiceSTTPreset.builtInDefaults,
    realtimeSupported: false,
    testOk: nil,
    testMessage: nil,
    testLatencyMs: nil
  )

  enum CodingKeys: String, CodingKey {
    case configured, ready, baseUrl, model, language, prompt, trailingPunctuation
    case hasApiKey, maskedApiKey, displayName, presets, realtimeSupported
    case testOk, testSucceeded, testMessage, testError, testLatencyMs, latencyMs
    case baseUrlSnake = "base_url"
    case trailingPunctuationSnake = "trailing_punctuation"
    case hasApiKeySnake = "has_api_key"
    case maskedApiKeySnake = "masked_api_key"
    case displayNameSnake = "display_name"
    case realtimeSupportedSnake = "realtime_supported"
    case testOkSnake = "test_ok"
    case testMessageSnake = "test_message"
    case latencyMsSnake = "latency_ms"
  }

  init(
    configured: Bool, ready: Bool, baseUrl: String, model: String, language: String,
    prompt: String, trailingPunctuation: Bool, hasApiKey: Bool, maskedApiKey: String,
    displayName: String, presets: [ModexVoiceSTTPreset], realtimeSupported: Bool,
    testOk: Bool?, testMessage: String?, testLatencyMs: Int?
  ) {
    self.configured = configured
    self.ready = ready
    self.baseUrl = baseUrl
    self.model = model
    self.language = language
    self.prompt = prompt
    self.trailingPunctuation = trailingPunctuation
    self.hasApiKey = hasApiKey
    self.maskedApiKey = maskedApiKey
    self.displayName = displayName
    self.presets = presets
    self.realtimeSupported = realtimeSupported
    self.testOk = testOk
    self.testMessage = testMessage
    self.testLatencyMs = testLatencyMs
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    configured = try c.decodeIfPresent(Bool.self, forKey: .configured) ?? false
    ready = try c.decodeIfPresent(Bool.self, forKey: .ready) ?? false
    baseUrl =
      try c.decodeIfPresent(String.self, forKey: .baseUrl)
      ?? c.decodeIfPresent(String.self, forKey: .baseUrlSnake) ?? ""
    model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    language = try c.decodeIfPresent(String.self, forKey: .language) ?? ""
    prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
    if let rawPunct = try? c.decodeIfPresent(String.self, forKey: .trailingPunctuation)
      ?? c.decodeIfPresent(String.self, forKey: .trailingPunctuationSnake)
    {
      trailingPunctuation = rawPunct.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "keep"
    } else if let boolPunct = try? c.decodeIfPresent(Bool.self, forKey: .trailingPunctuation)
      ?? c.decodeIfPresent(Bool.self, forKey: .trailingPunctuationSnake)
    {
      trailingPunctuation = boolPunct
    } else {
      trailingPunctuation = false
    }
    hasApiKey =
      try c.decodeIfPresent(Bool.self, forKey: .hasApiKey)
      ?? c.decodeIfPresent(Bool.self, forKey: .hasApiKeySnake) ?? false
    maskedApiKey =
      try c.decodeIfPresent(String.self, forKey: .maskedApiKey)
      ?? c.decodeIfPresent(String.self, forKey: .maskedApiKeySnake) ?? ""
    displayName =
      try c.decodeIfPresent(String.self, forKey: .displayName)
      ?? c.decodeIfPresent(String.self, forKey: .displayNameSnake) ?? ""
    let decodedPresets = try c.decodeIfPresent([ModexVoiceSTTPreset].self, forKey: .presets) ?? []
    presets = decodedPresets.isEmpty ? ModexVoiceSTTPreset.builtInDefaults : decodedPresets
    realtimeSupported =
      try c.decodeIfPresent(Bool.self, forKey: .realtimeSupported)
      ?? c.decodeIfPresent(Bool.self, forKey: .realtimeSupportedSnake) ?? false
    testOk =
      try c.decodeIfPresent(Bool.self, forKey: .testOk)
      ?? c.decodeIfPresent(Bool.self, forKey: .testSucceeded)
      ?? c.decodeIfPresent(Bool.self, forKey: .testOkSnake)
    testMessage =
      try c.decodeIfPresent(String.self, forKey: .testMessage)
      ?? c.decodeIfPresent(String.self, forKey: .testError)
      ?? c.decodeIfPresent(String.self, forKey: .testMessageSnake)
    testLatencyMs =
      try c.decodeIfPresent(Int.self, forKey: .testLatencyMs)
      ?? c.decodeIfPresent(Int.self, forKey: .latencyMs)
      ?? c.decodeIfPresent(Int.self, forKey: .latencyMsSnake)
  }
}

struct ModexRealtimeVoiceOption: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let accent: String?
  let subtitle: String?

  var displayLabel: String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = trimmed.isEmpty ? id : trimmed
    if let accent, !accent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "\(base) (\(accent.trimmingCharacters(in: .whitespacesAndNewlines)))"
    }
    return base
  }
}

private struct ModexRealtimeVoicesResponse: Decodable {
  let supported: Bool
  let voice: String
  let voices: [ModexRealtimeVoiceOption]

  private struct RawVoiceObject: Decodable {
    let id: String?
    let voice: String?
    let name: String?
    let label: String?
    let accent: String?
    let description: String?
  }

  enum CodingKeys: String, CodingKey {
    case supported, voice, currentVoice, activeVoice, voices, availableVoices
    case currentVoiceSnake = "current_voice"
    case availableVoicesSnake = "available_voices"
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    supported = try c.decodeIfPresent(Bool.self, forKey: .supported) ?? true
    var rawVoice = try c.decodeIfPresent(String.self, forKey: .voice)
    if rawVoice == nil {
      rawVoice = try c.decodeIfPresent(String.self, forKey: .currentVoice)
    }
    if rawVoice == nil {
      rawVoice = try c.decodeIfPresent(String.self, forKey: .activeVoice)
    }
    if rawVoice == nil {
      rawVoice = try c.decodeIfPresent(String.self, forKey: .currentVoiceSnake)
    }
    let decodedVoice = rawVoice ?? ""
    voice = decodedVoice

    var parsed: [ModexRealtimeVoiceOption] = []
    if let objects = try? c.decode([RawVoiceObject].self, forKey: .voices) {
      parsed = objects.compactMap { obj in
        let identifier = (obj.id ?? obj.voice ?? obj.name ?? "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { return nil }
        let label = (obj.name ?? obj.label ?? identifier)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return ModexRealtimeVoiceOption(
          id: identifier, name: label, accent: obj.accent, subtitle: obj.description)
      }
    } else if let strings = try? c.decode([String].self, forKey: .voices) {
      parsed = strings.compactMap { raw in
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty
          ? nil : ModexRealtimeVoiceOption(id: clean, name: clean, accent: nil, subtitle: nil)
      }
    } else if let strings = try? c.decode([String].self, forKey: .availableVoices) {
      parsed = strings.compactMap { raw in
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty
          ? nil : ModexRealtimeVoiceOption(id: clean, name: clean, accent: nil, subtitle: nil)
      }
    } else if let strings = try? c.decode([String].self, forKey: .availableVoicesSnake) {
      parsed = strings.compactMap { raw in
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty
          ? nil : ModexRealtimeVoiceOption(id: clean, name: clean, accent: nil, subtitle: nil)
      }
    }

    if !decodedVoice.isEmpty
      && !parsed.contains(where: { $0.id.caseInsensitiveCompare(decodedVoice) == .orderedSame })
    {
      parsed.insert(
        ModexRealtimeVoiceOption(
          id: decodedVoice, name: decodedVoice, accent: nil, subtitle: nil), at: 0)
    }
    voices = parsed
  }
}

// MARK: - Voice Settings Store (/v1/voice/settings & /v1/realtime/voice*)

@MainActor
@Observable
final class ModexVoiceSettingsStore {
  static let shared = ModexVoiceSettingsStore()

  private(set) var state: ModexVoiceSettingsState = .empty
  private(set) var isSupported: Bool = true
  private(set) var isLoading: Bool = false
  private(set) var isSaving: Bool = false
  private(set) var isTesting: Bool = false
  private(set) var syncError: String? = nil
  private(set) var lastTestSucceeded: Bool? = nil
  private(set) var lastTestMessage: String? = nil

  // Codex Realtime voice picker state
  private(set) var realtimeVoicesSupported: Bool? = nil
  private(set) var realtimeVoices: [ModexRealtimeVoiceOption] = []
  private(set) var currentRealtimeVoice: String = ""
  private(set) var isLoadingRealtimeVoices: Bool = false
  private(set) var isSavingRealtimeVoice: Bool = false
  private(set) var realtimeVoiceNotice: String? = nil
  private(set) var realtimeVoiceNoticeIsError: Bool = false

  @ObservationIgnored private var loadedDeviceID: String? = nil

  private init() {}

  var summaryLabel: String {
    if !isSupported { return String(localized: "需升级网关") }
    if state.ready {
      let label = state.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      if !label.isEmpty { return label }
      let model = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
      return model.isEmpty ? String(localized: "已就绪") : model
    }
    if state.configured {
      return String(localized: "待补全配置")
    }
    return String(localized: "未配置")
  }

  func clearTestFeedback() {
    lastTestSucceeded = nil
    lastTestMessage = nil
  }

  func savedMaskedKey(for draftBaseURL: String) -> String? {
    guard state.hasApiKey else { return nil }
    let savedOrigin = Self.normalizedOrigin(state.baseUrl)
    let draftOrigin = Self.normalizedOrigin(draftBaseURL)
    guard !savedOrigin.isEmpty && savedOrigin == draftOrigin else { return nil }
    let masked = state.maskedApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    return masked.isEmpty ? "••••••••" : masked
  }

  static func isKeyOptionalEndpoint(_ rawURL: String) -> Bool {
    guard let comps = URLComponents(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = comps.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
      let rawHost = comps.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !rawHost.isEmpty
    else { return false }

    if rawHost == "localhost" || rawHost == "127.0.0.1" || rawHost == "::1" || rawHost.hasSuffix(".local") {
      return true
    }
    // Block Alibaba Cloud IMDS (100.100.100.200) and AWS/GCP/Azure IMDS (169.254.169.254)
    if rawHost == "169.254.169.254" || rawHost == "100.100.100.200" {
      return false
    }
    let octets = rawHost.split(separator: ".").compactMap { UInt8($0) }
    guard octets.count == 4 else { return false }
    if octets[0] == 10 { return true }
    if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
    if octets[0] == 192 && octets[1] == 168 { return true }
    if octets[0] == 100 && (64...127).contains(octets[1]) { return true }
    return false
  }

  private static func normalizedOrigin(_ rawURL: String) -> String {
    guard let comps = URLComponents(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = comps.scheme?.lowercased(),
      let host = comps.host?.lowercased()
    else { return "" }
    let defaultPort = (scheme == "https") ? 443 : 80
    let port = comps.port ?? defaultPort
    return "\(scheme)://\(host):\(port)"
  }

  func fetchVoiceSettings(for device: Device) async {
    if loadedDeviceID != device.id {
      state = .empty
      isSupported = true
      syncError = nil
      clearTestFeedback()
    }
    isLoading = true
    defer { isLoading = false }

    do {
      let data = try await API.request(device, path: "voice/settings", method: "GET")
      let decoded = try JSONDecoder().decode(ModexVoiceSettingsState.self, from: data)
      state = decoded
      isSupported = true
      syncError = nil
      loadedDeviceID = device.id
      UserDefaults.standard.set(decoded.trailingPunctuation, forKey: "voice.trailingPunctuation")
    } catch LinkFailure.rejected {
      isSupported = false
      syncError = nil
      loadedDeviceID = device.id
    } catch {
      syncError = error.localizedDescription
    }
  }

  @discardableResult
  func saveVoiceSettings(
    for device: Device,
    baseUrl: String,
    model: String,
    language: String,
    prompt: String,
    trailingPunctuation: Bool,
    newApiKey: String?,
    clearApiKey: Bool = false,
    testConnection: Bool
  ) async -> Bool {
    if testConnection {
      isTesting = true
    } else {
      isSaving = true
    }
    syncError = nil
    defer {
      isSaving = false
      isTesting = false
    }

    var payload: [String: Any] = [
      "baseUrl": baseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
      "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
      "language": language.trimmingCharacters(in: .whitespacesAndNewlines),
      "prompt": prompt.trimmingCharacters(in: .whitespacesAndNewlines),
      "trailingPunctuation": trailingPunctuation ? "keep" : "strip",
      "testConnection": testConnection,
    ]
    if clearApiKey {
      payload["clearApiKey"] = true
      payload["apiKey"] = ""
    } else if let key = newApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
      payload["apiKey"] = key
    }

    guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return false }

    do {
      let data = try await API.request(
        device,
        path: "voice/settings",
        method: "PUT",
        body: body,
        timeout: testConnection ? 28 : 15
      )
      let decoded = try JSONDecoder().decode(ModexVoiceSettingsState.self, from: data)
      state = decoded
      isSupported = true
      syncError = nil
      loadedDeviceID = device.id
      UserDefaults.standard.set(decoded.trailingPunctuation, forKey: "voice.trailingPunctuation")

      if testConnection {
        let ok = decoded.testOk ?? decoded.ready
        lastTestSucceeded = ok
        if let msg = decoded.testMessage, !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          lastTestMessage = msg
        } else if ok {
          if let ms = decoded.testLatencyMs, ms > 0 {
            lastTestMessage = String(localized: "STT 连通性测试成功（耗时 \(ms) ms）")
          } else {
            lastTestMessage = String(localized: "STT 连通性测试成功，配置已保存")
          }
        } else {
          lastTestMessage = String(localized: "配置已保存，但 STT 连通性测试未通过，请检查地址与 API Key")
        }
        UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .warning)
      } else {
        lastTestSucceeded = true
        lastTestMessage = String(localized: "语音识别配置已保存")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      }
      return true
    } catch {
      let message: String
      if case LinkFailure.rejected = error {
        message =
          testConnection
          ? String(localized: "保存或 STT 测试被网关拒绝，请检查 Base URL、模型 ID、API Key 及网络连通性")
          : String(localized: "保存被网关拒绝，请检查 Base URL 格式是否有效")
      } else {
        message = error.localizedDescription
      }
      if testConnection {
        lastTestSucceeded = false
        lastTestMessage = message
      } else {
        syncError = message
      }
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
      return false
    }
  }

  func updateTrailingPunctuation(_ enabled: Bool, for device: Device) async {
    let previous = state.trailingPunctuation
    state.trailingPunctuation = enabled
    UserDefaults.standard.set(enabled, forKey: "voice.trailingPunctuation")
    guard isSupported else { return }

    guard
      let body = try? JSONSerialization.data(
        withJSONObject: ["trailingPunctuation": enabled ? "keep" : "strip"])
    else { return }
    do {
      let data = try await API.request(device, path: "voice/settings", method: "PUT", body: body)
      if let decoded = try? JSONDecoder().decode(ModexVoiceSettingsState.self, from: data) {
        state = decoded
        UserDefaults.standard.set(decoded.trailingPunctuation, forKey: "voice.trailingPunctuation")
      }
      syncError = nil
    } catch {
      state.trailingPunctuation = previous
      UserDefaults.standard.set(previous, forKey: "voice.trailingPunctuation")
      syncError = error.localizedDescription
    }
  }

  // MARK: - Codex Realtime Voices (/v1/realtime/voices & /v1/realtime/voice)

  func fetchRealtimeVoices(for device: Device) async {
    isLoadingRealtimeVoices = true
    realtimeVoiceNotice = nil
    realtimeVoiceNoticeIsError = false
    defer { isLoadingRealtimeVoices = false }

    do {
      let data = try await API.request(device, path: "realtime/voices", method: "GET")
      let decoded = try JSONDecoder().decode(ModexRealtimeVoicesResponse.self, from: data)
      realtimeVoicesSupported = decoded.supported && !decoded.voices.isEmpty
      realtimeVoices = decoded.voices
      currentRealtimeVoice = decoded.voice
    } catch LinkFailure.rejected {
      realtimeVoicesSupported = false
      realtimeVoices = []
    } catch LinkFailure.denied {
      realtimeVoicesSupported = false
      realtimeVoiceNoticeIsError = true
      realtimeVoiceNotice = String(localized: "请更新电脑上的 Modex 网关以读取 Codex 实时语音音色")
    } catch {
      realtimeVoiceNoticeIsError = true
      realtimeVoiceNotice = error.localizedDescription
    }
  }

  func selectRealtimeVoice(_ voiceID: String, for device: Device) async {
    let previous = currentRealtimeVoice
    guard voiceID.caseInsensitiveCompare(previous) != .orderedSame else { return }
    currentRealtimeVoice = voiceID
    isSavingRealtimeVoice = true
    realtimeVoiceNotice = nil
    realtimeVoiceNoticeIsError = false
    defer { isSavingRealtimeVoice = false }

    guard let body = try? JSONSerialization.data(withJSONObject: ["voice": voiceID]) else { return }
    do {
      struct VoiceUpdateAck: Decodable {
        let status: String?
        let voice: String?
      }
      let data = try await API.request(device, path: "realtime/voice", method: "PUT", body: body)
      if let ack = try? JSONDecoder().decode(VoiceUpdateAck.self, from: data),
        let confirmed = ack.voice?.trimmingCharacters(in: .whitespacesAndNewlines),
        !confirmed.isEmpty
      {
        currentRealtimeVoice = confirmed
      }
      realtimeVoiceNoticeIsError = false
      let display =
        realtimeVoices.first(where: { $0.id == currentRealtimeVoice })?.displayLabel
        ?? currentRealtimeVoice
      realtimeVoiceNotice = String(localized: "\(display) · 下次实时语音对话生效")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      currentRealtimeVoice = previous
      realtimeVoiceNoticeIsError = true
      if case LinkFailure.denied = error {
        realtimeVoiceNotice = String(localized: "请更新电脑上的 Modex 网关以修改实时语音音色")
      } else if case LinkFailure.rejected = error {
        realtimeVoiceNotice = String(localized: "当前电脑端网关或 Codex 暂不支持修改实时语音音色")
      } else {
        realtimeVoiceNotice = error.localizedDescription
      }
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
  }
}

// MARK: - Voice STT Engine Settings View

struct VoiceSettingsView: View {
  let device: Device

  @State private var store = ModexVoiceSettingsStore.shared
  @State private var draftBaseURL: String = ""
  @State private var draftModel: String = ""
  @State private var draftLanguage: String = ""
  @State private var draftPrompt: String = ""
  @State private var draftApiKey: String = ""
  @State private var revealApiKey: Bool = false

  private var isBusy: Bool { store.isSaving || store.isTesting }

  private var savedMaskedKey: String? {
    store.savedMaskedKey(for: draftBaseURL)
  }

  private var keyOptional: Bool {
    ModexVoiceSettingsStore.isKeyOptionalEndpoint(draftBaseURL)
  }

  private var apiKeyPlaceholder: String {
    if savedMaskedKey != nil {
      return String(localized: "已保存在本机网关，留空沿用原密钥")
    }
    return keyOptional ? String(localized: "本机/局域网选填") : "sk-..."
  }

  var body: some View {
    Form {
      statusSection

      if store.isSupported {
        presetsSection
        endpointConfigSection
        trailingPunctuationSection
      }
    }
    .navigationTitle("语音识别引擎（自定义 STT）")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: device.id) {
      await store.fetchVoiceSettings(for: device)
      syncDraftFromStore()
    }
    .onDisappear {
      store.clearTestFeedback()
    }
  }

  // MARK: - 1. Current Engine Status

  private var statusSection: some View {
    Section {
      HStack(spacing: 10) {
        Circle()
          .fill(statusDotColor)
          .frame(width: 9, height: 9)
        Text("当前识别通道")
          .layoutPriority(1)
        Spacer(minLength: 8)
        if store.isLoading {
          ProgressView().controlSize(.small)
        } else {
          Text(store.summaryLabel)
            .font(.subheadline)
            .foregroundStyle(store.state.ready ? Color.indigo : Color.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }

      if !store.isSupported {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .padding(.top, 2)
          Text("当前电脑端网关版本暂不支持自定义 STT 配置接口（/v1/voice/settings），请升级 cmgateway 后重试。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      } else {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "waveform")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.indigo)
            .padding(.top, 2)
          Text(
            "语音录制完成后经由配对网关安全中转至所配置的 OpenAI 兼容 /audio/transcriptions 接口；即使在 E2EE 远程中继下也可直连电脑本地 SenseVoice / whisper.cpp，且 API Key 仅以 0600 权限保存在电脑端。"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      }
    } header: {
      Text("引擎状态")
    } footer: {
      if let err = store.syncError, !err.isEmpty {
        Text(err).foregroundStyle(.red)
      }
    }
  }

  private var statusDotColor: Color {
    if !store.isSupported { return .orange }
    if store.state.ready { return .green }
    if store.state.configured { return .orange }
    return .secondary
  }

  // MARK: - 2. Five Quick Presets

  private var presetsSection: some View {
    Section {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(store.state.presets) { preset in
            let isSelected =
              draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
              == preset.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              draftBaseURL = preset.baseUrl
              draftModel = preset.defaultModel
              draftApiKey = ""
              store.clearTestFeedback()
            } label: {
              Text(preset.label)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white : Color.indigo)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                  isSelected ? Color.indigo : Color.indigo.opacity(0.12),
                  in: Capsule()
                )
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.vertical, 3)
      }
    } header: {
      Text("快捷预设")
    } footer: {
      Text("点选预设自动填充 Base URL 与默认模型，可按需修改；本地 SenseVoice 与 whisper.cpp 无需填写 API Key。")
    }
  }

  // MARK: - 3. Endpoint Configuration

  private var endpointConfigSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 6) {
        Text("Base URL")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField("http://127.0.0.1:8000/v1", text: $draftBaseURL)
          .font(.system(size: 13.5, design: .monospaced))
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .environment(\.layoutDirection, .leftToRight)
          .onChange(of: draftBaseURL) { _, _ in
            store.clearTestFeedback()
          }
      }
      .padding(.vertical, 2)

      VStack(alignment: .leading, spacing: 6) {
        Text("模型 ID（可选）")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField("FunAudioLLM/SenseVoiceSmall", text: $draftModel)
          .font(.system(size: 13.5, design: .monospaced))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .environment(\.layoutDirection, .leftToRight)
          .onChange(of: draftModel) { _, _ in
            store.clearTestFeedback()
          }
      }
      .padding(.vertical, 2)

      VStack(alignment: .leading, spacing: 6) {
        Text("语言提示（可选）")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField("留空自动检测，如 zh / en / ja", text: $draftLanguage)
          .font(.system(size: 13.5, design: .monospaced))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .onChange(of: draftLanguage) { _, _ in
            store.clearTestFeedback()
          }
      }
      .padding(.vertical, 2)

      VStack(alignment: .leading, spacing: 6) {
        Text("热词与术语提示（Prompt，可选）")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField(
          "例如：Modex, Codex, SwiftUI, SenseVoice, Go",
          text: $draftPrompt,
          axis: .vertical
        )
        .lineLimit(2...4)
        .font(.system(size: 13.5))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      }
      .padding(.vertical, 2)

      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Text("API Key")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
          Spacer(minLength: 6)
          if let masked = savedMaskedKey, draftApiKey.isEmpty {
            HStack(spacing: 8) {
              Text("已保存 \(masked)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.green)
                .lineLimit(1)
                .truncationMode(.middle)
              Button("清除") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                clearSavedApiKey()
              }
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(.red)
              .buttonStyle(.plain)
              .disabled(isBusy)
            }
          } else if draftApiKey.isEmpty {
            Text(keyOptional ? "本机/局域网选填" : "本域未保存")
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(.secondary)
          }
        }

        HStack(spacing: 8) {
          Group {
            if revealApiKey {
              TextField(apiKeyPlaceholder, text: $draftApiKey)
            } else {
              SecureField(apiKeyPlaceholder, text: $draftApiKey)
            }
          }
          .font(.system(size: 14, design: .monospaced))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .environment(\.layoutDirection, .leftToRight)
          .onChange(of: draftApiKey) { _, _ in
            store.clearTestFeedback()
          }

          if !draftApiKey.isEmpty {
            Button {
              draftApiKey = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
          }

          Button {
            revealApiKey.toggle()
          } label: {
            Image(systemName: revealApiKey ? "eye.slash" : "eye")
              .font(.system(size: 14))
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.vertical, 2)

      HStack(spacing: 12) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          saveConfig(testAfterSave: false)
        } label: {
          HStack(spacing: 5) {
            if store.isSaving {
              ProgressView().controlSize(.small)
            }
            Text("仅保存")
              .font(.system(size: 14, weight: .semibold))
          }
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .disabled(isBusy || draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        Button {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          saveConfig(testAfterSave: true)
        } label: {
          HStack(spacing: 6) {
            if store.isTesting {
              ProgressView().controlSize(.small).tint(.white)
            } else {
              Image(systemName: "waveform.badge.magnifyingglass")
            }
            Text("保存并测试 STT")
              .font(.system(size: 14, weight: .semibold))
              .lineLimit(1)
              .minimumScaleFactor(0.75)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .tint(.indigo)
        .disabled(isBusy || draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .padding(.vertical, 2)

      if let ok = store.lastTestSucceeded, let msg = store.lastTestMessage, !msg.isEmpty {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(ok ? Color.green : Color.red)
            .font(.system(size: 14))
            .padding(.top, 1)
          Text(msg)
            .font(.system(size: 12.5))
            .foregroundStyle(ok ? Color.green : Color.red)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      }
    } header: {
      Text("接口配置")
    } footer: {
      Text("「保存并测试 STT」会由电脑端网关发送 300ms 静音 WAV 探测接口可用性，不回显明文密钥。")
    }
  }

  // MARK: - 4. Trailing Punctuation

  private var trailingPunctuationSection: some View {
    Section {
      Toggle(
        "保留句末标点",
        isOn: Binding(
          get: { store.state.trailingPunctuation },
          set: { next in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
              await store.updateTrailingPunctuation(next, for: device)
            }
          }
        )
      )
      .tint(.indigo)
    } header: {
      Text("句末标点处理")
    } footer: {
      Text("默认关闭：自动去除转写结果末尾的句号、逗号等标点；若连续听写接续上一句，检测到前文末尾无标点时会自动补齐。")
    }
  }

  // MARK: - Helpers

  private func syncDraftFromStore() {
    draftBaseURL = store.state.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    draftModel = store.state.model.trimmingCharacters(in: .whitespacesAndNewlines)
    draftLanguage = store.state.language.trimmingCharacters(in: .whitespacesAndNewlines)
    draftPrompt = store.state.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func saveConfig(testAfterSave: Bool) {
    let trimmedKey = draftApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    Task {
      let ok = await store.saveVoiceSettings(
        for: device,
        baseUrl: draftBaseURL,
        model: draftModel,
        language: draftLanguage,
        prompt: draftPrompt,
        trailingPunctuation: store.state.trailingPunctuation,
        newApiKey: trimmedKey.isEmpty ? nil : trimmedKey,
        clearApiKey: false,
        testConnection: testAfterSave
      )
      if ok {
        draftApiKey = ""
        syncDraftFromStore()
      }
    }
  }

  private func clearSavedApiKey() {
    Task {
      let ok = await store.saveVoiceSettings(
        for: device,
        baseUrl: draftBaseURL,
        model: draftModel,
        language: draftLanguage,
        prompt: draftPrompt,
        trailingPunctuation: store.state.trailingPunctuation,
        newApiKey: nil,
        clearApiKey: true,
        testConnection: false
      )
      if ok {
        draftApiKey = ""
      }
    }
  }
}
