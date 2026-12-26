// Native section header adapted from Multigravity's skillsSection.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

private enum MemoryAdminKey: EnvironmentKey {
  static let defaultValue = false
}
extension EnvironmentValues {
  var memoryAdmin: Bool {
    get { self[MemoryAdminKey.self] }
    set { self[MemoryAdminKey.self] = newValue }
  }
}

struct MemoryLink: View {
  let device: Device
  var body: some View {
    Section {
      NavigationLink {
        MemorySettings(device: device)
      } label: {
        Label("Agent 记忆", systemImage: "brain.head.profile")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.indigo)
      }.accessibilityIdentifier("memory.link")
    }
  }
}

struct MemoryProfile: Decodable {
  struct Flags: Decodable {
    let feature, use, generate: Bool?
  }
  let ready: Bool?
  let count: Int?
  let user, effective: Flags?
}

private enum MemoryPreference: String, CaseIterable {
  case feature, use, generate
  var title: String {
    switch self {
    case .feature: return String(localized: "记忆功能")
    case .use: return String(localized: "使用已有记忆")
    case .generate: return String(localized: "生成新记忆")
    }
  }
  var note: String {
    switch self {
    case .feature: return String(localized: "启用后，Codex 可以按以下设置使用和生成记忆。关闭不会删除已保存的内容。")
    case .use: return String(localized: "允许 Codex 在回答时参考之前的对话记忆。")
    case .generate: return String(localized: "允许 Codex 从符合条件的对话中提取并保存记忆。")
    }
  }
  var identifier: String {
    switch self {
    case .feature: return "memory.memdetail"
    case .use: return "memory.memusage"
    case .generate: return "memory.memgen"
    }
  }
  func value(_ flags: MemoryProfile.Flags?) -> Bool? {
    switch self {
    case .feature: return flags?.feature
    case .use: return flags?.use
    case .generate: return flags?.generate
    }
  }
  func label(_ value: Bool?) -> String {
    value.map { $0 ? String(localized: "开启") : String(localized: "关闭") }
      ?? String(localized: "跟随默认")
  }
}

private struct PreferenceEdit {
  let preference: MemoryPreference
  let value: Bool?
  let version: String
  var request: Mutation {
    Mutation(
      kind: value.map { $0 ? "enableMemory" : "disableMemory" } ?? "inheritMemory",
      entry: preference.rawValue, version: version)
  }
  var message: String {
    let detail: String
    if value == nil {
      detail = String(localized: "将移除此项用户设置。默认值或其他配置可能会开启此项。")
    } else if value == true || preference == .feature {
      detail = preference.note
    } else {
      detail = String(localized: "已有记忆不会被删除。")
    }
    return String(
      localized: "\(preference.title) → \(preference.label(value))\n\(detail)\n此更改影响这台电脑上共用该配置的 Codex 会话。"
    )
  }
}

struct MemorySettings: View {
  let device: Device
  @Environment(\.memoryAdmin) private var manage
  @State private var record: Resource?
  @State private var pending: PreferenceEdit?
  @State private var error: String?
  @State private var feedback: String?
  @State private var confirmed = false
  @State private var saving = false
  @State private var revision = 0

