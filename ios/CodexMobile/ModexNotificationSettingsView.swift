// Adapted from Multigravity's Settings+NotificationsAndDisplay. See ../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

// MARK: - Shared System Settings Redirect Row

/// Redirect row shown when iOS notification permission is denied.
/// Uses `ViewThatFits` so title and CTA sit on one line when space allows and stack cleanly on narrow widths.
struct ModexSystemSettingsRedirectRow: View {
  let title: LocalizedStringKey
  let actionLabel: LocalizedStringKey

  init(
    title: LocalizedStringKey,
    actionLabel: LocalizedStringKey = "前往系统设置开启"
  ) {
    self.title = title
    self.actionLabel = actionLabel
  }

  var body: some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          Text(title)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
          Spacer(minLength: 8)
          Text(actionLabel)
            .font(.subheadline)
            .foregroundStyle(.indigo)
            .fixedSize(horizontal: true, vertical: false)
        }

        VStack(alignment: .leading, spacing: 3) {
          Text(title)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
          Text(actionLabel)
            .font(.subheadline)
            .foregroundStyle(.indigo)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .contentShape(Rectangle())
    }
  }
}

// MARK: - L2 提醒规则与免打扰设置页

struct ModexNotificationSettingsView: View {
  let device: Device
  let snapshot: Snapshot?

  @State private var manager = ModexNotificationManager.shared
  @State private var channelsStore = ModexExternalPushChannelsStore.shared

  private static let presetDesktopIdleSeconds: [Int] = [30, 60, 120, 300, 600]

  private var effectiveDesktopIdleSeconds: Int {
    let s = manager.settings.desktopIdleSeconds
    return s > 0 ? s : 60
  }

  private var desktopIdleOptions: [Int] {
    let current = effectiveDesktopIdleSeconds
    if Self.presetDesktopIdleSeconds.contains(current) {
      return Self.presetDesktopIdleSeconds
    }
    return (Self.presetDesktopIdleSeconds + [current]).sorted()
  }

  private var isDesktopMuteHostUnsupported: Bool {
    !manager.settings.desktopPresenceSupported
  }

  private var currentApprovalStrategySummary: String {
    if !manager.settings.desktopActiveMuteApprovals {
      return String(localized: "立即提醒")
    }
    let delay = manager.settings.desktopApprovalDelaySeconds
    if delay <= 0 {
      return String(localized: "始终静默")
    }
    return Self.approvalDelaySummaryLabel(for: delay)
  }

  static func approvalDelaySummaryLabel(for seconds: Int) -> String {
    switch seconds {
    case 15: return String(localized: "15 秒后补推")
    case 30: return String(localized: "30 秒后补推")
    case 60: return String(localized: "1 分钟后补推")
    case 120: return String(localized: "2 分钟后补推")
    case 300: return String(localized: "5 分钟后补推")
    default:
      if seconds >= 60 && seconds % 60 == 0 {
        return String(localized: "\(seconds / 60) 分钟后补推")
      }
      return String(localized: "\(seconds) 秒后补推")
    }
  }

  private func desktopIdleLabel(for seconds: Int) -> String {
    switch seconds {
    case 30: return String(localized: "30 秒")
    case 60: return String(localized: "1 分钟")
    case 120: return String(localized: "2 分钟")
    case 300: return String(localized: "5 分钟")
    case 600: return String(localized: "10 分钟")
    default:
      if seconds >= 60 && seconds % 60 == 0 {
        return String(localized: "\(seconds / 60) 分钟")
      }
      return String(localized: "\(seconds) 秒")
    }
  }

  private func quietHoursDateBinding(
    get rawClock: @escaping () -> String,
    fallbackHour: Int,
    fallbackMinute: Int,
    onCommit: @escaping (String) -> Void
  ) -> Binding<Date> {
    Binding(
      get: {
        let parts = rawClock().split(separator: ":")
        let h = (parts.count == 2 ? Int(parts[0]) : nil) ?? fallbackHour
        let m = (parts.count == 2 ? Int(parts[1]) : nil) ?? fallbackMinute
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = min(max(h, 0), 23)
        comps.minute = min(max(m, 0), 59)
        return Calendar.current.date(from: comps) ?? Date()
      },
      set: { newDate in
        let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
        let h = min(max(comps.hour ?? fallbackHour, 0), 23)
        let m = min(max(comps.minute ?? fallbackMinute, 0), 59)
        let formatted = String(
          format: "%02d:%02d", locale: Locale(identifier: "en_US_POSIX"), h, m)
        onCommit(formatted)
      }
    )
  }

