// Adapted from Multigravity's AudioDictationManager, DictationPunctuationEngine,
// and AudioInputSessionPolicy. See ../Multigravity-LICENSE.txt.
import AVFoundation
import Foundation
import Observation
import UIKit
import os

// MARK: - Dictation Punctuation Engine

enum DictationPunctuation {
  private static let strippableTrailingChars: Set<Character> = [
    "。", "，", "、", "；", "：", "？", "！",
    ".", ",", ";", ":", "?", "!",
  ]

  private static let existingBoundaryOrPrefixChars: Set<Character> = [
    "。", "，", "、", "；", "：", "？", "！",
    ".", ",", ";", ":", "?", "!",
    "…", "—", "–", "-", "~", "～",
    "(", "（", "[", "【", "{", "“", "‘", "「", "『", "《", "<",
    "/", "\\", "@", "#", ">", "|",
  ]

  private static let leadingSeparatorChars: Set<Character> = [
    "。", "，", "、", "；", "：", "？", "！",
    ".", ",", ";", ":", "?", "!", "…",
  ]

  private static let asciiPunctuationChars: Set<Character> = [
    ".", ",", ";", ":", "?", "!",
  ]

  struct StripResult: Equatable, Sendable {
    let body: String
    let stripped: String
  }

  static func stripTrailingPunctuation(_ text: String) -> StripResult {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return StripResult(body: "", stripped: "") }
    if trimmed.hasSuffix("..") {
      return StripResult(body: trimmed, stripped: "")
    }
    var idx = trimmed.endIndex
    while idx > trimmed.startIndex {
      let prev = trimmed.index(before: idx)
      let ch = trimmed[prev]
      guard strippableTrailingChars.contains(ch) else { break }
      if ch == ".", prev > trimmed.startIndex, trimmed[trimmed.index(before: prev)] == "." {
        break
      }
      idx = prev
    }
    if idx == trimmed.endIndex {
      return StripResult(body: trimmed, stripped: "")
    }
    let rawBody = String(trimmed[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = String(trimmed[idx...])
    return StripResult(body: rawBody, stripped: stripped)
  }

  static func joinSegments(
    base: String,
    append: String,
    restoredBasePunctuation: String = ""
  ) -> String {
    let trimmedAppend = append.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedBase.isEmpty { return trimmedAppend }
    if trimmedAppend.isEmpty { return trimmedBase }

    if base.hasSuffix(" ") || base.hasSuffix("\t") || base.hasSuffix("\n")
      || append.hasPrefix(" ") || append.hasPrefix("\n")
    {
      return base + append
    }

    if isBareSlashCommand(trimmedBase) {
      return "\(trimmedBase) \(trimmedAppend)"
    }

    guard let lastB = trimmedBase.last, let firstA = trimmedAppend.first else {
      return "\(trimmedBase) \(trimmedAppend)"
    }

    if leadingSeparatorChars.contains(firstA) {
      return "\(trimmedBase)\(trimmedAppend)"
    }

    if existingBoundaryOrPrefixChars.contains(lastB) {
      if asciiPunctuationChars.contains(lastB) && !isCJK(firstA) {
        return "\(trimmedBase) \(trimmedAppend)"
      }
      if isCJK(lastB) || isCJK(firstA) || isOpeningOrPrefixToken(lastB) {
        return "\(trimmedBase)\(trimmedAppend)"
      }
      return "\(trimmedBase) \(trimmedAppend)"
    }

    let restored = restoredBasePunctuation.trimmingCharacters(in: .whitespacesAndNewlines)
    if !restored.isEmpty {
      let needsSpaceAfterRestored =
        restored.last.map { asciiPunctuationChars.contains($0) } == true && !isCJK(firstA)
      return needsSpaceAfterRestored
        ? "\(trimmedBase)\(restored) \(trimmedAppend)"
        : "\(trimmedBase)\(restored)\(trimmedAppend)"
    }

    if containsCJK(trimmedBase) || containsCJK(trimmedAppend) {
      return "\(trimmedBase)。\(trimmedAppend)"
    }
    return "\(trimmedBase). \(trimmedAppend)"
  }

  private static func isBareSlashCommand(_ text: String) -> Bool {
    guard text.hasPrefix("/"), text.count > 1 else { return false }
    for ch in text.dropFirst() {
      if ch.isWhitespace { return false }
      let ok =
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-" || ch == ":")
      if !ok { return false }
    }
    return true
  }

  private static func isOpeningOrPrefixToken(_ ch: Character) -> Bool {
    switch ch {
    case "(", "（", "[", "【", "{", "“", "‘", "「", "『", "《", "<", "/", "\\", "@", "#", ">", "|":
      return true
    default:
      return false
    }
  }

  static func containsCJK(_ text: String) -> Bool {
    text.contains(where: isCJK)
  }

  static func isCJK(_ c: Character) -> Bool {
    guard let scalar = c.unicodeScalars.first else { return false }
    let v = scalar.value
    return (v >= 0x4E00 && v <= 0x9FFF)
      || (v >= 0x3400 && v <= 0x4DBF)
      || (v >= 0x3000 && v <= 0x303F)
      || (v >= 0x3040 && v <= 0x309F)
      || (v >= 0x30A0 && v <= 0x30FF)
      || (v >= 0xFF00 && v <= 0xFFEF)
  }
}

struct DictationTranscriptAssembler: Sendable {
  private(set) var initialRawText: String = ""
  private(set) var recognizedNewSpeech: Bool = false

