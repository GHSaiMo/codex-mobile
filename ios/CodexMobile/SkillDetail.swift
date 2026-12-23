// Skill cards and overview adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI

private struct SkillCategory: View {
  let skill: Resource
  var body: some View {
    let builtIn = ["system", "admin"].contains(skill.skillScope ?? "")
    let label =
      ["user": "个人", "system": "内置", "repo": "项目", "admin": "组织", "plugin": "插件"][
        skill.skillScope ?? ""] ?? "技能"
    Text(label)
      .font(.system(size: 10.5, weight: .medium))
      .padding(.horizontal, 6).padding(.vertical, 2)
      .background((builtIn ? Color.gray : Color.indigo).opacity(0.12))
      .foregroundColor(builtIn ? .secondary : .indigo).clipShape(Capsule()).fixedSize()
  }
}

struct SkillRow: View {
  let skill: Resource
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(skill.name).font(.system(size: 15, weight: .bold)).foregroundColor(.primary)
        SkillCategory(skill: skill)
        Spacer()
        if !skill.enabled { Text("未启用").font(.caption).foregroundStyle(.secondary).fixedSize() }
        Image(systemName: "chevron.right").flipsForRightToLeftLayoutDirection(true)
          .font(.system(size: 12, weight: .semibold)).foregroundColor(Color(.tertiaryLabel))
      }
      if !skill.detail.isEmpty {
        Text(skill.detail).font(.system(size: 13)).foregroundColor(.secondary)
          .lineLimit(3).multilineTextAlignment(.leading)
      }
    }.padding(.vertical, 4).contentShape(Rectangle())
  }
}

struct SkillDetail: View {
  let device: Device
  let thread: String
  @State var skill: Resource
  let canPick: Bool
  let select: (Resource) -> Void
  let refresh: () async -> Resource?
  let onDisabled: (String) -> Void
  @State private var loaded = false
  @State private var confirm = false
  @State private var working = false
  @State private var message: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 8) {
            Text(skill.name).font(.system(size: 20, weight: .bold)).textSelection(.enabled)
            SkillCategory(skill: skill)
          }
          if !skill.detail.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
              Text("概述").font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
              Text(skill.detail).font(.system(size: 14)).foregroundColor(.primary).textSelection(
                .enabled)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
              .background(
                Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
          }
          HStack {
            if skill.version != nil {
              Toggle("在主机上启用", isOn: Binding(get: { skill.enabled }, set: { _ in confirm = true }))
                .tint(.indigo).accessibilityIdentifier("skill.toggle")
            } else {
              LabeledContent("状态", value: skill.enabled ? "已启用" : "未启用")
            }
            if working { ProgressView().controlSize(.small) }
          }.font(.subheadline)
          if let message {
            Text(message).font(.footnote).foregroundStyle(.orange)
          } else if skill.version != nil {
            Text("修改个人技能会影响这台主机上的其他对话。").font(.footnote).foregroundStyle(.secondary)
          }
          if canPick && skill.enabled {
            Button {
              select(skill)
            } label: {
              Label("添加到输入栏", systemImage: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(.indigo).accessibilityIdentifier("skill.pick")
          }
        }.padding(16).disabled(!loaded || working || message != nil)
      }
      .navigationTitle("技能详情").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }.disabled(working).accessibilityIdentifier("skill.done")
        }
      }
      .confirmationDialog("更改主机上的个人技能", isPresented: $confirm, titleVisibility: .visible) {
        Button(skill.enabled ? "确认停用" : "确认启用", role: skill.enabled ? .destructive : nil) {
          Task { await update() }
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("将\(skill.enabled ? "停用":"启用")个人技能「\(skill.name)」。此更改适用于主机上的其他对话。")
      }
    }.interactiveDismissDisabled(working)
      .task {
        guard !loaded else { return }
        defer { loaded = true }
        if let fresh = await refresh() {
          skill = fresh
          if !fresh.enabled { onDisabled(fresh.id) }
        } else if !Task.isCancelled {
          message = "无法读取最新技能状态，请关闭详情后重试。"
        }
      }
  }

  @MainActor private func update() async {
    guard let version = skill.version, !working else { return }
    working = true
    defer { working = false }
    let target = !skill.enabled
    let mutation = Mutation(
      kind: target ? "enableSkill" : "disableSkill", thread: thread, entry: skill.id,
      version: version)
    do {
      let receipt = try await API.mutate(device, mutation)
      guard receipt.thread == thread else { throw LinkFailure.unknown }
      if !target { onDisabled(skill.id) }
      guard let fresh = await refresh(), fresh.enabled == target else { throw LinkFailure.unknown }
      skill = fresh
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      message =
        (error as? LinkFailure) == .changed
        ? "主机上的技能已变化，本次操作未生效。请重新打开详情核对状态。"
        : "无法确认更改结果。请关闭详情，下拉刷新技能列表后核对状态。"
      if let fresh = await refresh() {
        skill = fresh
        if !fresh.enabled { onDisabled(fresh.id) }
      }
    }
  }
}
