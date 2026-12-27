// Composer chip adapted from Multigravity's PermissionChipButton.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

enum ConversationPermission: String, CaseIterable, Encodable {
  case readOnly, workspace, full

  var title: String {
    switch self {
    case .readOnly: String(localized: "只读")
    case .workspace: String(localized: "默认权限")
    case .full: String(localized: "完全访问")
    }
  }
  var detail: String {
    switch self {
    case .readOnly: String(localized: "本地命令默认只能读取。写入或联网时按需审批。")
    case .workspace: String(localized: "可在工作区和临时目录内写入。访问其他位置或联网时按需审批。")
    case .full: String(localized: "可读写电脑上的任意文件、联网和运行命令，无需逐次审批。")
    }
  }
  var icon: String {
    switch self {
    case .readOnly: "lock.shield"
    case .workspace: "shield.lefthalf.filled"
    case .full: "exclamationmark.shield.fill"
    }
  }
}

struct PermissionChange: Encodable, Equatable {
  let mode: ConversationPermission
  let version: String
}

// A dropped selection must not silently send a draft with the desktop's
// current (possibly broader) permissions.
enum PermissionDraft: Equatable {
  case inherit
  case pending(PermissionChange)
  case expired

  var change: PermissionChange? {
    if case .pending(let value) = self { return value }
    return nil
  }

  mutating func invalidate() {
    if change != nil { self = .expired }
  }
}

private struct PermissionOptions: Decodable {
  let choices: [String]
  let current: String?
  let version: String
}

enum PermissionAccess: EnvironmentKey {
  case unavailable, locked, limited, full
  static let defaultValue = PermissionAccess.unavailable

  init(_ snapshot: Snapshot?) {
    guard snapshot?.full == true, let granted = snapshot?.permissionModes else {
      self = .unavailable
      return
    }
    self = granted ? (snapshot?.fullAccess == true ? .full : .limited) : .locked
  }
}

extension EnvironmentValues {
  var permissionAccess: PermissionAccess {
    get { self[PermissionAccess.self] }
    set { self[PermissionAccess.self] = newValue }
  }
}

struct PermissionChip: View {
  @ObservedObject var chat: Conversation
  @Environment(\.permissionAccess) private var access
  @Environment(\.scenePhase) private var phase
  @State private var presenting = false
  private var current: ConversationPermission? {
    chat.settings?.permission.flatMap(ConversationPermission.init)
  }

  var body: some View {
    if access != .unavailable {
      let pending = chat.permissionDraft.change?.mode
      let mode = pending ?? current
      let title = mode?.title ?? (chat.settings?.permission == "custom" ? String(localized: "自定义权限") : "")
      let tint: Color = mode == .full ? .orange : pending != nil ? .indigo : .secondary
      Button {
        presenting = true
      } label: {
        HStack(spacing: 5) {
          Image(systemName: mode?.icon ?? "shield")
            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint)
          Text(title.isEmpty ? String(localized: "会话权限") : title)
            .font(.system(size: 13, weight: pending == nil ? .medium : .semibold))
            .foregroundStyle(mode == .full ? Color.orange : Color.primary)
          if pending != nil { Circle().fill(tint).frame(width: 5, height: 5) }
        }
        .fixedSize().padding(.horizontal, 10).frame(height: 32)
        .background(
          pending == nil ? Color(uiColor: .secondarySystemBackground) : tint.opacity(0.11),
          in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(pending == nil ? 0.25 : 0.4)))
      }
      .buttonStyle(.plain).disabled(chat.denied || chat.busy || !chat.streaming)
      .accessibilityLabel("会话权限")
      .accessibilityValue(pending == nil ? title : "\(title)，待发送")
      .accessibilityIdentifier("chat.permissions")
      .sheet(isPresented: $presenting) {
        PermissionSheet(chat: chat, access: access)
      }
      .onChange(of: phase) {
        if phase == .background { presenting = false }
      }
      .onChange(of: access) { presenting = false }
      .onChange(of: chat.current) { presenting = false }
      .onChange(of: chat.settings?.permission) { presenting = false }
      .onChange(of: chat.streaming) { presenting = false }
    }
  }
}

private struct PermissionSheet: View {
  @ObservedObject var chat: Conversation
  let access: PermissionAccess
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var options: PermissionOptions?
  @State private var failed = false
  @State private var confirm = false