  private var committedRawText: String = ""
  private var pendingRestoredBasePunctuation: String = ""
  private var currentInterimRaw: String = ""

  private var lastStrippedDisplayText: String = ""
  private var lastStrippedPunctuation: String = ""

  mutating func beginSession(initialText: String) {
    initialRawText = initialText
    recognizedNewSpeech = false
    currentInterimRaw = ""

    let trimmed = initialText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      committedRawText = ""
      pendingRestoredBasePunctuation = ""
    } else if initialText == lastStrippedDisplayText && !lastStrippedPunctuation.isEmpty {
      committedRawText = initialText
      pendingRestoredBasePunctuation = lastStrippedPunctuation
    } else {
      committedRawText = initialText
      pendingRestoredBasePunctuation = ""
    }
  }

  mutating func applyFinal(_ text: String, keepTrailingPunctuation: Bool) -> String? {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return nil }
    if !keepTrailingPunctuation
      && committedRawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && DictationPunctuation.stripTrailingPunctuation(clean).body.isEmpty
    {
      return nil
    }
    recognizedNewSpeech = true
    committedRawText = DictationPunctuation.joinSegments(
      base: committedRawText,
      append: clean,
      restoredBasePunctuation: pendingRestoredBasePunctuation
    )
    pendingRestoredBasePunctuation = ""
    currentInterimRaw = ""
    return formatOutput(
      raw: committedRawText, keepTrailingPunctuation: keepTrailingPunctuation,
      updateCrossSessionCache: true)
  }

  func currentDisplayText(keepTrailingPunctuation: Bool) -> String {
    guard recognizedNewSpeech else { return initialRawText }
    let fullRaw =
      currentInterimRaw.isEmpty
      ? committedRawText
      : DictationPunctuation.joinSegments(
        base: committedRawText,
        append: currentInterimRaw,
        restoredBasePunctuation: pendingRestoredBasePunctuation
      )
    if keepTrailingPunctuation { return fullRaw }
    return DictationPunctuation.stripTrailingPunctuation(fullRaw).body
  }

  mutating func cancelSession() -> String {
    recognizedNewSpeech = false
    currentInterimRaw = ""
    committedRawText =
      initialRawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : initialRawText
    pendingRestoredBasePunctuation = ""
    return initialRawText
  }

  private mutating func formatOutput(
    raw: String,
    keepTrailingPunctuation: Bool,
    updateCrossSessionCache: Bool
  ) -> String {
    if keepTrailingPunctuation {
      if updateCrossSessionCache {
        lastStrippedDisplayText = ""
        lastStrippedPunctuation = ""
      }
      return raw
    }
    let stripped = DictationPunctuation.stripTrailingPunctuation(raw)
    if updateCrossSessionCache {
      lastStrippedDisplayText = stripped.body
      lastStrippedPunctuation = stripped.stripped
    }
    return stripped.body
  }
}

// MARK: - Shared Audio Session Policy & Multi-Channel-Safe PCM16 Converter

enum ModexAudioSessionCategoryKind: String, Equatable, Sendable {
  case playAndRecord
  case record

  var avCategory: AVAudioSession.Category {
    switch self {
    case .playAndRecord: return .playAndRecord
    case .record: return .record
    }
  }
}

enum ModexAudioSessionModeKind: String, Equatable, Sendable {
  case measurement
  case voiceChat
  case `default`

  var avMode: AVAudioSession.Mode {
    switch self {
    case .measurement: return .measurement
    case .voiceChat: return .voiceChat
    case .default: return .default
    }
  }
}

struct ModexAudioSessionProfile: Equatable, Sendable {
  let category: ModexAudioSessionCategoryKind
  let mode: ModexAudioSessionModeKind
  let allowDefaultToSpeaker: Bool
  let allowBluetoothHFP: Bool
  let allowBluetoothA2DP: Bool
  let preferBuiltInMic: Bool
  let settleDelayMs: Int
  let label: String

  var avCategoryOptions: AVAudioSession.CategoryOptions {
    var opts: AVAudioSession.CategoryOptions = []
    if category == .playAndRecord && allowDefaultToSpeaker {
      opts.insert(.defaultToSpeaker)
    }
    if allowBluetoothHFP {
      opts.insert(.allowBluetoothHFP)
    }
    if category == .playAndRecord && allowBluetoothA2DP {
      opts.insert(.allowBluetoothA2DP)
    }
    return opts
  }
}

enum ModexAudioSessionPolicy {
  static let dictationProfiles: [ModexAudioSessionProfile] = [
    ModexAudioSessionProfile(
      category: .playAndRecord, mode: .measurement,
      allowDefaultToSpeaker: true, allowBluetoothHFP: true, allowBluetoothA2DP: false,
      preferBuiltInMic: false, settleDelayMs: 80, label: "playAndRecord/measurement/btHFP"),
    ModexAudioSessionProfile(
      category: .playAndRecord, mode: .default,
      allowDefaultToSpeaker: true, allowBluetoothHFP: true, allowBluetoothA2DP: false,
      preferBuiltInMic: false, settleDelayMs: 60, label: "playAndRecord/default/btHFP"),
    ModexAudioSessionProfile(
      category: .playAndRecord, mode: .default,
      allowDefaultToSpeaker: true, allowBluetoothHFP: false, allowBluetoothA2DP: false,
      preferBuiltInMic: true, settleDelayMs: 60, label: "playAndRecord/default/builtIn"),
    ModexAudioSessionProfile(
      category: .record, mode: .default,
      allowDefaultToSpeaker: false, allowBluetoothHFP: false, allowBluetoothA2DP: false,
      preferBuiltInMic: true, settleDelayMs: 80, label: "record/default/builtIn"),
  ]

