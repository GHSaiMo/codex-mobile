// Experimental Codex Realtime Voice full-duplex audio & SSE/NDJSON bridge manager.
// Audio capture/playback pipeline adapted from Multigravity's VoiceCallManager.
// See ../Multigravity-LICENSE.txt.
import AVFoundation
import CryptoKit
import Foundation
import Observation
import Security
import SwiftUI
import UIKit
import os

// MARK: - Realtime Pinned TLS Delegate (Matches Connection.swift Leaf-Cert Pinning)

private final class RealtimePinnedSessionDelegate: NSObject, URLSessionTaskDelegate,
  @unchecked Sendable
{
  let fingerprint: String
  init(_ pin: String) { self.fingerprint = pin }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    ModexPinnedTrust.handleChallenge(
      challenge, fingerprint: fingerprint, completionHandler: completionHandler)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    urlSession(session, didReceive: challenge, completionHandler: completionHandler)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

private final class RealtimeNoRedirectDelegate: NSObject, URLSessionTaskDelegate,
  @unchecked Sendable
{
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

// MARK: - Realtime Wire Models

private struct RealtimeStartRequest: Encodable {
  let thread: String
  let outputModality: String
}

private struct RealtimeStartReply: Decodable {
  let sessionId: String?
  let session_id: String?
  let error: String?

  var resolvedSessionID: String {
    (sessionId ?? session_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private struct RealtimeAudioUploadRequest: Encodable {
  let sessionId: String
  let data: String
  let sampleRate: Int
  let numChannels: Int
  let samplesPerChannel: Int
}

private struct RealtimeTextUploadRequest: Encodable {
  let sessionId: String
  let text: String
  let role: String
}

private struct RealtimeStopRequest: Encodable {
  let sessionId: String
}

private struct RealtimeAudioChunkPayload: Decodable {
  let data: String?
  let sampleRate: Int?
  let numChannels: Int?
  let itemId: String?
}

private struct RealtimeStreamEvent: Decodable {
  let kind: String?
  let type: String?
  let role: String?
  let delta: String?
  let text: String?
  let message: String?
  let reason: String?
  let data: String?
  let sampleRate: Int?
  let numChannels: Int?
  let audio: RealtimeAudioChunkPayload?
  let status: Int?

  var eventKind: String {
    (kind ?? type ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - Audio Engine Bundle (24kHz Mono PCM16 Full-Duplex w/ Hardware AEC)

private final class RealtimeAudioBundle: @unchecked Sendable {
  let engine: AVAudioEngine
  let player: AVAudioPlayerNode
  let playbackFormat: AVAudioFormat
  let ownedCategory: ModexAudioSessionCategoryKind
  let ownedMode: ModexAudioSessionModeKind
  let didOverridePreferredInput: Bool

  init(
    engine: AVAudioEngine,
    player: AVAudioPlayerNode,
    playbackFormat: AVAudioFormat,
    ownedCategory: ModexAudioSessionCategoryKind,
    ownedMode: ModexAudioSessionModeKind,
    didOverridePreferredInput: Bool
  ) {
    self.engine = engine
    self.player = player
    self.playbackFormat = playbackFormat
    self.ownedCategory = ownedCategory
    self.ownedMode = ownedMode
    self.didOverridePreferredInput = didOverridePreferredInput
  }
}

private final class RealtimeAudioQueueState: @unchecked Sendable {
  var activeBundle: RealtimeAudioBundle?
  var ownedCategory: ModexAudioSessionCategoryKind?
  var ownedMode: ModexAudioSessionModeKind?
  var didOverridePreferredInput = false

  func stopAndClearActiveBundle() {
    guard let active = activeBundle else { return }
    activeBundle = nil
    active.engine.inputNode.removeTap(onBus: 0)
    active.player.stop()
    active.engine.stop()
  }

  func deactivateOwnedSessionIfMatching() {
    let session = AVAudioSession.sharedInstance()
    let shouldDeactivate = ModexAudioSessionPolicy.shouldDeactivateOwnedSession(
      ownedCategory: ownedCategory, ownedMode: ownedMode, session: session)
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

private struct RealtimeMicState: Sendable {
  var isInCall = false
  var isMicMuted = false
  var isAgentSpeaking = false
  var lastMicMeterUptime: TimeInterval = 0
}

private final class WeakRealtimeVoiceBox: @unchecked Sendable {
  weak var value: ModexRealtimeVoiceManager?
  init(_ value: ModexRealtimeVoiceManager) { self.value = value }
}

// MARK: - ModexRealtimeVoiceManager

@MainActor
@Observable
final class ModexRealtimeVoiceManager {
  enum CallState: Equatable {
    case idle
    case connecting
    case listening
    case failed(String)
  }

  enum TranscriptRole: Equatable {
    case ai
    case user
  }

  private(set) var callState: CallState = .idle
  private(set) var isInCall = false
  private(set) var activeThreadID = ""
  private(set) var sessionID = ""
  private(set) var isMicMuted = false
  private(set) var isSpeakerMuted = false
  private(set) var isAgentSpeaking = false
  private(set) var liveTranscriptText = ""
  private(set) var liveTranscriptRole: TranscriptRole = .ai
  private(set) var duration: TimeInterval = 0
  private(set) var soundLevels: [CGFloat] = Array(repeating: 0.12, count: 16)

  nonisolated private static let logger = Logger(
    subsystem: "com.example.codexmobile", category: "realtime")
  nonisolated private static let sampleRate: Int = 24000
  nonisolated private static let chunkSamples: Int = 6000  // 250ms @ 24kHz mono
  nonisolated private static let chunkBytes: Int = chunkSamples * 2  // 12,000 bytes
  nonisolated private static let minJitterBytes: Int = 4800  // 100ms @ 24kHz PCM16
  nonisolated private static let minMeterInterval: TimeInterval = 0.065

  @ObservationIgnored private let audioQueue = DispatchQueue(
    label: "com.modex.realtime.audio", qos: .userInteractive)
  @ObservationIgnored private let audioQueueState = RealtimeAudioQueueState()
  @ObservationIgnored private let audioGenLock = OSAllocatedUnfairLock(initialState: UInt64(0))
  @ObservationIgnored private let micStateLock = OSAllocatedUnfairLock(
    initialState: RealtimeMicState())
  @ObservationIgnored private let ownsIdleTimer = OSAllocatedUnfairLock(initialState: false)

  @ObservationIgnored private var audioEngine: AVAudioEngine?
  @ObservationIgnored private var playerNode: AVAudioPlayerNode?
  @ObservationIgnored private var playbackFormat: AVAudioFormat?
  @ObservationIgnored private var isSettingUpAudio = false
  @ObservationIgnored private var activeDevice: Device?
  @ObservationIgnored private var callGeneration: UInt64 = 0
  @ObservationIgnored private var playbackGeneration: UInt64 = 0
  @ObservationIgnored private var pendingPlaybackBuffers = 0
  @ObservationIgnored private var jitterBuffer: [Data] = []
  @ObservationIgnored private var jitterBufferedBytes = 0
  @ObservationIgnored private var isJitterBuffering = true
  @ObservationIgnored private var jitterFlushTask: Task<Void, Never>?
  @ObservationIgnored private var agentSpeakingDecayTask: Task<Void, Never>?
  @ObservationIgnored private var transcriptClearTask: Task<Void, Never>?
  @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
  @ObservationIgnored private var eventStreamTask: Task<Void, Never>?
  @ObservationIgnored private var audioUploadTask: Task<Void, Never>?
  @ObservationIgnored private var audioChunkContinuation: AsyncStream<Data>.Continuation?
  @ObservationIgnored private var durationTimer: Timer?
  @ObservationIgnored private var callStartedAt: Date?
  @ObservationIgnored private var lastSoundLevelPushUptime: TimeInterval = 0
  @ObservationIgnored private var backgroundObserver: NSObjectProtocol?

  init() {
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.isInCall else { return }
        self.endCall()
      }
    }
  }

  deinit {
    if let observer = backgroundObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    durationTimer?.invalidate()
    lifecycleTask?.cancel()
    eventStreamTask?.cancel()
    audioUploadTask?.cancel()
    jitterFlushTask?.cancel()
    agentSpeakingDecayTask?.cancel()
    transcriptClearTask?.cancel()
    audioChunkContinuation?.finish()
    if ownsIdleTimer.withLock({ $0 }) {
      Task { @MainActor in
        UIApplication.shared.isIdleTimerDisabled = false
      }
    }
    let qState = audioQueueState
    audioQueue.async {
      qState.stopAndClearActiveBundle()
      qState.deactivateOwnedSessionIfMatching()
    }
  }

  func dismissFailure() {
    if case .failed = callState {
      callState = .idle
    }
  }

  func startCall(device: Device, threadID: String) {
    let cleanThread = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanThread.isEmpty else {
      callState = .failed(String(localized: "请先发送首条消息创建会话，再使用实时语音。"))
      return
    }
    if isInCall { return }

    callGeneration &+= 1
    let gen = callGeneration
    activeDevice = device
    activeThreadID = cleanThread
    sessionID = ""
    isMicMuted = false
    isSpeakerMuted = false
    isAgentSpeaking = false
    liveTranscriptText = ""
    liveTranscriptRole = .ai
    duration = 0
    callStartedAt = Date()
    soundLevels = Array(repeating: 0.12, count: 16)
    callState = .connecting
    isInCall = true
    ownsIdleTimer.withLock { $0 = true }
    UIApplication.shared.isIdleTimerDisabled = true

    micStateLock.withLock { st in
      st.isInCall = true
      st.isMicMuted = false
      st.isAgentSpeaking = false
      st.lastMicMeterUptime = 0
    }

    lifecycleTask?.cancel()
    lifecycleTask = Task { @MainActor [weak self] in
      guard let self else { return }
      // 1. Check microphone permission
      let perm = AVAudioApplication.shared.recordPermission
      let granted: Bool
      switch perm {
      case .granted:
        granted = true
      case .denied:
        granted = false
      case .undetermined:
        granted = await AVAudioApplication.requestRecordPermission()
      @unknown default:
        granted = false
      }
      guard !Task.isCancelled, self.callGeneration == gen else { return }
      guard granted else {
        self.callState = .failed(String(localized: "麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。"))
        self.endCall(preserveFailure: true)
        return
      }

      // 2. Start gateway realtime session via POST /v1/realtime/start
      let startedSessionID: String
      do {
        let body = try JSONEncoder().encode(
          RealtimeStartRequest(thread: cleanThread, outputModality: "audio"))
        let data = try await API.request(
          device, path: "realtime/start", method: "POST", body: body, timeout: 20)
        guard !Task.isCancelled, self.callGeneration == gen else { return }
        let reply = try JSONDecoder().decode(RealtimeStartReply.self, from: data)
        if let err = reply.error?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
          self.callState = .failed(err)
          self.endCall(preserveFailure: true)
          return
        }
        let sid = reply.resolvedSessionID
        guard !sid.isEmpty else {
          self.callState = .failed(String(localized: "实时语音启动失败：网关未返回会话标识。"))
          self.endCall(preserveFailure: true)
          return
        }
        startedSessionID = sid
      } catch let linkErr as LinkFailure {
        guard self.callGeneration == gen else { return }
        let msg: String
        switch linkErr {
        case .rejected:
          msg = String(localized: "当前电脑端 Codex 或网关暂不支持实验性实时语音。")
        case .changed:
          msg = String(localized: "已有进行中的实时语音会话，请稍后重试。")
        case .offline:
          msg = String(localized: "无法连接电脑网关，请检查网络后重试。")
        default:
          msg = String(localized: "实时语音启动失败：\(linkErr.localizedDescription)")
        }
        self.callState = .failed(msg)
        self.endCall(preserveFailure: true)
        return
      } catch {
        guard self.callGeneration == gen else { return }
        self.callState = .failed(String(localized: "实时语音启动失败：\(error.localizedDescription)"))
        self.endCall(preserveFailure: true)
        return
      }

      self.sessionID = startedSessionID
      self.startDurationTimer()

      // 3. Create bounded AsyncStream for 250ms PCM16 chunks & start full-duplex audio engine
      let (chunkStream, chunkContinuation) = AsyncStream<Data>.makeStream(
        bufferingPolicy: .bufferingNewest(4))
      self.audioChunkContinuation = chunkContinuation
      self.scheduleAudioEngineBuild(generation: gen, chunkContinuation: chunkContinuation)

      let weakBox = WeakRealtimeVoiceBox(self)

      // 4. Start sequential 24kHz PCM16 upload task -> POST /v1/realtime/audio
      self.audioUploadTask?.cancel()
      self.audioUploadTask = Task.detached(priority: .userInitiated) {
        for await chunk in chunkStream {
          if Task.isCancelled { break }
          let reqObj = RealtimeAudioUploadRequest(
            sessionId: startedSessionID,
            data: chunk.base64EncodedString(),
            sampleRate: Self.sampleRate,
            numChannels: 1,
            samplesPerChannel: chunk.count / 2
          )
          guard let body = try? JSONEncoder().encode(reqObj) else { continue }
          do {
            _ = try await API.request(
              device, path: "realtime/audio", method: "POST", body: body, timeout: 10)
          } catch is CancellationError {
            break
          } catch let err as LinkFailure where err == .rejected || err == .revoked || err == .denied {
            await MainActor.run {
              guard let mgr = weakBox.value, mgr.callGeneration == gen, mgr.isInCall else { return }
              mgr.callState = .failed(String(localized: "实时语音连接已失效。"))
              mgr.endCall(preserveFailure: true)
            }
            break
          } catch {
            // Drop individual transient chunk upload errors while stream stays healthy
          }
        }
      }

      // 5. Start realtime event stream -> GET /v1/realtime/events?session=<id> (LAN TLS + E2EE Relay)
      self.eventStreamTask?.cancel()
      self.eventStreamTask = Task { @MainActor in
        guard let mgr = weakBox.value else { return }
        do {
          try await Self.streamRealtimeEvents(
            device: device, sessionID: startedSessionID
          ) { event in
            await MainActor.run {
              weakBox.value?.handleRealtimeEvent(event, generation: gen)
            }
          }
          guard !Task.isCancelled, mgr.callGeneration == gen, mgr.isInCall else { return }
          mgr.endCall()
        } catch is CancellationError {
          return
        } catch {
          guard mgr.callGeneration == gen, mgr.isInCall else { return }
          mgr.callState = .failed(String(localized: "实时语音流已断开：\(error.localizedDescription)"))
          mgr.endCall(preserveFailure: true)
        }
      }
    }
  }

  func sendText(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isInCall, !sessionID.isEmpty, let device = activeDevice, !trimmed.isEmpty else { return }
    let sid = sessionID
    Task {
      guard
        let body = try? JSONEncoder().encode(
          RealtimeTextUploadRequest(sessionId: sid, text: trimmed, role: "user"))
      else { return }
      _ = try? await API.request(
        device, path: "realtime/text", method: "POST", body: body, timeout: 12)
    }
  }

  func endCall(preserveFailure: Bool = false) {
    let prevSessionID = sessionID
    let prevDevice = activeDevice

    callGeneration &+= 1
    playbackGeneration &+= 1
    ownsIdleTimer.withLock { $0 = false }
    UIApplication.shared.isIdleTimerDisabled = false

    lifecycleTask?.cancel()
    lifecycleTask = nil
    eventStreamTask?.cancel()
    eventStreamTask = nil
    audioUploadTask?.cancel()
    audioUploadTask = nil
    audioChunkContinuation?.finish()
    audioChunkContinuation = nil

    jitterFlushTask?.cancel()
    jitterFlushTask = nil
    jitterBuffer.removeAll()
    jitterBufferedBytes = 0
    isJitterBuffering = true

    agentSpeakingDecayTask?.cancel()
    agentSpeakingDecayTask = nil
    transcriptClearTask?.cancel()
    transcriptClearTask = nil

    durationTimer?.invalidate()
    durationTimer = nil

    micStateLock.withLock { st in
      st.isInCall = false
      st.isMicMuted = false
      st.isAgentSpeaking = false
    }

    teardownAudioEngine()

    isInCall = false
    isAgentSpeaking = false
    sessionID = ""
    activeThreadID = ""
    liveTranscriptText = ""
    soundLevels = Array(repeating: 0.12, count: 16)
    if !preserveFailure {
      callState = .idle
    }

    if !prevSessionID.isEmpty, let prevDevice {
      Task.detached(priority: .utility) {
        guard let body = try? JSONEncoder().encode(RealtimeStopRequest(sessionId: prevSessionID))
        else { return }
        _ = try? await API.request(
          prevDevice, path: "realtime/stop", method: "POST", body: body, timeout: 8)
      }
    }
  }

  func toggleMicMute() {
    isMicMuted.toggle()
    let muted = isMicMuted
    micStateLock.withLock { $0.isMicMuted = muted }
    audioEngine?.inputNode.isVoiceProcessingInputMuted = muted
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
  }

  func toggleSpeakerMute() {
    isSpeakerMuted.toggle()
    playerNode?.volume = isSpeakerMuted ? 0.0 : 1.0
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
  }

  // MARK: - Event Handling

  private func handleRealtimeEvent(_ event: RealtimeStreamEvent, generation gen: UInt64) {
    guard callGeneration == gen, isInCall else { return }

    switch event.eventKind {
    case "started":
      callState = .listening

    case "ping", "keepalive", "":
      break

    case "transcriptDelta":
      if callState == .connecting { callState = .listening }
      let role: TranscriptRole =
        (event.role?.lowercased() == "user") ? .user : .ai
      let delta = event.delta ?? event.text ?? ""
      guard !delta.isEmpty else { return }
      if liveTranscriptRole != role {
        liveTranscriptRole = role
        liveTranscriptText = delta
      } else {
        liveTranscriptText += delta
        if liveTranscriptText.count > 260 {
          liveTranscriptText = String(liveTranscriptText.suffix(260))
        }
      }
      scheduleTranscriptFadeOut(generation: gen)

    case "transcriptDone":
      if callState == .connecting { callState = .listening }
      let role: TranscriptRole =
        (event.role?.lowercased() == "user") ? .user : .ai
      let text = (event.text ?? event.delta ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return }
      liveTranscriptRole = role
      liveTranscriptText = text
      scheduleTranscriptFadeOut(generation: gen)

    case "outputAudio", "outputAudioDelta":
      if callState == .connecting { callState = .listening }
      let b64 = event.audio?.data ?? event.data ?? ""
      guard !b64.isEmpty, let pcm = Data(base64Encoded: b64) else { return }
      let sr = event.audio?.sampleRate ?? event.sampleRate ?? Self.sampleRate
      enqueuePlaybackPCM16(pcm, sampleRate: sr)

    case "error":
      let fallback = String(localized: "实时语音发生错误")
      let msg = (event.message ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
      callState = .failed(msg.isEmpty ? fallback : msg)
      endCall(preserveFailure: true)

    case "closed":
      let reason = (event.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if !reason.isEmpty && reason != "requested" && reason != "normal" && reason != "client_closed"
      {
        callState = .failed(String(localized: "实时语音已结束：\(reason)"))
        endCall(preserveFailure: true)
      } else {
        endCall()
      }

    default:
      break
    }
  }

  private func scheduleTranscriptFadeOut(generation gen: UInt64) {
    transcriptClearTask?.cancel()
    transcriptClearTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(4))
      guard let self, !Task.isCancelled, self.callGeneration == gen else { return }
      self.liveTranscriptText = ""
    }
  }

  // MARK: - Full-Duplex Audio Engine Setup & Playback

  private func scheduleAudioEngineBuild(
    generation callGen: UInt64,
    chunkContinuation: AsyncStream<Data>.Continuation
  ) {
    let audioGen = audioGenLock.withLock { cur -> UInt64 in
      cur &+= 1
      return cur
    }
    isSettingUpAudio = true
    audioEngine = nil
    playerNode = nil
    playbackFormat = nil
    pendingPlaybackBuffers = 0
    playbackGeneration &+= 1
    isJitterBuffering = true

    let initialMicMuted = isMicMuted
    let initialSpeakerMuted = isSpeakerMuted
    let qState = audioQueueState
    let aGenLock = audioGenLock
    let mLock = micStateLock

    audioQueue.async { [weak self] in
      qState.stopAndClearActiveBundle()
      guard aGenLock.withLock({ $0 }) == audioGen else { return }

      do {
        let bundle = try Self.buildAndStartAudioEngineOnQueue(
          audioGen: audioGen,
          audioGenLock: aGenLock,
          queueState: qState,
          initialMicMuted: initialMicMuted,
          initialSpeakerMuted: initialSpeakerMuted,
          micStateLock: mLock,
          chunkContinuation: chunkContinuation,
          onMicLevel: { [weak self] level in
            Task { @MainActor [weak self] in
              guard let self, self.isInCall, self.callGeneration == callGen, !self.isAgentSpeaking
              else { return }
              self.pushSoundLevel(level)
            }
          }
        )
        guard aGenLock.withLock({ $0 }) == audioGen else {
          bundle.engine.inputNode.removeTap(onBus: 0)
          bundle.player.stop()
          bundle.engine.stop()
          qState.deactivateOwnedSessionIfMatching()
          return
        }
        qState.activeBundle = bundle
        Task { @MainActor [weak self] in
          guard let self, self.isInCall, self.callGeneration == callGen,
            aGenLock.withLock({ $0 }) == audioGen
          else {
            self?.audioQueue.async {
              if qState.activeBundle === bundle {
                qState.stopAndClearActiveBundle()
                if aGenLock.withLock({ $0 }) == audioGen {
                  qState.deactivateOwnedSessionIfMatching()
                }
              }
            }
            return
          }
          self.isSettingUpAudio = false
          self.audioEngine = bundle.engine
          self.playerNode = bundle.player
          self.playbackFormat = bundle.playbackFormat
          bundle.engine.inputNode.isVoiceProcessingInputMuted = self.isMicMuted
          bundle.player.volume = self.isSpeakerMuted ? 0.0 : 1.0
          if !self.jitterBuffer.isEmpty {
            self.flushJitterBuffer()
          }
        }
      } catch {
        if aGenLock.withLock({ $0 }) == audioGen {
          qState.deactivateOwnedSessionIfMatching()
        }
        Task { @MainActor [weak self] in
          guard let self, self.callGeneration == callGen, self.isInCall else { return }
          self.isSettingUpAudio = false
          self.callState = .failed(String(localized: "麦克风或实时音频引擎初始化失败。"))
          self.endCall(preserveFailure: true)
        }
      }
    }
  }

  nonisolated private static func buildAndStartAudioEngineOnQueue(
    audioGen: UInt64,
    audioGenLock: OSAllocatedUnfairLock<UInt64>,
    queueState: RealtimeAudioQueueState,
    initialMicMuted: Bool,
    initialSpeakerMuted: Bool,
    micStateLock: OSAllocatedUnfairLock<RealtimeMicState>,
    chunkContinuation: AsyncStream<Data>.Continuation,
    onMicLevel: @escaping @Sendable (CGFloat) -> Void
  ) throws -> RealtimeAudioBundle {
    guard
      let outFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.sampleRate), channels: 1,
        interleaved: false),
      let targetMicFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(Self.sampleRate), channels: 1,
        interleaved: true)
    else {
      throw NSError(
        domain: "ModexRealtimeVoice", code: -1,
        userInfo: [NSLocalizedDescriptionKey: "Invalid 24kHz PCM format"])
    }

    let session = AVAudioSession.sharedInstance()
    var lastError: Error?

    for profile in ModexAudioSessionPolicy.voiceCallProfiles {
      guard audioGenLock.withLock({ $0 }) == audioGen else { throw CancellationError() }
      do {
        try session.setCategory(
          profile.category.avCategory, mode: profile.mode.avMode, options: profile.avCategoryOptions
        )
        if profile.preferBuiltInMic {
          if session.modexApplyPreferredBuiltInMicIfNeeded(forceBuiltIn: true) {
            queueState.didOverridePreferredInput = true
          }
        } else if queueState.didOverridePreferredInput {
          queueState.didOverridePreferredInput = false
          try? session.setPreferredInput(nil)
        }
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        queueState.ownedCategory = profile.category
        queueState.ownedMode = profile.mode
      } catch {
        lastError = error
        continue
      }

      for attempt in 0..<2 {
        guard audioGenLock.withLock({ $0 }) == audioGen else { throw CancellationError() }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        player.volume = initialSpeakerMuted ? 0.0 : 1.0
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)

        let inputNode = engine.inputNode
        var voiceProcessingEnabled = false
        do {
          try inputNode.setVoiceProcessingEnabled(true)
          inputNode.isVoiceProcessingInputMuted = initialMicMuted
          voiceProcessingEnabled = true
        } catch {
          Self.logger.warning("Failed to enable hardware AEC: \(error.localizedDescription)")
        }

        guard
          let hwFormat = inputNode.modexResolvedTapFormat(
            voiceProcessingEnabled: voiceProcessingEnabled, allowSettleRetry: attempt == 0)
        else {
          if attempt == 0 {
            if !profile.preferBuiltInMic,
              session.modexApplyPreferredBuiltInMicIfNeeded(forceBuiltIn: false)
            {
              queueState.didOverridePreferredInput = true
            }
            Thread.sleep(forTimeInterval: Double(profile.settleDelayMs) / 1000.0)
            continue
          }
          break
        }

        guard let converter = ModexMonoPCM16Converter(from: hwFormat, to: targetMicFormat) else {
          break
        }

        var pcmAccumulator = Data()
        pcmAccumulator.reserveCapacity(Self.chunkBytes * 2)

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { buffer, _ in
          let result = converter.convert(buffer: buffer)
          guard result.status != .error, result.error == nil,
            let converted = result.buffer, converted.frameLength > 0,
            let int16Ptr = converted.int16ChannelData?[0]
          else {
            if !converter.rebuild(for: buffer.format) { converter.reset() }
            return
          }
          let frameCount = Int(converted.frameLength)
          var sumSquares: Float = 0
          for i in 0..<frameCount {
            let norm = Float(int16Ptr[i]) / 32768.0
            sumSquares += norm * norm
          }
          let rms = sqrt(sumSquares / Float(max(1, frameCount)))
          pcmAccumulator.append(Data(bytes: int16Ptr, count: frameCount * 2))

          while pcmAccumulator.count >= Self.chunkBytes {
            let chunk = Data(pcmAccumulator.prefix(Self.chunkBytes))
            pcmAccumulator.removeFirst(Self.chunkBytes)

            let now = ProcessInfo.processInfo.systemUptime
            let snap = micStateLock.withLock { st -> (active: Bool, muted: Bool, emitLevel: Bool) in
              guard st.isInCall else { return (false, true, false) }
              var emit = false
              if !st.isAgentSpeaking && (now - st.lastMicMeterUptime) >= Self.minMeterInterval {
                st.lastMicMeterUptime = now
                emit = true
              }
              return (true, st.isMicMuted, emit)
            }
            guard snap.active else { continue }
            if snap.emitLevel {
              let level = snap.muted ? CGFloat(0.10) : min(1.0, max(0.12, CGFloat(rms * 5.2)))
              onMicLevel(level)
            }
            if !snap.muted {
              chunkContinuation.yield(chunk)
            }
          }
        }

        do {
          engine.prepare()
          try engine.start()
          player.play()
          return RealtimeAudioBundle(
            engine: engine,
            player: player,
            playbackFormat: outFormat,
            ownedCategory: profile.category,
            ownedMode: profile.mode,
            didOverridePreferredInput: queueState.didOverridePreferredInput
          )
        } catch {
          inputNode.removeTap(onBus: 0)
          player.stop()
          engine.stop()
          lastError = error
          break
        }
      }
    }

    throw lastError
      ?? NSError(
        domain: "ModexRealtimeVoice", code: -2,
        userInfo: [NSLocalizedDescriptionKey: "Audio engine initialization failed"])
  }

  private func teardownAudioEngine() {
    let gen = audioGenLock.withLock { cur -> UInt64 in
      cur &+= 1
      return cur
    }
    isSettingUpAudio = false
    audioEngine = nil
    playerNode = nil
    playbackFormat = nil
    pendingPlaybackBuffers = 0
    playbackGeneration &+= 1
    let qState = audioQueueState
    let aGenLock = audioGenLock
    audioQueue.async {
      qState.stopAndClearActiveBundle()
      guard aGenLock.withLock({ $0 }) == gen else { return }
      qState.deactivateOwnedSessionIfMatching()
    }
  }

  private func enqueuePlaybackPCM16(_ pcmData: Data, sampleRate: Int) {
    guard !pcmData.isEmpty else { return }
    let normalized =
      sampleRate == Self.sampleRate
      ? pcmData
      : Self.resamplePCM16Mono(pcmData, fromRate: sampleRate, toRate: Self.sampleRate)
    guard !normalized.isEmpty else { return }

    if isJitterBuffering {
      jitterBuffer.append(normalized)
      jitterBufferedBytes += normalized.count
      if jitterFlushTask == nil {
        jitterFlushTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(120))
          guard let self, !Task.isCancelled else { return }
          self.flushJitterBuffer()
        }
      }
      if jitterBufferedBytes >= Self.minJitterBytes {
        flushJitterBuffer()
      }
      return
    }

    guard let format = playbackFormat, let player = playerNode else { return }
    schedulePCMBuffer(normalized, format: format, player: player)
    if !player.isPlaying { player.play() }
  }

  private func flushJitterBuffer() {
    jitterFlushTask?.cancel()
    jitterFlushTask = nil
    guard let format = playbackFormat, let player = playerNode else {
      if !isSettingUpAudio {
        isJitterBuffering = false
        jitterBuffer.removeAll()
        jitterBufferedBytes = 0
      }
      return
    }
    isJitterBuffering = false
    let chunks = jitterBuffer
    jitterBuffer.removeAll()
    jitterBufferedBytes = 0
    for chunk in chunks {
      schedulePCMBuffer(chunk, format: format, player: player)
    }
    if !player.isPlaying { player.play() }
  }

  private func schedulePCMBuffer(
    _ pcmData: Data, format: AVAudioFormat, player: AVAudioPlayerNode
  ) {
    let sampleCount = pcmData.count / 2
    guard sampleCount > 0,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
      let floatChannel = buffer.floatChannelData?[0]
    else { return }
    buffer.frameLength = AVAudioFrameCount(sampleCount)

    var sumSquares: Float = 0
    pcmData.withUnsafeBytes { rawBuf in
      guard rawBuf.baseAddress != nil else { return }
      for i in 0..<sampleCount {
        let s = Int16(littleEndian: rawBuf.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
        let f = Float(s) / 32768.0
        floatChannel[i] = f
        sumSquares += f * f
      }
    }

    let rms = sqrt(sumSquares / Float(max(1, sampleCount)))
    let visualLevel = min(1.0, max(0.16, CGFloat(rms * 4.5)))
    if !isAgentSpeaking {
      isAgentSpeaking = true
      micStateLock.withLock { $0.isAgentSpeaking = true }
    }
    pushSoundLevel(visualLevel)

    pendingPlaybackBuffers += 1
    let playGen = playbackGeneration
    player.scheduleBuffer(buffer) { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.playbackGeneration == playGen else { return }
        self.pendingPlaybackBuffers = max(0, self.pendingPlaybackBuffers - 1)
        if self.pendingPlaybackBuffers == 0 {
          self.isJitterBuffering = true
          self.agentSpeakingDecayTask?.cancel()
          self.agentSpeakingDecayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !Task.isCancelled, self.playbackGeneration == playGen else { return }
            if self.pendingPlaybackBuffers == 0 && self.isAgentSpeaking {
              self.isAgentSpeaking = false
              self.micStateLock.withLock { $0.isAgentSpeaking = false }
            }
          }
        }
      }
    }
  }

  /// Linear-interpolation resampler fallback if upstream ever sends non-24kHz PCM16 chunks.
  private static func resamplePCM16Mono(_ data: Data, fromRate: Int, toRate: Int) -> Data {
    guard fromRate > 0, toRate > 0, fromRate != toRate else { return data }
    let srcCount = data.count / 2
    guard srcCount > 1 else { return data }
    let ratio = Double(fromRate) / Double(toRate)
    let dstCount = max(1, Int((Double(srcCount) / ratio).rounded()))
    var out = Data(count: dstCount * 2)
    data.withUnsafeBytes { srcRaw in
      out.withUnsafeMutableBytes { dstRaw in
        for i in 0..<dstCount {
          let pos = Double(i) * ratio
          let idx0 = min(srcCount - 1, Int(pos))
          let idx1 = min(srcCount - 1, idx0 + 1)
          let frac = pos - Double(idx0)
          let s0 = Double(
            Int16(littleEndian: srcRaw.loadUnaligned(fromByteOffset: idx0 * 2, as: Int16.self)))
          let s1 = Double(
            Int16(littleEndian: srcRaw.loadUnaligned(fromByteOffset: idx1 * 2, as: Int16.self)))
          let interp = Int16(max(-32768.0, min(32767.0, (s0 + (s1 - s0) * frac).rounded())))
          let le = interp.littleEndian
          dstRaw.storeBytes(of: le, toByteOffset: i * 2, as: Int16.self)
        }
      }
    }
    return out
  }

  private func pushSoundLevel(_ level: CGFloat) {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastSoundLevelPushUptime >= Self.minMeterInterval else { return }
    lastSoundLevelPushUptime = now
    var next = soundLevels
    if !next.isEmpty { next.removeFirst() }
    next.append(level)
    soundLevels = next
  }

  private func startDurationTimer() {
    durationTimer?.invalidate()
    durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, let started = self.callStartedAt, self.isInCall else { return }
        self.duration = Date().timeIntervalSince(started)
      }
    }
  }

  // MARK: - Realtime Event Stream Transport (LAN TLS + Cloud E2EE Relay Parity)

  nonisolated private static func streamRealtimeEvents(
    device: Device,
    sessionID: String,
    receive: @escaping @Sendable (RealtimeStreamEvent) async -> Void
  ) async throws {
    if device.isDemo {
      return
    }
    let current = ModexE2EE.shared.latestDevice(device)
    let hasRelay = current.host.relayURL != nil && current.e2eeKeyData != nil
    let endpoint = API.path("realtime/events", ["session": sessionID])
    let mac = current.host
    var lanAddresses = mac.addresses.filter(Host.lan)

    if !lanAddresses.isEmpty && hasRelay {
      switch ModexConnectionPool.shared.cachedLANRoute(for: mac, writing: false) {
      case .hit(let ip):
        lanAddresses = [ip]
      case .unreachable:
        lanAddresses = []
      case .miss:
        break
      }
    }

    let decoder = JSONDecoder()
    for address in lanAddresses {
      try Task.checkCancellation()
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 30
      config.timeoutIntervalForResource = 1800
      config.urlCache = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.tlsMinimumSupportedProtocolVersion = .TLSv13
      let pinDelegate = RealtimePinnedSessionDelegate(mac.pin)
      let session = URLSession(configuration: config, delegate: pinDelegate, delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      guard let url = URL(string: "https://\(address):\(mac.port)/v1/\(endpoint)") else {
        continue
      }
      var req = URLRequest(url: url)
      req.setValue("Bearer " + current.token, forHTTPHeaderField: "Authorization")
      req.setValue(current.grantVersion, forHTTPHeaderField: "X-Modex-Grant")
      do {
        let (bytes, res) = try await session.bytes(for: req, delegate: pinDelegate)
        switch (res as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401: throw LinkFailure.revoked
        case 403: throw LinkFailure.denied
        default: throw LinkFailure.rejected
        }
        ModexConnectionPool.shared.recordLANRoute(for: mac, ip: address)
        for try await rawLine in bytes.lines {
          try Task.checkCancellation()
          let line = rawLine.hasPrefix("data: ") ? String(rawLine.dropFirst(6)) : rawLine
          let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmed.isEmpty, trimmed.first == "{" else { continue }
          if let event = try? decoder.decode(RealtimeStreamEvent.self, from: Data(trimmed.utf8)) {
            await receive(event)
          }
        }
        return
      } catch is URLError {
        ModexConnectionPool.shared.invalidateLANRoute(for: mac)
        continue
      }
    }

    guard let relayURL = current.host.relayURL, let key = current.e2eeKeyData else {
      throw LinkFailure.offline
    }
    try await streamRealtimeEventsViaRelay(
      device: current, relayURL: relayURL, key: key, sessionID: sessionID,
      allowClockRetry: true, allowFailover: true, receive: receive)
  }

  nonisolated private static func buildEncryptedRealtimeStreamRequest(
    relayBaseURL: String, deviceID: String, key: Data, token: String,
    sessionID: String, grantVersion: String?, timestampOverrideMs: Int64? = nil
  ) throws -> URLRequest {
    let cleanBase =
      relayBaseURL
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let baseURL = URL(string: cleanBase), let host = baseURL.host,
      let outerURL = URL(string: cleanBase + "/v1/e2ee/stream")
    else { throw URLError(.badURL) }

    struct RealtimeStreamOpen: Encodable {
      let session: String
      let path: String
      let grant: String?
      let auth: String
      let ts: Int64
      let id: String
    }

    let open = RealtimeStreamOpen(
      session: sessionID,
      path: "/v1/realtime/events",
      grant: grantVersion,
      auth: "Bearer " + token,
      ts: timestampOverrideMs ?? ModexE2EE.shared.adjustedTimestampMs(forHost: host),
      id: ModexE2EE.generateRequestID()
    )
    let plain = try JSONEncoder().encode(open)
    let enc = try ModexE2EE.encrypt(
      key: key, plaintext: plain,
      aad: ModexE2EE.frameAAD(deviceID: deviceID, direction: "stream-open"))

    var req = URLRequest(url: outerURL)
    req.httpMethod = "POST"
    req.httpBody = enc
    req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    req.setValue(deviceID, forHTTPHeaderField: ModexE2EE.deviceHeader)
    req.setValue("flate", forHTTPHeaderField: ModexE2EE.acceptEncHeader)
    return req
  }

  nonisolated private static func streamRealtimeEventsViaRelay(
    device: Device, relayURL: String, key: Data, sessionID: String,
    allowClockRetry: Bool, allowFailover: Bool,
    receive: @escaping @Sendable (RealtimeStreamEvent) async -> Void
  ) async throws {
    var currentDevice = device
    var currentRelayURL = relayURL
    var canClockRetry = allowClockRetry
    var canFailover = allowFailover
    var pendingClockOffsetMs: Int64? = nil

    while true {
      try Task.checkCancellation()
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 30
      config.timeoutIntervalForResource = 1800
      config.urlCache = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.tlsMinimumSupportedProtocolVersion = .TLSv12
      let session = URLSession(
        configuration: config, delegate: RealtimeNoRedirectDelegate(), delegateQueue: nil)

      let overrideTs = pendingClockOffsetMs.map { ModexE2EE.currentTimestampMs() + $0 }
      let req: URLRequest
      do {
        req = try buildEncryptedRealtimeStreamRequest(
          relayBaseURL: currentRelayURL, deviceID: currentDevice.id, key: key,
          token: currentDevice.token, sessionID: sessionID,
          grantVersion: currentDevice.grantVersion, timestampOverrideMs: overrideTs)
      } catch {
        session.invalidateAndCancel()
        throw error
      }

      let bytes: URLSession.AsyncBytes
      let res: URLResponse
      do {
        (bytes, res) = try await session.bytes(for: req)
      } catch is URLError {
        session.invalidateAndCancel()
        if canFailover,
          let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
            failedURL: currentRelayURL, expectedGatewayID: currentDevice.host.expectedGatewayID)
        {
          currentDevice.host.relayURL = migrated
          ModexE2EE.shared.updateDevice(currentDevice)
          currentRelayURL = migrated
          canFailover = false
          pendingClockOffsetMs = nil
          continue
        }
        throw LinkFailure.offline
      } catch {
        session.invalidateAndCancel()
        throw error
      }

      let statusCode = (res as? HTTPURLResponse)?.statusCode ?? 0
      if statusCode != 200 {
        var errData = Data()
        do {
          for try await byte in bytes {
            errData.append(byte)
            if errData.count >= 1024 { break }
          }
        } catch {
          session.invalidateAndCancel()
          throw error
        }
        session.invalidateAndCancel()
        if statusCode == 401 {
          if let serverTS = ModexE2EE.parseClockSkewServerTimestamp(statusCode: 401, data: errData) {
            if canClockRetry,
              let candidateOffset = ModexE2EE.validatedClockOffsetMs(serverTsMs: serverTS)
            {
              canClockRetry = false
              pendingClockOffsetMs = candidateOffset
              continue
            }
            if let host = req.url?.host {
              ModexE2EE.shared.clearClockSkew(forHost: host)
            }
            throw LinkFailure.rejected
          }
          throw LinkFailure.revoked
        }
        if API.isRelayGatewayOffline(statusCode: statusCode, body: errData) {
          if canFailover,
            let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
              failedURL: currentRelayURL, expectedGatewayID: currentDevice.host.expectedGatewayID)
          {
            currentDevice.host.relayURL = migrated
            ModexE2EE.shared.updateDevice(currentDevice)
            currentRelayURL = migrated
            canFailover = false
            pendingClockOffsetMs = nil
            continue
          }
          throw LinkFailure.offline
        }
        throw LinkFailure.rejected
      }

      defer { session.invalidateAndCancel() }
      let decoder = JSONDecoder()
      var seq: UInt64 = 0
      var pendingOffset = pendingClockOffsetMs
      for try await line in bytes.lines {
        try Task.checkCancellation()
        guard line.hasPrefix("data: ") else { continue }
        let b64 = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b64.isEmpty else { continue }
        let payload = try ModexE2EE.decryptStreamEventLine(
          b64Frame: b64, deviceID: currentDevice.id, key: key, seq: seq)
        if let offset = pendingOffset, let host = req.url?.host {
          ModexE2EE.shared.recordValidatedClockOffset(host: host, offsetMs: offset)
          pendingOffset = nil
        }
        seq += 1
        if let event = try? decoder.decode(RealtimeStreamEvent.self, from: payload) {
          if event.eventKind == "_http_error" {
            switch event.status {
            case 401: throw LinkFailure.revoked
            case 403: throw LinkFailure.denied
            default: throw LinkFailure.rejected
            }
          }
          await receive(event)
        }
      }
      return
    }
  }
}