  private var blocked: Bool {
    chat.live || chat.queue?.items.isEmpty == false || chat.queue?.more == true
  }
  private var canChoose: Bool {
    !blocked && !chat.denied && chat.streaming && !chat.busy && access != .locked
  }
  private var sheetHeight: CGFloat {
    if access == .locked || blocked { return 280 }
    return chat.chat.localDraft ? 520 : 600
  }

  var body: some View {
    NavigationStack {
      List {
        if let raw = chat.settings?.permission {
          LabeledContent("当前权限", value: ConversationPermission(rawValue: raw)?.title ?? String(localized: "自定义权限"))
        }
        if access == .locked {
          Text("在电脑的 Modex 网关打开「已配对设备」，勾选「允许切换会话权限」并保存，然后在手机首页下拉刷新。")
        } else if blocked {
          Text("任务结束且队列清空后，才能切换会话权限。")
        } else if let options {
          Section {
            Button {
              chat.permissionDraft = .inherit
              dismiss()
            } label: {
              Label(chat.chat.localDraft ? String(localized: "沿用桌面设置") : String(localized: "保持当前权限"), systemImage: "desktopcomputer")
            }
            ForEach(ConversationPermission.allCases, id: \.self) { mode in
              if options.choices.contains(mode.rawValue) && (mode != .full || access == .full) {
                Button {
                  if mode == .full && options.current != mode.rawValue {
                    confirm = true
                  } else {
                    choose(mode)
                  }
                } label: {
                  HStack {
                    Image(systemName: mode.icon).foregroundStyle(
                      mode == .full ? Color.orange : Color.indigo)
                    VStack(alignment: .leading, spacing: 4) {
                      Text(mode.title).foregroundStyle(.primary)
                      Text(mode.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if (chat.permissionDraft.change?.mode.rawValue ?? options.current)
                      == mode.rawValue
                    {
                      Image(systemName: "checkmark").foregroundStyle(.indigo)
                    }
                  }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("permission." + mode.rawValue)
              }
            }
          } header: {
            Text("发送后，本轮及后续轮次都使用所选权限，电脑和手机同步生效。")
          } footer: {
            if options.choices.isEmpty {
              Text("电脑策略未提供可切换的权限。")
            } else if access == .limited {
              Text("如需在手机上选择完全访问，请在电脑上勾选「另允许选择完全访问」。")
            } else {
              Text("仅显示电脑允许的选项。")
            }
          }
        } else if failed {
          Text("无法核对可用权限，请检查电脑版本和授权。当前会话未更改。")
        } else {
          ProgressView("正在核对电脑权限…")
        }
      }
      .navigationTitle("会话权限").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      }
      .task(id: canChoose) {
        confirm = false
        options = nil
        failed = false
        guard canChoose else { return }
        var query = ["kind": "permissions"]
        if !chat.chat.localDraft {
          query["thread"] = chat.chat.id
        } else if !chat.chat.project.isEmpty {
          query["project"] = chat.chat.project
        }
        do {
          let result = try await API.fetch(
            PermissionOptions.self, chat.device, API.path("library", query))
          guard !Task.isCancelled else { return }
          guard result.version.count == 64, result.current == chat.settings?.permission else {
            throw LinkFailure.changed
          }
          options = result
        } catch {
          if !Task.isCancelled { failed = true }
        }
      }
      .alert("允许本会话完全访问电脑？", isPresented: $confirm) {
        Button("选择完全访问", role: .destructive) { choose(.full) }
        Button("取消", role: .cancel) {}
      } message: {
        Text("发送后，本轮及后续轮次可读写任意文件、联网和执行命令，无需逐次审批。其他能控制本会话的设备也能使用这些权限。撤销手机授权不会重置会话权限。")
      }
    }
    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(sheetHeight), .large])
    .presentationDragIndicator(.visible)
    .presentationBackground(Color(uiColor: .systemGroupedBackground))
  }

  private func choose(_ mode: ConversationPermission) {
    guard canChoose, let options, options.choices.contains(mode.rawValue),
      mode != .full || access == .full, options.current == chat.settings?.permission
    else { return }
    chat.permissionDraft =
      options.current == mode.rawValue
      ? .inherit : .pending(PermissionChange(mode: mode, version: options.version))
    UISelectionFeedbackGenerator().selectionChanged()
    dismiss()
  }
}