  static let voiceCallProfiles: [ModexAudioSessionProfile] = [
    ModexAudioSessionProfile(
      category: .playAndRecord, mode: .voiceChat,
      allowDefaultToSpeaker: true, allowBluetoothHFP: true, allowBluetoothA2DP: true,
      preferBuiltInMic: false, settleDelayMs: 80, label: "playAndRecord/voiceChat/bt"),
    ModexAudioSessionProfile(
      category: .playAndRecord, mode: .voiceChat,
      allowDefaultToSpeaker: true, allowBluetoothHFP: false, allowBluetoothA2DP: false,
      preferBuiltInMic: true, settleDelayMs: 80, label: "playAndRecord/voiceChat/builtIn"),
    ModexAudioSessionProfile(
      category: .playAndRecord, mode: .default,
      allowDefaultToSpeaker: true, allowBluetoothHFP: false, allowBluetoothA2DP: false,
      preferBuiltInMic: true, settleDelayMs: 80, label: "playAndRecord/default/builtIn"),
  ]

  static func shouldDeactivateOwnedSession(
    ownedCategory: ModexAudioSessionCategoryKind?,
    ownedMode: ModexAudioSessionModeKind?,
    session: AVAudioSession
  ) -> Bool {
    guard let ownedCategory, let ownedMode else { return false }
    let currentCat: ModexAudioSessionCategoryKind? = {
      switch session.category {
      case .playAndRecord: return .playAndRecord
      case .record: return .record
      default: return nil
      }
    }()
    let currentMode: ModexAudioSessionModeKind? = {
      switch session.mode {
      case .measurement: return .measurement
      case .voiceChat: return .voiceChat
      case .default: return .default
      default: return nil
      }
    }()
    return ownedCategory == currentCat && ownedMode == currentMode
  }
}

extension AVAudioSession {
  @discardableResult
  func modexApplyPreferredBuiltInMicIfNeeded(forceBuiltIn: Bool) -> Bool {
    guard forceBuiltIn || currentRoute.inputs.isEmpty else { return false }
    guard let builtIn = availableInputs?.first(where: { $0.portType == .builtInMic }) else {
      return false
    }
    do {
      try setPreferredInput(builtIn)
      return true
    } catch {
      return false
    }
  }
}

extension AVAudioInputNode {
  func modexResolvedTapFormat(
    voiceProcessingEnabled: Bool,
    allowSettleRetry: Bool
  ) -> AVAudioFormat? {
    let outFmt = outputFormat(forBus: 0)
    let inFmt = inputFormat(forBus: 0)
    let outValid = outFmt.sampleRate.isFinite && outFmt.sampleRate > 0 && outFmt.channelCount > 0
    let inValid = inFmt.sampleRate.isFinite && inFmt.sampleRate > 0 && inFmt.channelCount > 0
    if voiceProcessingEnabled {
      if outValid { return outFmt }
      if inValid { return inFmt }
      return nil
    }
    if outValid && inValid {
      if abs(outFmt.sampleRate - inFmt.sampleRate) < 1.0 { return outFmt }
      return allowSettleRetry ? nil : inFmt
    }
    if outValid { return outFmt }
    if inValid { return inFmt }
    return nil
  }
}

/// Multi-channel-safe PCM16 mono converter for `AVAudioEngine.inputNode` tap buffers.
final class ModexMonoPCM16Converter {
  private let targetFormat: AVAudioFormat
  private var directConverter: AVAudioConverter?
  private var monoInputFormat: AVAudioFormat?
  private var monoConverter: AVAudioConverter?

  init?(from inputFormat: AVAudioFormat, to targetFormat: AVAudioFormat) {
    self.targetFormat = targetFormat
    if !configure(for: inputFormat) { return nil }
  }

  @discardableResult
  func rebuild(for inputFormat: AVAudioFormat) -> Bool {
    configure(for: inputFormat)
  }

  func reset() {
    directConverter?.reset()
    monoConverter?.reset()
  }