  var body: some View {
    List {
      if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
      if let feedback {
        Label(feedback, systemImage: confirmed ? "checkmark.circle" : "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(confirmed ? Color.secondary : .orange)
      }
      if let record {
        if let profile = record.memory {
          preferences(record, profile)
          Section("记忆索引") {
            LabeledContent(
              "索引状态",
              value: profile.ready.map { $0 ? String(localized: "已就绪") : String(localized: "准备中") }
                ?? String(localized: "未知"))
            if let count = profile.count {
              LabeledContent("已整合的对话", value: String(localized: "\(count) 条"))
            }
          }
        } else {
          Section("记忆索引") {
            Text(record.detail)
            Text("更新电脑端网关后可查看记忆设置。").font(.footnote).foregroundStyle(.secondary)
          }
        }
      } else if error == nil {
        ProgressView("正在读取记忆设置…")
      }
    }
    .navigationTitle("全局记忆").navigationBarTitleDisplayMode(.inline)
    .task(id: manage) { await load() }
    .refreshable {
      if !saving {
        feedback = nil
        await load()
      }
    }
    .alert(
      "修改电脑上的全局记忆设置？",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      presenting: pending
    ) { edit in
      Button("确认修改") { Task { await submit(edit) } }.accessibilityIdentifier("memory.memconfirm")
      Button("取消", role: .cancel) {}
    } message: { edit in
      Text(edit.message)
    }
  }

  @ViewBuilder private func preferences(_ r: Resource, _ p: MemoryProfile) -> some View {
    Section {
      Label("Agent 记忆", systemImage: "brain.head.profile")
        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.indigo)
      if let effective = p.effective {
        ForEach(MemoryPreference.allCases, id: \.rawValue) { key in
          let setting = key.value(p.user)
          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
              Text(key.title).font(.system(size: 13.5, weight: .semibold))
              Spacer()
              Text(p.user == nil ? String(localized: "未知") : key.label(setting)).font(
                .system(size: 11.5, weight: .semibold)
              )
              .padding(.horizontal, 6).padding(.vertical, 3)
              .background(Color.indigo.opacity(0.12), in: Capsule()).foregroundStyle(.indigo)
              if let version = r.version, manage, p.user != nil {
                Menu {
                  if setting != true {
                    Button("开启") {
                      pending = PreferenceEdit(preference: key, value: true, version: version)
                    }.accessibilityIdentifier("memory.memsave")
                  }
                  if setting != false {
                    Button("关闭") {
                      pending = PreferenceEdit(preference: key, value: false, version: version)
                    }.accessibilityIdentifier("memory.disable")
                  }
                  if setting != nil {
                    Button("跟随默认") {
                      pending = PreferenceEdit(preference: key, value: nil, version: version)
                    }.accessibilityIdentifier("memory.memclose")
                  }
                } label: {
                  Text("编辑").font(.system(size: 12.5, weight: .semibold))
                }.buttonStyle(.bordered).tint(.indigo).fixedSize().disabled(saving)
                  .accessibilityLabel("编辑 \(key.title)").accessibilityIdentifier(key.identifier)
              }
            }
            Text(key.note).font(.system(size: 12)).foregroundStyle(.secondary)
            if let observed = key.value(effective), observed != setting {
              Text("合并配置后为「\(key.label(observed))」").font(.caption).foregroundStyle(.secondary)
            }
          }.padding(.vertical, 3)
        }
      } else {
        Text("暂时无法读取电脑上的记忆设置。").font(.footnote)
      }
    } footer: {
      VStack(alignment: .leading, spacing: 6) {
        if p.effective?.feature == false { Text("当前记忆功能已关闭。使用和生成偏好会保留。") }
        if !manage {
          Text("当前网关暂不支持修改全局记忆设置，请更新电脑端网关。")
        } else if r.version == nil {
          Text("未能核实配置版本或记忆支持，当前仅可查看。")
        }
        Text("这里显示电脑上的用户设置。项目或会话可以覆盖这些设置，已打开的对话可能需要重新打开才能生效。")
      }
    }
  }

  @MainActor private func load() async {
    revision += 1
    let ticket = revision
    do {
      let rows = try await API.library(device, "memory")
      guard !Task.isCancelled, ticket == revision else { return }
      guard let item = rows.first(where: { $0.id == "memory" }) else { throw LinkFailure.rejected }
      record = item
      error = nil
    } catch {
      guard !Task.isCancelled, ticket == revision else { return }
      record = nil
      self.error = error.localizedDescription
    }
  }
  @MainActor private func submit(_ edit: PreferenceEdit) async {
    guard !saving, manage, edit.version == record?.version else { return }
    saving = true
    confirmed = false
    feedback = nil
    defer { saving = false }
    do {
      _ = try await API.mutate(device, edit.request)
      confirmed = true
      feedback = String(localized: "已在电脑端核对\(edit.preference.title)设置。")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch LinkFailure.changed {
      feedback = String(localized: "电脑上的配置已变化，请核对最新设置后再修改。")
    } catch LinkFailure.denied {
      feedback = String(localized: "当前无法修改记忆设置，请更新电脑端 Modex 网关后重试。")
    } catch {
      feedback = String(localized: "无法确认修改结果，请先核对电脑上的配置。")
    }
    await load()
  }
}