  var body: some View {
    Form {
      if !manager.settingsSupported {
        Section {
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
              Text("网关版本暂不支持推送规则同步")
                .font(.subheadline.weight(.semibold))
              Text("以下规则当前仅作用于本机通知；升级电脑端 Modex 网关后将自动同步并启用后台外部推送。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .padding(.vertical, 2)
        }
      }

      masterSwitchSection

      if manager.settings.enabled {
        eventRulesSection
        desktopActiveMuteSection
        quietHoursSection
        externalChannelsShortcutSection
      }
    }
    .navigationTitle("提醒规则与免打扰")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: device.id) {
      async let authRefresh: Void = manager.refreshAuthorizationStatus()
      async let settingsRefresh: Void = manager.fetchPushSettings(for: device)
      async let channelsRefresh: Void = channelsStore.refreshIfNeeded(for: device)
      _ = await (authRefresh, settingsRefresh, channelsRefresh)
    }
    .refreshable {
      async let settingsRefresh: Void = manager.fetchPushSettings(for: device)
      async let channelsRefresh: Void = channelsStore.fetchChannels(for: device)
      _ = await (settingsRefresh, channelsRefresh)
    }
  }

  // MARK: - 1. Master Switch & Delivery Channel Info

  private var masterSwitchSection: some View {
    Section {
      Toggle(
        isOn: Binding(
          get: { manager.settings.enabled },
          set: { newValue in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
              await manager.updatePushSettings(
                for: device,
                patch: ["enabled": newValue],
                optimistic: { $0.enabled = newValue }
              )
            }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: 3) {
          Text("启用通知与提醒")
          Text("控制本机状态变化提醒与电脑端网关外部推送的总开关")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      }
      .tint(.indigo)
      .accessibilityIdentifier("push.masterToggle")

      HStack(alignment: .top, spacing: 10) {
        Image(systemName: manager.apnsEntitlementAvailable ? "bell.badge.fill" : "antenna.radiowaves.left.and.right")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(manager.apnsEntitlementAvailable ? Color.green : Color.teal)
          .padding(.top, 2)
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(
              manager.apnsEntitlementAvailable
                ? "APNs 远程推送与外部渠道已就绪"
                : "本机通知 + 外部推送渠道立即可用"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
          }
          Text(
            "App Store 正式版开启 APS 权限后将自动激活 APNs 离线远程推送；当前版本已支持 iOS 本机通知与 Bark、飞书、钉钉、Telegram、Discord、Slack、Webhook 7 大外部推送渠道，配对网关后即刻生效。"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.vertical, 4)
    } header: {
      Text("提醒总开关")
    } footer: {
      if let err = manager.settingsSyncError, !err.isEmpty {
        Text(err).foregroundStyle(.red)
      }
    }
  }

  // MARK: - 2. Event Notification Toggles

  private var eventRulesSection: some View {
    Section {
      pushEventToggle(
        title: "任务完成",
        subtitle: "Codex 完成本轮执行并回到空闲状态时提醒",
        key: "notify_completed",
        value: manager.settings.notifyCompleted,
        apply: { $0.notifyCompleted = $1 }
      )
      pushEventToggle(
        title: "等待审批",
        subtitle: "命令执行或文件修改需要确认时立即提醒",
        key: "notify_approval",
        value: manager.settings.notifyApproval,
        apply: { $0.notifyApproval = $1 }
      )
      pushEventToggle(
        title: "等待回答",
        subtitle: "Codex 发起交互式提问等待补充说明时提醒",
        key: "notify_question",
        value: manager.settings.notifyQuestion,
        apply: { $0.notifyQuestion = $1 }
      )
      pushEventToggle(
        title: "任务异常",
        subtitle: "任务执行失败或出现系统错误时立即提醒",
        key: "notify_error",
        value: manager.settings.notifyError,
        apply: { $0.notifyError = $1 }
      )
    } header: {
      Text("事件提醒")
    } footer: {
      Text("以上规则与电脑端网关实时同步，同时控制本机通知与已配置的外部推送渠道。")
    }
  }

  private func pushEventToggle(
    title: LocalizedStringKey,
    subtitle: LocalizedStringKey,
    key: String,
    value: Bool,
    apply: @escaping (inout ModexPushSettings, Bool) -> Void
  ) -> some View {
    Toggle(
      isOn: Binding(
        get: { value },
        set: { next in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task {
            await manager.updatePushSettings(
              for: device,
              patch: [key: next],
              optimistic: { apply(&$0, next) }
            )
          }
        }
      )
    ) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, 2)
    }
    .tint(.indigo)
  }