  private func configure(for inputFormat: AVAudioFormat) -> Bool {
    directConverter = nil
    monoInputFormat = nil
    monoConverter = nil
    guard inputFormat.sampleRate.isFinite, inputFormat.sampleRate > 0, inputFormat.channelCount > 0
    else { return false }

    if inputFormat.channelCount <= 2,
      let direct = AVAudioConverter(from: inputFormat, to: targetFormat)
    {
      directConverter = direct
      return true
    }
    if inputFormat.commonFormat == .pcmFormatFloat32,
      let monoFmt = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate,
        channels: 1, interleaved: false),
      let conv = AVAudioConverter(from: monoFmt, to: targetFormat)
    {
      monoInputFormat = monoFmt
      monoConverter = conv
      return true
    }
    if let direct = AVAudioConverter(from: inputFormat, to: targetFormat) {
      directConverter = direct
      return true
    }
    return false
  }

  func convert(buffer: AVAudioPCMBuffer) -> (
    buffer: AVAudioPCMBuffer?, status: AVAudioConverterOutputStatus, error: NSError?
  ) {
    guard buffer.frameLength > 0, buffer.format.sampleRate.isFinite, buffer.format.sampleRate > 0
    else {
      return (nil, .error, nil)
    }
    let sourceBuffer: AVAudioPCMBuffer
    let activeConverter: AVAudioConverter
    if let direct = directConverter {
      sourceBuffer = buffer
      activeConverter = direct
    } else if let monoFmt = monoInputFormat, let conv = monoConverter {
      guard let downmixed = Self.downmixFloat32ToMono(buffer: buffer, monoFormat: monoFmt) else {
        return (nil, .error, nil)
      }
      sourceBuffer = downmixed
      activeConverter = conv
    } else {
      return (nil, .error, nil)
    }

    let ratio = targetFormat.sampleRate / max(1.0, sourceBuffer.format.sampleRate)
    let cap = AVAudioFrameCount(max(256, Int(Double(sourceBuffer.frameLength) * ratio) + 64))
    guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else {
      return (nil, .error, nil)
    }

    var err: NSError?
    var consumed = false
    let status = activeConverter.convert(to: outBuf, error: &err) { _, outStatus in
      if consumed {
        outStatus.pointee = .noDataNow
        return nil
      }
      consumed = true
      outStatus.pointee = .haveData
      return sourceBuffer
    }
    return (outBuf, status, err)
  }

  private static func downmixFloat32ToMono(
    buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat
  ) -> AVAudioPCMBuffer? {
    let frameCount = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    guard frameCount > 0, channelCount > 0,
      let monoBuf = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
      let dst = monoBuf.floatChannelData?[0]
    else { return nil }
    monoBuf.frameLength = buffer.frameLength

    if buffer.format.isInterleaved {
      guard let src = buffer.floatChannelData?[0] else { return nil }
      for i in 0..<frameCount { dst[i] = src[i * channelCount] }
      return monoBuf
    }
    guard let channels = buffer.floatChannelData else { return nil }
    if channelCount == 1 {
      memcpy(dst, channels[0], frameCount * MemoryLayout<Float>.size)
      return monoBuf
    }
    if channelCount == 2 {
      let c0 = channels[0]
      let c1 = channels[1]
      for i in 0..<frameCount { dst[i] = (c0[i] + c1[i]) * 0.5 }
      return monoBuf
    }
    var activeIndices: [Int] = []
    for ch in 0..<channelCount {
      let ptr = channels[ch]
      var hasSignal = false
      for i in 0..<frameCount where abs(ptr[i]) > 1e-6 {
        hasSignal = true
        break
      }
      if hasSignal { activeIndices.append(ch) }
    }
    if activeIndices.isEmpty {
      memset(dst, 0, frameCount * MemoryLayout<Float>.size)
      return monoBuf
    }
    let invScale = 1.0 / Float(activeIndices.count)
    for i in 0..<frameCount {
      var sum: Float = 0
      for ch in activeIndices { sum += channels[ch][i] }
      dst[i] = sum * invScale
    }
    return monoBuf
  }
}

// MARK: - Dictation Flush Result & Trigger Source

enum ModexDictationTriggerSource: Equatable {
  case none
  case voiceButton
  case inputBox
  case inlineMic
}

struct DictationFlushResult: Sendable {
  let text: String
  let recognizedNewSpeech: Bool
  let failed: Bool
  let completedCleanly: Bool
  let userEditedManually: Bool

