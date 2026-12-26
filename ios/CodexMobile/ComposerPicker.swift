// Picker and chip adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI

enum ComposerAction: String {
  case model, plan, skills, tasks, search, photos, compact, changes
}

struct ComposerOption: Identifiable {
  let name: String
  let description: String
  let icon: String
  var action: ComposerAction?
  var skill: Resource?
  var id: String { skill?.id ?? action?.rawValue ?? name }
  init(_ action: ComposerAction, _ summary: String, _ icon: String) {
    self.action = action
    self.name = action.rawValue
    self.description = summary
    self.icon = icon
  }
  init(_ skill: Resource) {
    self.skill = skill
    self.name = skill.name
    self.description = skill.detail
    self.icon = "wand.and.stars"
  }
  init(path: String) {
    name = path
    icon = "doc.text"
    description = path
  }
}

struct ComposerSuggestions: View {
  @ObservedObject var chat: Conversation
  let full: Bool
  let token: DraftSelection.Trigger
  let height: CGFloat
  let choose: (ComposerOption) -> Void
  let close: () -> Void
  @State private var matches: [ComposerOption] = []
  @State private var loading = false
  @State private var error: String?
  private var commands: [ComposerOption] {
    if token.files { return matches }
    var list: [ComposerOption] = []
    if full && !chat.live {
      list.append(ComposerOption(.model, String(localized: "选择下一轮使用的模型与推理强度"), "cpu"))
    }
    if !chat.live && chat.canSwitchMode && ["plan", "default"].contains(chat.settings?.mode ?? "") {
      list.append(
        ComposerOption(
          .plan,
          chat.effectiveMode == "plan"
            ? String(localized: "下一轮切换到默认模式") : String(localized: "下一轮切换到计划模式"),
          "checklist"))
    }
    if full && !chat.chat.localDraft {
      list.append(ComposerOption(.skills, String(localized: "选择当前项目可用的技能"), "wand.and.stars"))
    }
    if chat.canCompact {
      list.append(
        ComposerOption(.compact, String(localized: "查看上下文用量并确认压缩"), "arrow.down.right.and.arrow.up.left")
      )
    }
    if chat.canReadChanges || chat.canSearchFiles {
      list.append(ComposerOption(.changes, String(localized: "工作区改动与搜索"), "doc.text.magnifyingglass"))
    }
    if !chat.chat.localDraft {
      list.append(ComposerOption(.tasks, String(localized: "查看任务、会话目标与记忆"), "list.bullet.clipboard"))
      list.append(ComposerOption(.search, String(localized: "搜索本次对话中已加载的消息"), "magnifyingglass"))
    }
    return (list + matches).filter {
      token.term.isEmpty || $0.name.localizedCaseInsensitiveContains(token.term)
    }
  }
  var body: some View {
    ComposerPicker(
      commands: commands, files: token.files, notice: error,
      selectedNames: Set(chat.selectedSkills.map(\.id)), isLoading: loading, maxListHeight: height,
      onSelect: choose, onDismiss: close
    )
    .task(id: chat.canSearchFiles) { await load() }
  }
  private func load() async {
    if chat.chat.localDraft {
      if token.files { error = String(localized: "发送第一条消息后可引用工作区文件。") }
      return
    }
    error = nil
    matches = []
    if token.files {
      guard chat.canSearchFiles else {
        error = String(localized: "请先在 Modex 网关允许这台设备搜索项目文件名。")
        return
      }
      guard !token.term.isEmpty else {
        error = String(localized: "输入文件名，在当前项目的工作目录中查找。")
        return
      }
    } else if !full {
      return
    }
    loading = true
    defer { loading = false }
    do {
      try await Task.sleep(for: .milliseconds(220))
      if token.files {
        let paths = try await API.fetch(
          [String].self, chat.device, API.path("files", ["thread": chat.chat.id, "q": token.term]))
        guard !Task.isCancelled, chat.canSearchFiles else { return }
        matches = paths.map(ComposerOption.init(path:))
      } else {
        let skills = try await API.fetch(
          [Resource].self, chat.device,
          API.path("library", ["kind": "skills", "thread": chat.chat.id]))
        guard !Task.isCancelled else { return }
        matches = skills.filter(\.enabled).map(ComposerOption.init)
      }
    } catch {
      if !Task.isCancelled {
        self.error =
          token.files
          ? String(localized: "无法搜索，请检查文件名、项目归属和设备权限。")
          : String(localized: "暂时无法加载项目技能。")
      }
    }
  }
}

struct ComposerPicker: View {
  let commands: [ComposerOption]
  let files: Bool
  let notice: String?
  var selectedNames: Set<String> = []
  let isLoading: Bool
  var maxListHeight: CGFloat = 280
  let onSelect: (ComposerOption) -> Void
  let onDismiss: () -> Void

  @State private var contentHeight: CGFloat = 0