  // MARK: - 3. Desktop Active Suppression

  private var desktopActiveMuteSection: some View {
    Section {
      Toggle(
        isOn: Binding(
          get: { manager.settings.desktopActiveMute },
          set: { next in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
              await manager.updatePushSettings(
                for: device,
                patch: ["desktop_active_mute": next],
                optimistic: { $0.desktopActiveMute = next }
              )
            }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("电脑端活跃时静音")
          Text("检测到人在电脑前操作时暂停推送，锁屏或离席后自动恢复")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      }
      .tint(.indigo)
      .disabled(isDesktopMuteHostUnsupported && !manager.settings.desktopActiveMute)

      if manager.settings.desktopActiveMute {
        Picker(
          "空闲判定阈值",
          selection: Binding(
            get: { effectiveDesktopIdleSeconds },
            set: { next in
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              Task {
                await manager.updatePushSettings(
                  for: device,
                  patch: ["desktop_idle_seconds": next],
                  optimistic: { $0.desktopIdleSeconds = next }
                )
              }
            }
          )
        ) {
          ForEach(desktopIdleOptions, id: \.self) { seconds in
            Text(desktopIdleLabel(for: seconds)).tag(seconds)
          }
        }

        if manager.settings.desktopForegroundSupported {
          NavigationLink {
            ModexDesktopApprovalStrategyView(device: device)
          } label: {
            HStack(spacing: 10) {
              VStack(alignment: .leading, spacing: 2) {
                Text("在席待审批延迟")
                Text("仅 Codex 桌面端位于前台时暂缓，切离窗口或锁屏立即补推")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 8)
              Text(currentApprovalStrategySummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            }
          }
        } else {
          Toggle(
            isOn: Binding(
              get: { manager.settings.desktopActiveMuteApprovals },
              set: { next in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                  await manager.updatePushSettings(
                    for: device,
                    patch: ["desktop_active_mute_approvals": next],
                    optimistic: { $0.desktopActiveMuteApprovals = next }
                  )
                }
              }
            )
          ) {
            VStack(alignment: .leading, spacing: 2) {
              Text("待审批也一起静音")
              Text("开启后在席期间全部静音；关闭则仍会实时推送审批请求")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          .tint(.indigo)
        }
      }
    } header: {
      Text("电脑在席静音")
    } footer: {
      if isDesktopMuteHostUnsupported {
        Text("当前宿主机（如无头 Linux 服务器）不支持桌面活跃检测，将始终保持正常推送。")
      } else if manager.settings.desktopForegroundSupported {
        Text("电脑未锁屏且有键鼠操作时自动静音；待审批仅在 Codex 桌面端位于最前台时暂缓，超时未批、切离窗口或锁屏将立即补推。")
      } else {
        Text("电脑未锁屏且最近有键鼠操作时自动静音；锁屏或离开超过空闲阈值后自动恢复。")
      }
    }
  }

  // MARK: - 4. Quiet Hours (勿扰时段)

  private var quietHoursSection: some View {
    Section {
      Toggle(
        isOn: Binding(
          get: { manager.settings.quietHoursEnabled },
          set: { next in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let tz = TimeZone.current.identifier
            Task {
              await manager.updatePushSettings(
                for: device,
                patch: ["quiet_hours_enabled": next, "quiet_hours_tz": tz],
                optimistic: {
                  $0.quietHoursEnabled = next
                  $0.quietHoursTZ = tz
                }
              )
            }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("勿扰时段")
          Text("指定时段内静音通知（同时覆盖本机与外部推送渠道）")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      }
      .tint(.indigo)

      if manager.settings.quietHoursEnabled {
        DatePicker(
          "开始时间",
          selection: quietHoursDateBinding(
            get: { manager.settings.quietHoursStart },
            fallbackHour: 23,
            fallbackMinute: 0,
            onCommit: { formatted in
              let tz = TimeZone.current.identifier
              Task {
                await manager.updatePushSettings(
                  for: device,
                  patch: ["quiet_hours_start": formatted, "quiet_hours_tz": tz],
                  optimistic: {
                    $0.quietHoursStart = formatted
                    $0.quietHoursTZ = tz
                  }
                )
              }
            }
          ),
          displayedComponents: .hourAndMinute
        )

        DatePicker(
          "结束时间",
          selection: quietHoursDateBinding(
            get: { manager.settings.quietHoursEnd },
            fallbackHour: 8,
            fallbackMinute: 0,
            onCommit: { formatted in
              let tz = TimeZone.current.identifier
              Task {
                await manager.updatePushSettings(
                  for: device,
                  patch: ["quiet_hours_end": formatted, "quiet_hours_tz": tz],
                  optimistic: {
                    $0.quietHoursEnd = formatted
                    $0.quietHoursTZ = tz
                  }
                )
              }
            }
          ),
          displayedComponents: .hourAndMinute
        )

        Picker(
          "勿扰期间放行策略",
          selection: Binding(
            get: { manager.settings.quietHoursAllow },
            set: { next in
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              let tz = TimeZone.current.identifier
              Task {
                await manager.updatePushSettings(
                  for: device,
                  patch: ["quiet_hours_allow": next, "quiet_hours_tz": tz],
                  optimistic: {
                    $0.quietHoursAllow = next
                    $0.quietHoursTZ = tz
                  }
                )
              }
            }
          )
        ) {
          Text("仅放行高危审批").tag("high_risk_only")
          Text("放行所有待审批").tag("approvals")
          Text("全部静音").tag("none")
        }
      }
    } header: {
      Text("勿扰时段")
    } footer: {
      Text("支持跨午夜时段（如 23:00 至 08:00），自动按当前设备时区生效；审批完成后的自动撤回指令不受勿扰影响。")
    }
  }

  // MARK: - 5. External Push Channels Entry

  private var externalChannelsShortcutSection: some View {
    Section {
      NavigationLink {
        ExternalPushChannelsView(device: device)
      } label: {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text("外部推送渠道")
            Text("Bark、飞书、钉钉、Telegram、Discord、Slack 与 Webhook")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer(minLength: 8)
          if !channelsStore.entrySummary.isEmpty {
            Text(channelsStore.entrySummary)
              .font(.caption.weight(.medium))
              .foregroundStyle(channelsStore.isSupported ? Color.indigo : Color.orange)
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(
                (channelsStore.isSupported ? Color.indigo : Color.orange).opacity(0.12),
                in: Capsule()
              )
              .fixedSize(horizontal: true, vertical: false)
          }
        }
      }

      Toggle(
        isOn: Binding(
          get: { manager.settings.muteAppPushWhenExternalActive },
          set: { next in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
              await manager.updatePushSettings(
                for: device,
                patch: ["mute_app_push_when_external_active": next],
                optimistic: { $0.muteAppPushWhenExternalActive = next }
              )
            }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("外部渠道启用时静音 App 通知")
          Text("当存在匹配当前事件的已启用外部推送渠道时，暂停本机通知以避免重复打扰")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      }
      .tint(.indigo)
    } header: {
      Text("外部推送")
    } footer: {
      Text("外部渠道凭据以 0600 权限保存在电脑端网关，支持后台全天候实时推送。")
    }
  }
}

// MARK: - L3 在席待审批延迟策略页

struct ModexDesktopApprovalStrategyView: View {
  let device: Device
  @State private var manager = ModexNotificationManager.shared

  private struct StrategyOption: Identifiable {
    let id: String
    let muteApprovals: Bool
    let delaySeconds: Int?
    let title: String
    let subtitle: String
    let isRecommended: Bool
  }

  private static let presetDelaySeconds: [Int] = [15, 30, 60, 120, 300]

  private var options: [StrategyOption] {
    var list: [StrategyOption] = [
      StrategyOption(
        id: "immediate",
        muteApprovals: false,
        delaySeconds: nil,
        title: String(localized: "立即提醒"),
        subtitle: String(localized: "在电脑前也照常实时推送审批与提问，零延迟"),
        isRecommended: false
      ),
      StrategyOption(
        id: "delay_15",
        muteApprovals: true,
        delaySeconds: 15,
        title: String(localized: "15 秒后补推"),
        subtitle: String(localized: "适合盯着屏幕快速确认，15 秒未处理即通知手机"),
        isRecommended: false
      ),
      StrategyOption(
        id: "delay_30",
        muteApprovals: true,
        delaySeconds: 30,
        title: String(localized: "30 秒后补推"),
        subtitle: String(localized: "足够读完命令并点击允许，漏看半分钟内兜底提醒"),
        isRecommended: true
      ),
      StrategyOption(
        id: "delay_60",
        muteApprovals: true,
        delaySeconds: 60,
        title: String(localized: "1 分钟后补推"),
        subtitle: String(localized: "适合细看代码改动或审阅长命令后再审批"),
        isRecommended: false
      ),
      StrategyOption(
        id: "delay_120",
        muteApprovals: true,
        delaySeconds: 120,
        title: String(localized: "2 分钟后补推"),
        subtitle: String(localized: "允许短暂切去查资料，减少短时打断"),
        isRecommended: false
      ),
      StrategyOption(
        id: "delay_300",
        muteApprovals: true,
        delaySeconds: 300,
        title: String(localized: "5 分钟后补推"),
        subtitle: String(localized: "深度专注模式，仅在长时间未处理时兜底提醒"),
        isRecommended: false
      ),
    ]

    let curDelay = manager.settings.desktopApprovalDelaySeconds
    if manager.settings.desktopActiveMuteApprovals,
      curDelay > 0,
      !Self.presetDelaySeconds.contains(curDelay)
    {
      list.append(
        StrategyOption(
          id: "delay_custom_\(curDelay)",
          muteApprovals: true,
          delaySeconds: curDelay,
          title: ModexNotificationSettingsView.approvalDelaySummaryLabel(for: curDelay),
          subtitle: String(localized: "来自宿主机自定义配置的延时补推间隔"),
          isRecommended: false
        )
      )
    }

    list.append(
      StrategyOption(
        id: "always_mute",
        muteApprovals: true,
        delaySeconds: 0,
        title: String(localized: "始终静默（不补推）"),
        subtitle: String(localized: "在席期间不补推审批，仅锁屏或离席后恢复提醒"),
        isRecommended: false
      )
    )
    return list
  }

  private func isSelected(_ opt: StrategyOption) -> Bool {
    if !opt.muteApprovals {
      return !manager.settings.desktopActiveMuteApprovals
    }
    guard manager.settings.desktopActiveMuteApprovals,
      let targetDelay = opt.delaySeconds
    else { return false }
    return manager.settings.desktopApprovalDelaySeconds == targetDelay
  }

  var body: some View {
    Form {
      Section {
        ForEach(options) { opt in
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            var patch: [String: Any] = ["desktop_active_mute_approvals": opt.muteApprovals]
            if let delay = opt.delaySeconds {
              patch["desktop_approval_delay_seconds"] = delay
            }
            Task {
              await manager.updatePushSettings(
                for: device,
                patch: patch,
                optimistic: {
                  $0.desktopActiveMuteApprovals = opt.muteApprovals
                  if let delay = opt.delaySeconds {
                    $0.desktopApprovalDelaySeconds = delay
                  }
                }
              )
            }
          } label: {
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                  Text(opt.title)
                    .foregroundStyle(.primary)
                  if opt.isRecommended {
                    Text("推荐")
                      .font(.caption2.weight(.medium))
                      .foregroundStyle(.indigo)
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(Color.indigo.opacity(0.12), in: Capsule())
                  }
                }
                Text(opt.subtitle)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 8)
              if isSelected(opt) {
                Image(systemName: "checkmark")
                  .font(.body.weight(.semibold))
                  .foregroundStyle(.indigo)
              }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      } header: {
        Text("延时补推间隔")
      } footer: {
        Text(
          manager.settingsSyncError
            ?? String(
              localized:
                "仅在 Codex 桌面端位于最前台时暂缓推送；若在电脑端完成审批则静默取消，若切离窗口、锁屏或离开电脑则立即补推，绝不漏批。"
            )
        )
      }
    }
    .navigationTitle("在席待审批延迟")
    .navigationBarTitleDisplayMode(.inline)
  }
}