  /// Strict auto-send guard: never auto-send on error, cancellation, timeout, empty text, or manual edit.
  var canAutoSend: Bool {
    !failed
      && completedCleanly
      && !userEditedManually
      && recognizedNewSpeech
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

// MARK: - Thread-Safe PCM16 Collector & Audio Capture Runtime

private final class ModexPCMCollector: @unchecked Sendable {
  // 9.5 MiB cap (~300s of 16kHz mono PCM16, safely below gateway's 10 MiB / E2EE 16 MiB caps).
  private static let maxPCMBytes = 9_500_000

  private struct State {
    var buffer = Data()
    var lastMeterUptime: TimeInterval = 0
    var pendingMeterLevel: CGFloat = 0
  }

  private let lock = OSAllocatedUnfairLock(initialState: State())

  func reset() {
    lock.withLock { st in
      st.buffer.removeAll(keepingCapacity: true)
      st.lastMeterUptime = 0
      st.pendingMeterLevel = 0
    }
  }

  func append(_ data: Data) {
    guard !data.isEmpty else { return }
    lock.withLock { st in
      let remaining = Self.maxPCMBytes - st.buffer.count
      guard remaining > 0 else { return }
      if data.count <= remaining {
        st.buffer.append(data)
      } else {
        st.buffer.append(data.prefix(remaining))
      }
    }
  }

  func drain() -> Data {
    lock.withLock { st in
      let out = st.buffer
      st.buffer.removeAll(keepingCapacity: false)
      st.pendingMeterLevel = 0
      return out
    }
  }

  func recordAndConsumeMeter(
    _ level: CGFloat, now: TimeInterval, minInterval: TimeInterval = 0.055
  ) -> CGFloat? {
    lock.withLock { st in
      if level > st.pendingMeterLevel { st.pendingMeterLevel = level }
      guard now - st.lastMeterUptime >= minInterval else { return nil }
      st.lastMeterUptime = now
      let emitted = st.pendingMeterLevel
      st.pendingMeterLevel = 0
      return emitted
    }
  }
}

private final class ModexDictationAudioRuntime: @unchecked Sendable {
  private struct LockState {
    var intendedGeneration: UInt64 = 0
    var hasEngine = false
  }

  private static let logger = Logger(subsystem: "com.example.codexmobile", category: "dictation")
  private let queue = DispatchQueue(label: "com.modex.dictation.audio", qos: .userInteractive)
  private let stateLock = OSAllocatedUnfairLock(initialState: LockState())
  private var audioEngine: AVAudioEngine?
  private var isSessionActive = false
  private var ownedCategory: ModexAudioSessionCategoryKind?
  private var ownedMode: ModexAudioSessionModeKind?
  private var didOverridePreferredInput = false

  var hasActiveEngine: Bool {
    stateLock.withLock { $0.hasEngine }
  }

  private func isIntended(_ generation: UInt64) -> Bool {
    stateLock.withLock { $0.intendedGeneration == generation }
  }

  func startCapture(
    generation: UInt64,
    collector: ModexPCMCollector,
    onMeterLevel: @escaping @Sendable (CGFloat) -> Void,
    onFailure: @escaping @Sendable (String) -> Void
  ) {
    stateLock.withLock { $0.intendedGeneration = generation }
    queue.async { [weak self] in
      guard let self, self.isIntended(generation) else { return }
      self.activateAndBuildEngineOnQueue(
        generation: generation,
        collector: collector,
        onMeterLevel: onMeterLevel,
        onFailure: onFailure
      )
    }
  }

  func stopCapture(completion: (@Sendable () -> Void)? = nil) {
    stateLock.withLock { st in
      st.intendedGeneration = 0
      st.hasEngine = false
    }
    queue.async { [weak self] in
      guard let self else {
        completion?()
        return
      }
      self.teardownEngineOnQueue()
      self.deactivateSessionIfOwnedOnQueue()
      completion?()
    }
  }

  func stopForDeinit() {
    stateLock.withLock { st in
      st.intendedGeneration = 0
      st.hasEngine = false
    }
    queue.async {
      self.teardownEngineOnQueue()
      self.deactivateSessionIfOwnedOnQueue()
    }
  }

  private func activateAndBuildEngineOnQueue(
    generation: UInt64,
    collector: ModexPCMCollector,
    onMeterLevel: @escaping @Sendable (CGFloat) -> Void,
    onFailure: @escaping @Sendable (String) -> Void
  ) {
    teardownEngineOnQueue()
    guard
      let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)
    else {
      deactivateSessionIfOwnedOnQueue()
      if isIntended(generation) { onFailure(String(localized: "不支持 16kHz PCM 音频格式")) }
      return
    }

    let session = AVAudioSession.sharedInstance()
    var lastError: Error?

    for profile in ModexAudioSessionPolicy.dictationProfiles {
      guard isIntended(generation) else {
        deactivateSessionIfOwnedOnQueue()
        return
      }
      do {
        try session.setCategory(
          profile.category.avCategory, mode: profile.mode.avMode, options: profile.avCategoryOptions
        )
        if profile.preferBuiltInMic {
          if session.modexApplyPreferredBuiltInMicIfNeeded(forceBuiltIn: true) {
            didOverridePreferredInput = true
          }
        } else if didOverridePreferredInput {
          didOverridePreferredInput = false
          try? session.setPreferredInput(nil)
        }
        try session.setActive(true)
        isSessionActive = true
        ownedCategory = profile.category
        ownedMode = profile.mode
      } catch {
        lastError = error
        continue
      }

      for attempt in 0..<2 {
        guard isIntended(generation) else {
          deactivateSessionIfOwnedOnQueue()
          return
        }
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        guard
          let hwFormat = inputNode.modexResolvedTapFormat(
            voiceProcessingEnabled: false, allowSettleRetry: attempt == 0)
        else {
          if attempt == 0 {
            if !profile.preferBuiltInMic,
              session.modexApplyPreferredBuiltInMicIfNeeded(forceBuiltIn: false)
            {
              didOverridePreferredInput = true
            }
            Thread.sleep(forTimeInterval: Double(profile.settleDelayMs) / 1000.0)
            continue
          }
          break
        }

        guard let converter = ModexMonoPCM16Converter(from: hwFormat, to: targetFormat) else {
          break
        }

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { buffer, _ in
          let result = converter.convert(buffer: buffer)
          guard result.status != .error, result.error == nil,
            let outBuf = result.buffer, outBuf.frameLength > 0,
            let ch = outBuf.int16ChannelData?[0]
          else {
            if !converter.rebuild(for: buffer.format) { converter.reset() }
            return
          }
          let frameCount = Int(outBuf.frameLength)
          let byteCount = frameCount * MemoryLayout<Int16>.size
          collector.append(Data(bytes: ch, count: byteCount))

          var sumSquares: Float = 0
          var peakAbs: Float = 0
          for i in 0..<frameCount {
            let sample = Float(ch[i]) / 32768.0
            let absSample = abs(sample)
            if absSample > peakAbs { peakAbs = absSample }
            sumSquares += sample * sample
          }
          let rms = sqrt(sumSquares / Float(max(1, frameCount)))
          let sampleLevel = ModexAudioDictationManager.normalizedMeterLevel(
            rms: rms, peak: peakAbs)
          if let level = collector.recordAndConsumeMeter(
            sampleLevel, now: ProcessInfo.processInfo.systemUptime)
          {
            onMeterLevel(level)
          }
        }

        guard isIntended(generation) else {
          inputNode.removeTap(onBus: 0)
          deactivateSessionIfOwnedOnQueue()
          return
        }

        do {
          engine.prepare()
          try engine.start()
          audioEngine = engine
          stateLock.withLock { $0.hasEngine = true }
          return
        } catch {
          inputNode.removeTap(onBus: 0)
          engine.stop()
          lastError = error
          break
        }
      }
    }

    Self.logger.error("Dictation audio exhausted all fallback profiles")
    deactivateSessionIfOwnedOnQueue()
    if isIntended(generation) {
      let granted = AVAudioApplication.shared.recordPermission == .granted
      if !granted {
        onFailure(String(localized: "麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。"))
      } else if let lastError {
        onFailure(String(localized: "启动麦克风失败：\(lastError.localizedDescription)"))
      } else {
        onFailure(String(localized: "当前麦克风不可用，请检查蓝牙或系统音频设备后重试。"))
      }
    }
  }

  private func teardownEngineOnQueue() {
    if let engine = audioEngine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      audioEngine = nil
    }
    stateLock.withLock { $0.hasEngine = false }
  }