// MARK: - Floating Live Voice Status & Transcript Pill (ChatScreen Overlay)

struct ModexRealtimeVoiceCard: View {
  let voice: ModexRealtimeVoiceManager
  let isAgentRunning: Bool
  let onStopAgentTask: () -> Void

  private var formattedDuration: String {
    let total = max(0, Int(voice.duration.rounded(.down)))
    return String(format: "%02d:%02d", total / 60, total % 60)
  }

  private var statusDotColor: Color {
    switch voice.callState {
    case .connecting: return .orange
    case .listening: return voice.isAgentSpeaking ? .cyan : .green
    case .failed: return .red
    case .idle: return .secondary
    }
  }

  private var waveformColor: Color {
    if voice.isMicMuted && !voice.isAgentSpeaking {
      return Color.secondary.opacity(0.35)
    }
    return voice.isAgentSpeaking ? .cyan : .indigo
  }

  private var statusLabel: String {
    switch voice.callState {
    case .connecting: return String(localized: "连接中…")
    case .listening: return formattedDuration
    case .failed: return String(localized: "连接失败")
    case .idle: return "00:00"
    }
  }

  private var effectiveTranscript: String {
    if !voice.liveTranscriptText.isEmpty { return voice.liveTranscriptText }
    if case .connecting = voice.callState {
      return String(localized: "正在准备麦克风并建立 Codex 实时语音…")
    }
    return ""
  }