  private var effectiveListHeight: CGFloat {
    let fallback = CGFloat(max(commands.count, 1)) * 66
    let measured = contentHeight > 0 ? contentHeight : fallback
    return min(measured, max(maxListHeight, 150))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // 顶部标题栏 + 右上角关闭按钮
      HStack(spacing: 8) {
        Image(systemName: files ? "at.circle.fill" : "slash.circle.fill")
          .font(.system(size: 15, weight: .semibold))
          .foregroundColor(.indigo)

        Text(files ? "引用项目文件" : "斜杠命令与技能")
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundColor(.primary)

        if !commands.isEmpty {
          Text("\(commands.count)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.indigo)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.indigo.opacity(0.14))
            .clipShape(Capsule())
        }

        Spacer(minLength: 8)

        Button(action: onDismiss) {
          Image(systemName: "xmark")
            .font(.system(size: 11.5, weight: .bold))
            .foregroundColor(.secondary)
            .frame(width: 26, height: 26)
            .background(Color(uiColor: .tertiarySystemFill))
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭建议").accessibilityIdentifier("composer.dismiss")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)

      Divider()
        .opacity(0.6)

      if commands.isEmpty {
        HStack(spacing: 10) {
          if isLoading { ProgressView().scaleEffect(0.85) }
          Text(
            notice
              ?? (isLoading
                ? String(localized: "正在查询…")
                : files ? String(localized: "没有匹配的文件") : String(localized: "没有匹配的命令或技能"))
          )
            .font(.system(size: 13.5))
            .foregroundColor(.secondary)
          Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
      } else {
        ScrollView(.vertical, showsIndicators: true) {
          VStack(spacing: 0) {
            ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSelect(command)
              } label: {
                row(command)
              }
              .buttonStyle(.plain)

              .accessibilityIdentifier((files ? "file." : "command.") + command.name)
              if index < commands.count - 1 {
                Divider()
                  .padding(.leading, 56)
                  .opacity(0.45)
              }
            }
          }
          .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height.rounded()
          } action: { newHeight in
            guard newHeight > 0, abs(contentHeight - newHeight) > 1 else { return }
            DispatchQueue.main.async {
              if abs(contentHeight - newHeight) > 1 {
                contentHeight = newHeight
              }
            }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: effectiveListHeight)
      }
    }
    .background(
      ZStack {
        Color(uiColor: .secondarySystemGroupedBackground)
        Rectangle().fill(.regularMaterial).opacity(0.55)
      }
    )
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .stroke(Color.primary.opacity(0.14), lineWidth: 0.8)
    )
    .shadow(color: Color.black.opacity(0.32), radius: 18, x: 0, y: 6)
  }

  private func row(_ command: ComposerOption) -> some View {
    let isSkill = (command.skill != nil)
    let accentColor: Color = isSkill ? .indigo : .blue
    let isSelected = selectedNames.contains(command.id)

    return HStack(alignment: .top, spacing: 12) {
      ZStack {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(accentColor.opacity(0.13))
          .frame(width: 32, height: 32)
        Image(systemName: command.icon).font(.system(size: 16))
          .foregroundColor(accentColor)
      }
      .padding(.top, 1)

      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(files ? (command.name as NSString).lastPathComponent : "/\(command.name)")
            .font(.system(size: 14.5, weight: .semibold, design: .monospaced))
            .foregroundColor(.primary)
            .lineLimit(1)

          if !files {
            Text(isSkill ? String(localized: "技能") : String(localized: "系统"))
              .font(.system(size: 10.5, weight: .semibold))
              .foregroundColor(accentColor)
              .padding(.horizontal, 6)
              .padding(.vertical, 1.5)
              .background(accentColor.opacity(0.12))
              .clipShape(Capsule())
          }
        }

        let summary =
          command.description.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if !summary.isEmpty {
          Text(summary)
            .font(.system(size: 12.5))
            .foregroundColor(.secondary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 4)

      if isSelected {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 16))
          .foregroundColor(.indigo)
          .padding(.top, 2)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .contentShape(Rectangle())
  }
}

struct ComposerChip: View {
  let command: ComposerOption
  let onClear: () -> Void

  var body: some View {
    Button(action: onClear) {
      HStack(spacing: 5) {
        Image(systemName: command.icon).font(.system(size: 14))
          .opacity(0.9)
        Text(command.name)
          .font(.system(size: 13, weight: .medium))
      }
      .foregroundColor(.indigo)
      .padding(.horizontal, 11)
      .frame(height: 32)
      .background(Color.indigo.opacity(0.12))
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .stroke(Color.indigo.opacity(0.35), lineWidth: 1)
      )
      .overlay(alignment: .topTrailing) {
        ZStack {
          Circle()
            .fill(Color(uiColor: .systemBackground))
            .frame(width: 16, height: 16)
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 14))
            .foregroundStyle(.white, Color.indigo.opacity(0.85))
        }
        .offset(x: 5, y: -5)
      }
    }
    .buttonStyle(.plain)
    .padding(.trailing, 4)
    .accessibilityLabel("移除技能 \(command.name)")
  }
}