  private func deactivateSessionIfOwnedOnQueue() {
    let session = AVAudioSession.sharedInstance()
    let shouldDeactivate =
      isSessionActive
      && ModexAudioSessionPolicy.shouldDeactivateOwnedSession(
        ownedCategory: ownedCategory, ownedMode: ownedMode, session: session)
    isSessionActive = false
    ownedCategory = nil
    ownedMode = nil
    if didOverridePreferredInput {
      didOverridePreferredInput = false
      try? session.setPreferredInput(nil)
    }
    if shouldDeactivate {
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
  }
}

// MARK: - ModexAudioDictationManager (HTTP + E2EE Parity via POST /v1/audio/dictate)

@MainActor
@Observable
final class ModexAudioDictationManager {
  private(set) var isDictating = false
  private(set) var isFinalizing = false
  private(set) var soundLevels: [CGFloat] = Array(repeating: idleSoundLevel, count: waveformBarCount)
  var triggerSource: ModexDictationTriggerSource = .none
  var isHoldToTalkActive = false
  var isCancellingHold = false

  private static let waveformBarCount = 16
  private static let idleSoundLevel: CGFloat = 0.0
  // Minimum 150ms of 16kHz mono Int16 audio (4800 bytes) to avoid accidental sub-tap empty uploads.
  private static let minSpeechBytes = 4800

  @ObservationIgnored private let audioRuntime = ModexDictationAudioRuntime()
  @ObservationIgnored private let pcmCollector = ModexPCMCollector()
  @ObservationIgnored private var uploadTask: Task<Void, Never>?
  @ObservationIgnored private var permissionTask: Task<Void, Never>?
  @ObservationIgnored private var finalizeWaiters: [CheckedContinuation<DictationFlushResult, Never>] =
    []
  @ObservationIgnored private var backgroundObserver: NSObjectProtocol?

  private var sessionGeneration: UInt64 = 0
  private var activeDevice: Device?
  private var failedInSession = false
  private var receivedServerComplete = false
  private var readCurrentText: (() -> String)?
  private var lastWrittenText: String?
  private var userEditedManuallyInSession = false
  private var onTranscriptUpdate: ((String) -> Void)?
  private var onError: ((String) -> Void)?
  private var transcriptAssembler = DictationTranscriptAssembler()

  private var keepTrailingPunctuation: Bool {
    let defaults = UserDefaults.standard
    if let raw = defaults.string(forKey: "voice.trailingPunctuation") {
      let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if lower == "keep" || lower == "true" || lower == "1" { return true }
      if lower == "strip" || lower == "false" || lower == "0" { return false }
    }
    return defaults.bool(forKey: "voice.trailingPunctuation")
  }

  /// Best-effort sync of gateway `trailingPunctuation` ("keep"|"strip") into UserDefaults.
  func syncTrailingPunctuationPreference(device: Device) {
    struct VoiceSettingsLite: Decodable {
      let trailingPunctuation: String?
    }
    Task { @MainActor in
      guard let data = try? await API.request(device, path: "voice/settings", method: "GET", timeout: 8),
        let decoded = try? JSONDecoder().decode(VoiceSettingsLite.self, from: data),
        let mode = decoded.trailingPunctuation?.trimmingCharacters(in: .whitespacesAndNewlines)
          .lowercased(),
        mode == "keep" || mode == "strip"
      else { return }
      UserDefaults.standard.set(mode, forKey: "voice.trailingPunctuation")
    }
  }

  var currentMergedText: String {
    transcriptAssembler.currentDisplayText(keepTrailingPunctuation: keepTrailingPunctuation)
  }