  var body: some View {
    if voice.isInCall {
      VStack(alignment: .leading, spacing: 7) {
        if !effectiveTranscript.isEmpty {
          HStack(alignment: .top, spacing: 6) {
            Text(voice.liveTranscriptRole == .ai ? "AI" : "我")
              .font(.system(size: 10, weight: .bold))
              .foregroundStyle(.white)
              .padding(.horizontal, 5)
              .padding(.vertical, 1.5)
              .background(
                Capsule().fill(voice.liveTranscriptRole == .ai ? Color.cyan : Color.indigo)
              )
              .padding(.top, 1.5)

            Text(effectiveTranscript)
              .font(.system(size: 13))
              .foregroundStyle(.primary.opacity(0.92))
              .lineLimit(2)
              .lineSpacing(2.5)
              .multilineTextAlignment(.leading)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .transition(.opacity.combined(with: .move(edge: .bottom)))
        }

        HStack(spacing: 10) {
          HStack(spacing: 6) {
            Circle()
              .fill(statusDotColor)
              .frame(width: 8, height: 8)
            Text(statusLabel)
              .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
              .foregroundStyle(.primary)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
          .frame(minWidth: 56, alignment: .leading)

          HStack(spacing: 2.5) {
            ForEach(0..<voice.soundLevels.count, id: \.self) { idx in
              let level = voice.soundLevels[idx]
              RoundedRectangle(cornerRadius: 1.5)
                .fill(waveformColor)
                .frame(width: 3, height: max(4, level * 22))
                .animation(.easeOut(duration: 0.08), value: level)
            }
          }
          .frame(maxWidth: .infinity)
          .frame(height: 24)

          HStack(spacing: 7) {
            Button {
              voice.toggleMicMute()
            } label: {
              Image(systemName: voice.isMicMuted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(voice.isMicMuted ? .white : .primary)
                .frame(width: 28, height: 28)
                .background(
                  voice.isMicMuted ? Color.red : Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.isMicMuted ? "取消静音麦克风" : "静音麦克风")

            Button {
              voice.toggleSpeakerMute()
            } label: {
              Image(systemName: voice.isSpeakerMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(voice.isSpeakerMuted ? .white : .primary)
                .frame(width: 28, height: 28)
                .background(
                  voice.isSpeakerMuted ? Color.orange : Color(uiColor: .tertiarySystemFill),
                  in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.isSpeakerMuted ? "开启 AI 外放" : "静音 AI 外放")

            if isAgentRunning {
              Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onStopAgentTask()
              } label: {
                Image(systemName: "stop.fill")
                  .font(.system(size: 11, weight: .bold))
                  .foregroundStyle(.white)
                  .frame(width: 28, height: 28)
                  .background(Color.red.opacity(0.88), in: Circle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("停止当前任务")
            }

            Button {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              voice.endCall()
            } label: {
              Image(systemName: "phone.down.fill")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color.red, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("挂断实时语音")
          }
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(.ultraThinMaterial)
          .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
              .stroke(
                voice.isAgentSpeaking ? Color.cyan.opacity(0.35) : Color.indigo.opacity(0.24),
                lineWidth: 0.8
              )
          )
          .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 2)
      )
      .padding(.horizontal, 12)
      .padding(.bottom, 6)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    } else if case .failed(let message) = voice.callState {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.orange)
        Text(message)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(2)
        Spacer(minLength: 4)
        Button {
          voice.dismissFailure()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭语音错误提示")
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color.orange.opacity(0.11))
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .stroke(Color.orange.opacity(0.30), lineWidth: 0.75)
          )
      )
      .padding(.horizontal, 14)
      .padding(.bottom, 6)
      .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
  }
}