  init() {
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.isDictating || self.isFinalizing else { return }
        self.cancel()
      }
    }
  }

  deinit {
    if let observer = backgroundObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    permissionTask?.cancel()
    uploadTask?.cancel()
    audioRuntime.stopForDeinit()
    for waiter in finalizeWaiters {
      waiter.resume(
        returning: DictationFlushResult(
          text: "", recognizedNewSpeech: false, failed: true, completedCleanly: false,
          userEditedManually: false))
    }
    finalizeWaiters.removeAll()
  }

  func start(
    device: Device,
    initialText: String = "",
    triggerSource: ModexDictationTriggerSource = .voiceButton,
    isHoldToTalk: Bool = false,
    readCurrentText: (() -> String)? = nil,
    onTranscriptUpdate: @escaping (String) -> Void,
    onError: @escaping (String) -> Void
  ) {
    if isDictating { return }
    if isFinalizing || uploadTask != nil || permissionTask != nil {
      finishSession(expectedGeneration: sessionGeneration, failed: false, completedCleanly: false)
    }

    sessionGeneration &+= 1
    let activeGen = sessionGeneration

    transcriptAssembler.beginSession(initialText: initialText)
    activeDevice = device
    failedInSession = false
    receivedServerComplete = false
    self.readCurrentText = readCurrentText
    lastWrittenText = initialText
    userEditedManuallyInSession = false
    self.onTranscriptUpdate = onTranscriptUpdate
    self.onError = onError

    pcmCollector.reset()
    soundLevels = Array(repeating: Self.idleSoundLevel, count: Self.waveformBarCount)
    self.triggerSource = triggerSource
    self.isHoldToTalkActive = isHoldToTalk
    self.isCancellingHold = false
    self.isFinalizing = false

    switch AVAudioApplication.shared.recordPermission {
    case .granted:
      isDictating = true
      launchCapture(generation: activeGen)

    case .denied:
      isDictating = false
      self.triggerSource = .none
      self.isHoldToTalkActive = false
      onError(String(localized: "麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。"))
      finishSession(expectedGeneration: activeGen, failed: true, completedCleanly: false)

    case .undetermined:
      isDictating = true
      permissionTask?.cancel()
      permissionTask = Task { @MainActor [weak self] in
        let granted = await AVAudioApplication.requestRecordPermission()
        guard let self, !Task.isCancelled, self.sessionGeneration == activeGen else { return }
        if granted {
          if self.isDictating {
            self.launchCapture(generation: activeGen)
          }
        } else {
          self.onError?(String(localized: "麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。"))
          self.finishSession(expectedGeneration: activeGen, failed: true, completedCleanly: false)
        }
      }

    @unknown default:
      isDictating = true
      launchCapture(generation: activeGen)
    }
  }

  private func launchCapture(generation: UInt64) {
    audioRuntime.startCapture(
      generation: generation,
      collector: pcmCollector,
      onMeterLevel: { [weak self] level in
        Task { @MainActor [weak self] in
          self?.pushSoundLevel(level, expectedGeneration: generation)
        }
      },
      onFailure: { [weak self] message in
        Task { @MainActor [weak self] in
          guard let self, self.sessionGeneration == generation else { return }
          self.onError?(message)
          self.finishSession(expectedGeneration: generation, failed: true, completedCleanly: false)
        }
      }
    )
  }

  func cancel() {
    // Leaving the composer also calls cancel after a completed transcription or send.
    let restore = (isDictating || isFinalizing) && !hasUserEditedTarget()
    let restoreText = transcriptAssembler.cancelSession()
    let callback = restore ? onTranscriptUpdate : nil
    onTranscriptUpdate = nil
    sessionGeneration &+= 1
    permissionTask?.cancel()
    permissionTask = nil
    uploadTask?.cancel()
    uploadTask = nil
    failedInSession = false
    receivedServerComplete = false
    userEditedManuallyInSession = false
    lastWrittenText = nil
    readCurrentText = nil
    isDictating = false
    isFinalizing = false
    triggerSource = .none
    isHoldToTalkActive = false
    isCancellingHold = false
    soundLevels = Array(repeating: Self.idleSoundLevel, count: Self.waveformBarCount)
    pcmCollector.reset()
    audioRuntime.stopCapture()
    callback?(restoreText)
    resumeWaiters(
      with: DictationFlushResult(
        text: restoreText, recognizedNewSpeech: false, failed: false,
        completedCleanly: false, userEditedManually: false))
  }

  func stop() {
    guard isDictating || audioRuntime.hasActiveEngine || permissionTask != nil else { return }
    let activeGen = sessionGeneration
    permissionTask?.cancel()
    permissionTask = nil
    isDictating = false
    isHoldToTalkActive = false
    isCancellingHold = false
    soundLevels = Array(repeating: Self.idleSoundLevel, count: Self.waveformBarCount)

    guard let device = activeDevice else {
      audioRuntime.stopCapture()
      finishSession(expectedGeneration: activeGen, failed: true, completedCleanly: false)
      return
    }

    isFinalizing = true
    let collector = pcmCollector
    audioRuntime.stopCapture { [weak self] in
      let pcmData = collector.drain()
      Task { @MainActor [weak self] in
        guard let self, self.sessionGeneration == activeGen else { return }
        self.uploadRecordedAudio(pcmData, device: device, generation: activeGen)
      }
    }
  }

  func stopAndFlushResult(timeoutSeconds: Double = 45.0) async -> DictationFlushResult {
    if !isDictating && !isFinalizing && !audioRuntime.hasActiveEngine && uploadTask == nil {
      return currentFlushResult()
    }
    let gen = sessionGeneration
    if hasUserEditedTarget() {
      cancel()
      return currentFlushResult()
    }
    if isDictating || audioRuntime.hasActiveEngine || permissionTask != nil {
      stop()
    }
    if !isFinalizing {
      return currentFlushResult()
    }
    if Task.isCancelled {
      finishSession(expectedGeneration: gen, failed: false, completedCleanly: false)
      return currentFlushResult()
    }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled || !isFinalizing {
          continuation.resume(returning: currentFlushResult())
          return
        }
        finalizeWaiters.append(continuation)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
          guard let self, self.sessionGeneration == gen, self.isFinalizing else { return }
          self.uploadTask?.cancel()
          self.onError?(String(localized: "语音识别超时，请重试。"))
          self.finishSession(expectedGeneration: gen, failed: true, completedCleanly: false)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, self.sessionGeneration == gen else { return }
        self.uploadTask?.cancel()
        self.finishSession(expectedGeneration: gen, failed: false, completedCleanly: false)
      }
    }
  }

  private func uploadRecordedAudio(_ pcmData: Data, device: Device, generation: UInt64) {
    guard sessionGeneration == generation else { return }
    guard pcmData.count >= Self.minSpeechBytes else {
      finishSession(expectedGeneration: generation, failed: false, completedCleanly: false)
      return
    }

    struct DictateReply: Decodable {
      let text: String?
      let transcript: String?
      let latencyMs: Int?
      let silent: Bool?
      let error: String?
    }

    uploadTask?.cancel()
    uploadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let data = try await API.request(
          device,
          path: "audio/dictate",
          method: "POST",
          body: pcmData,
          contentType: "audio/pcm;rate=16000",
          timeout: 45
        )
        guard !Task.isCancelled, self.sessionGeneration == generation else { return }
        let reply = try? JSONDecoder().decode(DictateReply.self, from: data)
        if let err = reply?.error?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
          self.onError?(err)
          self.finishSession(expectedGeneration: generation, failed: true, completedCleanly: false)
          return
        }
        let rawText = (reply?.text ?? reply?.transcript ?? "").trimmingCharacters(
          in: .whitespacesAndNewlines)
        if !rawText.isEmpty {
          if let merged = self.transcriptAssembler.applyFinal(
            rawText, keepTrailingPunctuation: self.keepTrailingPunctuation)
          {
            self.emitTranscriptUpdate(merged)
          }
        }
        self.finishSession(expectedGeneration: generation, failed: false, completedCleanly: true)
      } catch is CancellationError {
        self.finishSession(expectedGeneration: generation, failed: false, completedCleanly: false)
      } catch let linkErr as LinkFailure {
        guard self.sessionGeneration == generation else { return }
        let msg: String
        switch linkErr {
        case .rejected:
          msg = String(localized: "尚未配置语音识别引擎或网关不支持语音转文字，请先在「设置 → 输入与交互 → 语音识别引擎」完成配置。")
        case .offline:
          msg = String(localized: "无法连接电脑网关，请检查网络后重试。")
        default:
          msg = String(localized: "语音识别失败：\(linkErr.localizedDescription)")
        }
        self.onError?(msg)
        self.finishSession(expectedGeneration: generation, failed: true, completedCleanly: false)
      } catch {
        guard self.sessionGeneration == generation else { return }
        self.onError?(String(localized: "语音识别失败：\(error.localizedDescription)"))
        self.finishSession(expectedGeneration: generation, failed: true, completedCleanly: false)
      }
    }
  }

  private func finishSession(
    expectedGeneration: UInt64, failed: Bool, completedCleanly: Bool
  ) {
    guard expectedGeneration == sessionGeneration else { return }
    if failed { failedInSession = true }
    if completedCleanly { receivedServerComplete = true }
    uploadTask = nil
    permissionTask?.cancel()
    permissionTask = nil
    isDictating = false
    isFinalizing = false
    triggerSource = .none
    isHoldToTalkActive = false
    isCancellingHold = false
    soundLevels = Array(repeating: Self.idleSoundLevel, count: Self.waveformBarCount)
    resumeWaiters(with: currentFlushResult())
  }

  private func hasUserEditedTarget() -> Bool {
    if userEditedManuallyInSession { return true }
    guard let readCurrentText, let expected = lastWrittenText else { return false }
    if readCurrentText() != expected {
      userEditedManuallyInSession = true
      return true
    }
    return false
  }

  private func emitTranscriptUpdate(_ fullText: String) {
    guard !hasUserEditedTarget() else { return }
    lastWrittenText = fullText
    onTranscriptUpdate?(fullText)
  }

  private func currentFlushResult() -> DictationFlushResult {
    let edited = hasUserEditedTarget()
    return DictationFlushResult(
      text: currentMergedText,
      recognizedNewSpeech: transcriptAssembler.recognizedNewSpeech,
      failed: failedInSession,
      completedCleanly: receivedServerComplete && !failedInSession && !edited,
      userEditedManually: edited
    )
  }

  private func resumeWaiters(with result: DictationFlushResult) {
    guard !finalizeWaiters.isEmpty else { return }
    let waiters = finalizeWaiters
    finalizeWaiters.removeAll()
    for waiter in waiters {
      waiter.resume(returning: result)
    }
  }

  nonisolated static func normalizedMeterLevel(rms: Float, peak: Float) -> CGFloat {
    let energy = max(rms, peak * 0.45)
    guard energy > 1e-6 else { return 0 }
    let db = 20.0 * log10(Double(energy))
    let minDb = -52.0
    let maxDb = -14.0
    let clamped = max(minDb, min(maxDb, db))
    let normalized = (clamped - minDb) / (maxDb - minDb)
    let shaped = pow(normalized, 1.15)
    return CGFloat(min(1.0, max(0.0, shaped)))
  }

  private func pushSoundLevel(_ level: CGFloat, expectedGeneration: UInt64) {
    guard isDictating, expectedGeneration == sessionGeneration else { return }
    var next = soundLevels
    if !next.isEmpty { next.removeFirst() }
    next.append(level)
    soundLevels = next
  }
}
